import DuckDB
import Foundation

/// Runs statements for the tools that only read (`db_query`, `db_describe`).
///
/// The decision comes from what DuckDB's parser finds in the text, never from a search in the text:
/// 1. The text has to be one query. The parser says so before anything else happens with it: preparing an
///    `EXPORT DATABASE` already creates the folder.
/// 2. The query must not name a function that changes the engine or writes files, nor a view or a macro whose
///    definition does. Names are checked, not DuckDB's plan: a plan can differ from the one that runs later, by chance
///    (`random()`), because a function sees the text it runs in (`current_query()`), or because the optimizer dropped
///    a branch.
/// 3. It runs in a read-only transaction, in which DuckDB itself refuses changes to the data.
///
/// This is not a sandbox: a query can read every file the process can read, and functions of extensions that the user
/// loaded are not known here.
struct ReadOnlyGuard {
    /// Functions of the pinned engine that change something, and `query`, which puts a statement together while it runs.
    /// When duckdb-swift is upgraded, a test fails until the functions that are new in the engine have been reviewed.
    static let functionsWithSideEffects: Set<String> = [
        "enable_profiling", "disable_profiling", "enable_logging", "disable_logging", "truncate_duckdb_logs", "write_log",
        "checkpoint", "force_checkpoint",
        // The read-only transaction refuses it too, but not a transaction the user opened.
        "nextval",
        "json_execute_serialized_sql", "query",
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
        if try session.userTransactionIsOpen() { return try body(session) }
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
        return try rows(sql) == rows(sql)
    }

    /// The rows of a query of this type; every column has to be text. `text` is bound to `$1`.
    private func rows(_ sql: String, text: String? = nil) throws -> [[String?]] {
        let statement = try PreparedStatement(connection: connection, query: sql)
        if let text { try statement.bind(text, at: 1) }
        let result = try statement.execute()
        let columns = (0..<result.columnCount).map { result[$0].cast(to: String.self) }
        return (0..<result.rowCount).map { row in columns.map { $0[row] } }
    }

    // MARK: - Checking

    /// Runs one statement that only reads and returns at most `maxRows` rows if DuckDB can apply that limit to it.
    func read(_ sql: String, maxRows: Int? = nil) throws -> ResultSet {
        if let query = try Self.queryForPragma(sql) {
            return try read(query, maxRows: maxRows)
        }
        guard try isOneQuery(sql) else {
            return try execute(checkedExplain(sql))
        }
        try checkNames(in: sql)
        if let maxRows {
            // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
            // It does not fit into them when a comment follows its semicolon.
            let limited = "SELECT * FROM (\(Self.withoutTerminator(sql))\n) LIMIT \(maxRows)"
            if (try? isOneQuery(limited)) == true {
                return try execute(limited)
            }
        }
        return try execute(sql)
    }

    /// Prepared, not passed to `query`, which would run a second statement.
    private func execute(_ sql: String) throws -> ResultSet {
        try PreparedStatement(connection: connection, query: sql).execute()
    }

    /// `EXPLAIN ANALYZE` runs what it explains. So the explained text is checked on its own, and the statement that runs
    /// is put together from the parts that were checked.
    private func checkedExplain(_ sql: String) throws -> String {
        guard let match = Self.withoutLeadingComments(sql).wholeMatch(of: Self.explain) else { throw Self.notAQuery }
        let explained = Self.withoutLeadingComments(String(match.explained))
        guard try isOneQuery(explained) else { throw Self.notAQuery }
        try checkNames(in: explained)
        let options = match.options.map { " \($0)" } ?? ""
        return "EXPLAIN\(match.analyze == nil ? "" : " ANALYZE")\(options) \(explained)"
    }

    private static let notAQuery = DatabaseError.queryNotAllowed("""
        Only a single statement that reads is allowed: SELECT, WITH, FROM, VALUES, SHOW, DESCRIBE, SUMMARIZE, \
        PIVOT with an IN list, EXPLAIN of one of these, or a PRAGMA that only reports. Use db_execute for everything else.
        """)

    // MARK: - What DuckDB's parser says about a text

    /// Whether the text is exactly one query. Nothing but the parser sees the text. Throws the parser's message when the
    /// text is not SQL.
    private func isOneQuery(_ sql: String) throws -> Bool {
        // DuckDB reads a statement only up to this character.
        guard !sql.utf8.contains(0) else { throw DatabaseError.queryFailed("The text contains a NUL character") }
        // The parser writes queries as JSON and refuses every other type of statement, and a query that changes data in a
        // common table expression. The functions are qualified because the opened file can have macros of these names.
        let answer = try rows("""
            SELECT system.main.json_array_length(answer, '$.statements')::VARCHAR,
                   system.main.json_extract_string(answer, '$.error_type'),
                   system.main.json_extract_string(answer, '$.error_message')
            FROM (SELECT system.main.json_serialize_sql($1::VARCHAR) AS answer)
            """, text: sql)[0]
        if let type = answer[1], ["parser", "syntax"].contains(type) {
            throw DatabaseError.queryFailed("Parser Error: \(answer[2] ?? "")")
        }
        if answer[0] == "0" { throw DatabaseError.queryFailed("No statement in the text") }
        return answer[0] == "1"
    }

    /// Throws when a query names something that has side effects.
    private func checkNames(in query: String) throws {
        // Every text in the parsed query, with the name of its field: functions, tables, columns and constants.
        let texts = try rows("""
            SELECT key::VARCHAR, atom::VARCHAR FROM system.main.json_tree(system.main.json_serialize_sql($1::VARCHAR))
            WHERE type = 'VARCHAR'
            """, text: query).map { (field: $0[0], text: Self.decoded($0[1] ?? "").lowercased()) }
        let functions = Set(texts.lazy.filter { $0.field == "function_name" }.map(\.text))
        if let function = Self.functionsWithSideEffects.first(where: functions.contains) {
            throw Self.refusal(of: function)
        }
        for name in try namesThatCallFunctionsWithSideEffects() {
            // A macro is also called without parentheses, like current_date, and is a column to the parser then.
            if texts.contains(where: { $0.text == name.text && (name.isMacro || $0.field == "table_name") }) {
                throw Self.refusal(of: name.function, through: name.text)
            }
        }
    }

    /// A view or macro whose definition leads to a function with side effects.
    private struct IndirectName {
        let text: String
        let isMacro: Bool
        let function: String

        /// Whether a definition, as DuckDB writes it, contains the name as a word.
        func occurs(in definition: String) -> Bool {
            let quoted = text.replacingOccurrences(of: "\"", with: "\"\"", options: .literal)
            guard quoted.utf8.allSatisfy(Self.isWord) else { return definition.contains(quoted) }
            return definition.utf8.split(whereSeparator: { !Self.isWord($0) }).contains { $0.elementsEqual(quoted.utf8) }
        }

        /// Whether a definition calls a function of this name.
        func isCalled(in definition: String) -> Bool {
            ["(", "\"("].contains { end in
                definition.ranges(of: text + end).contains { range in
                    definition.utf8[..<range.lowerBound].last.map { !Self.isWord($0) } ?? true
                }
            }
        }

        private static func isWord(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "_") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
        }
    }

    private func namesThatCallFunctionsWithSideEffects() throws -> [IndirectName] {
        var definitions = try rows("""
            SELECT view_name, sql, 'view', database_name FROM system.main.duckdb_views()
            UNION ALL
            SELECT function_name, macro_definition, 'macro', database_name FROM system.main.duckdb_functions()
            WHERE macro_definition IS NOT NULL
            """).map { row in
                (name: (row[0] ?? "").lowercased(), text: (row[1] ?? "").lowercased(), isMacro: row[2] == "macro",
                 isBuiltIn: row[3] == "system")
            }
        var found: [IndirectName] = []
        /// Moves every definition that leads to a function to `found`, and returns how many did.
        func move(_ function: (_ text: String, _ isBuiltIn: Bool) -> String?) -> Int {
            let before = found.count
            definitions.removeAll { definition in
                guard let function = function(definition.text, definition.isBuiltIn) else { return false }
                found.append(IndirectName(text: definition.name, isMacro: definition.isMacro, function: function))
                return true
            }
            return found.count - before
        }
        let direct = Self.functionsWithSideEffects.map { IndirectName(text: $0, isMacro: true, function: $0) }
        guard move({ text, _ in direct.first { $0.isCalled(in: text) }?.function }) > 0 else { return [] }
        // Reads the views whose names it is given.
        found.append(IndirectName(text: "query_table", isMacro: true, function: found[0].function))
        // A built-in view or macro can call a macro of the user by accident of its name, but does not read their views.
        while move({ text, isBuiltIn in found.first { ($0.isMacro || !isBuiltIn) && $0.occurs(in: text) }?.function }) > 0 {}
        return found
    }

    private static func refusal(of function: String, through name: String? = nil) -> DatabaseError {
        let reason = function == "query"
            ? "query() puts a statement together while it runs, so it cannot be checked. Write the statement itself, or use db_execute."
            : "The function \(function)() changes the engine, its files or a sequence. Use db_execute."
        return .queryNotAllowed(name.map { "\($0) can lead to \(function)(). " + reason } ?? reason)
    }

    private static func decoded(_ json: String) -> String {
        (try? JSONDecoder().decode(String.self, from: Data(json.utf8))) ?? json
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
            of: "%@", with: isBareName ? "'\(argument.trimmingCharacters(in: .whitespacesAndNewlines))'" : argument,
            options: .literal)
    }

    private static func withoutLeadingComments(_ sql: String) -> String {
        String(sql.trimmingPrefix(#/(?s)(?:\s|--[^\n]*(?:\n|$)|/\*.*?\*/)*/#))
    }

    /// The text without the semicolons at its end, so that it can stand in parentheses.
    static func withoutTerminator(_ sql: String) -> String {
        String(sql.reversed().drop { $0.isWhitespace || $0 == ";" }.reversed())
    }
}
