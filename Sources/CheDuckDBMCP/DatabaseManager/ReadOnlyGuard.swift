import DuckDB
import Foundation

/// Runs statements for the tools that only read (`db_query`, `db_describe`).
///
/// The decision comes from what DuckDB parsed and planned, never from a search in the text:
/// 1. DuckDB's parser says whether the text is one query, before anything else happens with it: preparing an
///    `EXPORT DATABASE` already creates the folder.
/// 2. Everything runs in a read-only transaction, in which DuckDB refuses changes to the data. That covers changes
///    inside a query, such as `nextval` or a common table expression with `INSERT`.
/// 3. DuckDB's plan names every table function that will run, also behind a view, a macro or `query()`. The ones that
///    change the engine or write files are refused; neither the parser nor the transaction stops those.
///
/// This is not a sandbox: a query can read every file the process can read, and functions of extensions that the user
/// loaded are not known here.
struct ReadOnlyGuard {
    /// Table functions of the pinned engine that change something, in the spelling of the plan. When duckdb-swift is
    /// upgraded, a test fails until the functions that are new in the engine have been reviewed.
    static let functionsWithSideEffects: Set<String> = [
        "ENABLE_PROFILING", "DISABLE_PROFILING", "ENABLE_LOGGING", "DISABLE_LOGGING", "TRUNCATE_DUCKDB_LOGS",
        "CHECKPOINT", "FORCE_CHECKPOINT",
        // Runs a statement on a connection of its own, which neither the transaction nor the plan covers.
        "JSON_EXECUTE_SERIALIZED_SQL",
    ]

    /// Operators of DuckDB's plan that write. Needed inside a transaction the user opened, which is not read-only.
    private static let writingOperators: Set<String> = [
        "INSERT", "BATCH_INSERT", "DELETE", "UPDATE", "MERGE_INTO", "COPY_TO_FILE", "BATCH_COPY_TO_FILE",
        "CREATE_TABLE", "CREATE_TABLE_AS", "BATCH_CREATE_TABLE_AS",
    ]

    /// `PRAGMA`s that only report, and the query each one stands for. DuckDB does not plan the `PRAGMA` form, so it
    /// could not be checked. `%@` is the argument.
    private static let reportingPragmas: [String: String] = [
        "table_info": "SELECT * FROM pragma_table_info(%@)",
        "show": "SELECT * FROM pragma_show(%@)",
        "metadata_info": "SELECT * FROM pragma_metadata_info(%@)",
        "database_size": "SELECT * FROM pragma_database_size()",
        "version": "SELECT * FROM pragma_version()",
        "platform": "SELECT * FROM pragma_platform()",
        "user_agent": "SELECT * FROM pragma_user_agent()",
        "collations": "SELECT * FROM pragma_collations()",
        "database_list": "SELECT * FROM pragma_database_list",
        "show_tables": "SHOW TABLES",
        "show_tables_expanded": "SHOW ALL TABLES",
        "show_databases": "SHOW DATABASES",
    ]

    private let connection: Connection

    // MARK: - Transaction

    /// Runs `body` in a read-only transaction, or in the transaction the user has open.
    static func run<Result>(on connection: Connection, _ body: (ReadOnlyGuard) throws -> Result) throws -> Result {
        let session = ReadOnlyGuard(connection: connection)
        if try session.userTransactionIsOpen() {
            // `nextval` changes a sequence and does not show in a plan.
            guard try session.string("SELECT count(*)::VARCHAR FROM system.main.duckdb_sequences()") == "0" else {
                throw DatabaseError.queryNotAllowed("""
                    A transaction opened with db_execute has not ended, and the database has sequences. In that state \
                    a query cannot be kept from changing them. Run COMMIT or ROLLBACK with db_execute first.
                    """)
            }
            return try body(session)
        }
        try connection.execute("BEGIN TRANSACTION READ ONLY")
        do {
            let result = try body(session)
            // COMMIT, not ROLLBACK: `read_csv(…, store_rejects = true)` leaves its report in temporary tables.
            try connection.execute("COMMIT")
            return result
        } catch {
            try? connection.execute("ROLLBACK")
            throw error
        }
    }

    /// Outside a transaction every statement gets a transaction, and an id, of its own. `BEGIN` cannot be used to find
    /// out: inside a transaction it fails and takes the user's transaction with it.
    private func userTransactionIsOpen() throws -> Bool {
        let sql = "SELECT system.main.current_transaction_id()::VARCHAR"
        return try string(sql) == string(sql)
    }

    private func string(_ sql: String) throws -> String? {
        try connection.query(sql)[0].cast(to: String.self)[0]
    }

    // MARK: - Checking

    /// Runs one statement that only reads and returns at most `maxRows` rows if DuckDB can apply that limit to it.
    func read(_ sql: String, maxRows: Int? = nil) throws -> ResultSet {
        if let query = try Self.queryForPragma(sql) {
            return try read(query, maxRows: maxRows)
        }
        let parsed = try parse(sql)
        guard parsed != .somethingElse else {
            return try prepareExplain(sql).execute()
        }
        if let maxRows, parsed == .query {
            // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
            // It does not fit into them when a comment follows its semicolon.
            let limited = "SELECT * FROM (\(Self.withoutTerminator(sql))\n) LIMIT \(maxRows)"
            if (try? parse(limited)) == .query {
                return try prepareQuery(limited).execute()
            }
        }
        return try prepareQuery(sql).execute()
    }

    /// Prepares a text that is one query, and throws unless its plan only reads.
    private func prepareQuery(_ sql: String) throws -> PreparedStatement {
        let operators = try plannedOperators(of: sql)
        if let function = operators.first(where: Self.functionsWithSideEffects.contains) {
            throw DatabaseError.queryNotAllowed("""
                The table function \(function.lowercased()) changes the engine or its files. Use db_execute.
                """)
        }
        if operators.contains(where: Self.writingOperators.contains) {
            throw DatabaseError.queryNotAllowed("The query changes data. Use db_execute.")
        }
        return try PreparedStatement(connection: connection, query: sql)
    }

    /// `EXPLAIN ANALYZE` runs what it explains. So the explained text is checked on its own, and the statement that runs
    /// is put together from the parts that were checked.
    private func prepareExplain(_ sql: String) throws -> PreparedStatement {
        guard let match = Self.withoutLeadingComments(sql).wholeMatch(of: Self.explain) else { throw Self.notAQuery }
        let explained = Self.withoutLeadingComments(String(match.explained))
        guard try parse(explained) != .somethingElse else { throw Self.notAQuery }
        _ = try prepareQuery(explained)
        let options = match.options.map { " \($0)" } ?? ""
        return try PreparedStatement(
            connection: connection, query: "EXPLAIN\(match.analyze == nil ? "" : " ANALYZE")\(options) \(explained)")
    }

    private static let notAQuery = DatabaseError.queryNotAllowed("""
        Only a single statement that reads is allowed: SELECT, WITH, FROM, VALUES, SHOW, DESCRIBE, SUMMARIZE, \
        PIVOT with an IN list, EXPLAIN of one of these, or a PRAGMA that only reports. Use db_execute for everything else.
        """)

    // MARK: - What DuckDB says about a statement

    private enum Parsed {
        /// One query.
        case query
        /// A query with a part the parser cannot write as JSON, such as a common table expression with `INSERT`. The
        /// transaction and the plan judge it, and DuckDB refuses to prepare it when a second statement follows.
        case unusualQuery
        /// Another type of statement, or several statements.
        case somethingElse
    }

    /// What DuckDB's parser finds in the text. Nothing but the parser sees the text. Throws the parser's message when
    /// the text is not SQL.
    private func parse(_ sql: String) throws -> Parsed {
        // The parser serializes queries and refuses to serialize every other type of statement. The names are
        // qualified because a macro in the opened file could have the same name.
        let literal = "'\(sql.replacingOccurrences(of: "'", with: "''"))'"
        let json = try string("SELECT system.main.json_serialize_sql(\(literal))::VARCHAR")
        guard let answer = try? JSONDecoder().decode(ParserAnswer.self, from: Data((json ?? "").utf8)) else {
            return .somethingElse
        }
        if let statements = answer.statements {
            if statements.isEmpty { throw DatabaseError.queryFailed("No statement in the text") }
            return statements.count == 1 ? .query : .somethingElse
        }
        switch answer.errorType {
        case "parser", "syntax":
            throw DatabaseError.queryFailed("Parser Error: \(answer.errorMessage ?? "")")
        case "serialization":
            return .unusualQuery
        default:
            return .somethingElse
        }
    }

    private struct ParserAnswer: Decodable {
        struct Statement: Decodable {}
        let statements: [Statement]?
        let errorType: String?
        let errorMessage: String?

        enum CodingKeys: String, CodingKey {
            case statements, errorType = "error_type", errorMessage = "error_message"
        }
    }

    /// The names of all operators and table functions in DuckDB's plan of a query, which does not run.
    private func plannedOperators(of sql: String) throws -> Set<String> {
        // Prepared, not passed to `query`, which would run a second statement.
        let result = try PreparedStatement(connection: connection, query: "EXPLAIN (FORMAT JSON) \(sql)").execute()
        let keys = result[0].cast(to: String.self), plans = result[1].cast(to: String.self)
        var names: Set<String> = []
        var finalPlanSeen = false
        for row in 0..<result.rowCount {
            guard let data = plans[row]?.data(using: .utf8), let nodes = try? JSONDecoder().decode([PlanNode].self, from: data) else {
                throw Self.unreadablePlan
            }
            // Which plans are printed depends on the setting explain_output.
            finalPlanSeen = finalPlanSeen || ["physical_plan", "logical_opt"].contains(keys[row])
            nodes.forEach { $0.collectNames(into: &names) }
        }
        guard finalPlanSeen else { throw Self.unreadablePlan }
        return names
    }

    private static let unreadablePlan = DatabaseError.queryNotAllowed("""
        DuckDB's plan of the statement could not be read, so it cannot be shown that the statement only reads.
        """)

    private struct PlanNode: Decodable {
        let name: String
        let children: [PlanNode]

        func collectNames(into names: inout Set<String>) {
            names.insert(name.trimmingCharacters(in: .whitespaces).uppercased())
            children.forEach { $0.collectNames(into: &names) }
        }
    }

    // MARK: - Text

    // Nothing below decides whether a statement may run. It only takes a text apart; the parts are checked above.

    private static let explain = #/(?is)explain\b\s*(?<analyze>analyze\b)?\s*(?<options>\(\s*(?:analyze|format)\b[\w\s,]*\))?(?<explained>.*)/#
    private static let pragma = #/(?is)pragma\s+(?<name>\w+)\s*(?:\((?<argument>.*)\))?[\s;]*/#

    /// The query a reporting `PRAGMA` stands for, or nil when the text is not a `PRAGMA`.
    private static func queryForPragma(_ sql: String) throws -> String? {
        let text = withoutLeadingComments(sql)
        guard text.prefixMatch(of: #/(?i)pragma\b/#) != nil else { return nil }
        guard let match = text.wholeMatch(of: pragma), let query = reportingPragmas[match.name.lowercased()] else {
            throw DatabaseError.queryNotAllowed("""
                Only these PRAGMAs are allowed: \(reportingPragmas.keys.sorted().joined(separator: ", ")). \
                Use db_execute for everything else.
                """)
        }
        let argument = match.argument.map(String.init) ?? ""
        let isBareName = argument.wholeMatch(of: #/\s*[A-Za-z_][\w.]*\s*/#) != nil
        return query.replacingOccurrences(
            of: "%@", with: isBareName ? "'\(argument.trimmingCharacters(in: .whitespacesAndNewlines))'" : argument)
    }

    private static func withoutLeadingComments(_ sql: String) -> String {
        String(sql.trimmingPrefix(#/(?s)(?:\s|--[^\n]*(?:\n|$)|/\*.*?\*/)*/#))
    }

    /// The text without the semicolons at its end, so that it can stand in parentheses.
    static func withoutTerminator(_ sql: String) -> String {
        String(sql.reversed().drop { $0.isWhitespace || $0 == ";" }.reversed())
    }
}
