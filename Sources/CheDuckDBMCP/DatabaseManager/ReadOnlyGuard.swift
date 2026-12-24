import DuckDB
import Foundation

/// Runs statements for the tools that only read (`db_query`, `db_describe`).
///
/// The decision comes from what DuckDB's parser finds in the text, never from a search in the text:
/// 1. The text has to be one query. The parser says so before anything else happens with it: preparing an
///    `EXPORT DATABASE` already creates the folder.
/// 2. The query must not lead to a function with side effects; see `SideEffects`.
/// 3. It runs in a read-only transaction, in which DuckDB refuses changes to the data, and which is rolled back.
///
/// This is not a sandbox: a query can read every file the process can read, and functions of extensions that the user
/// loaded are not known here.
struct ReadOnlyGuard {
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
    private let sideEffects: SideEffects

    // MARK: - Transaction

    /// Runs `body` in a read-only transaction, or in the transaction the user has open.
    static func run<Result>(on connection: Connection, _ body: (ReadOnlyGuard) throws -> Result) throws -> Result {
        func session(inUserTransaction: Bool) -> ReadOnlyGuard {
            ReadOnlyGuard(connection: connection, sideEffects: SideEffects(connection: connection, inUserTransaction: inUserTransaction))
        }
        if try userTransactionIsOpen(on: connection) { return try body(session(inUserTransaction: true)) }
        try connection.execute("BEGIN TRANSACTION READ ONLY")
        // Never committed: DuckDB lets a read-only transaction create temporary tables, as `read_csv` does for rejected
        // lines, and those would hide tables of the same name.
        defer { try? connection.execute("ROLLBACK") }
        return try body(session(inUserTransaction: false))
    }

    /// Outside a transaction every statement gets a transaction, and an id, of its own. `BEGIN` cannot be used to find
    /// out: inside a transaction it fails and takes the user's transaction with it.
    private static func userTransactionIsOpen(on connection: Connection) throws -> Bool {
        let sql = "SELECT system.main.current_transaction_id()::VARCHAR"
        return try connection.textRows(sql) == connection.textRows(sql)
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
        if let maxRows {
            // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
            // It does not fit into them when a comment follows its semicolon.
            let limited = "SELECT * FROM (\(Self.withoutTerminator(sql))\n) LIMIT \(maxRows)"
            if (try? isOneQuery(limited)) == true {
                try sideEffects.check(limited)
                return try execute(limited)
            }
        }
        try sideEffects.check(sql)
        return try execute(sql)
    }

    /// The name, type and nullability of the columns of a table or view as the catalog has them, without planning a view;
    /// empty when `table` is not the name of one.
    func columnsInCatalog(of table: String) throws -> [[String?]] {
        guard (try? isOneQuery("TABLE \(table)")) == true else { return [] }
        return try connection.textRows("""
            WITH names AS (
                SELECT system.main.json_extract_string(system.main.json_serialize_sql($1::VARCHAR), [
                    '$.statements[0].node.from_table.table_name', '$.statements[0].node.from_table.schema_name',
                    '$.statements[0].node.from_table.catalog_name']) AS name
            ), found AS (
                SELECT columns.*, system.main.dense_rank() OVER (ORDER BY database_name <> 'temp', database_name, schema_name) AS place
                FROM system.main.duckdb_columns() AS columns, names
                WHERE system.main.lower(table_name) = system.main.lower(name[1]) AND CASE
                    WHEN name[3] <> '' THEN database_name = name[3] AND schema_name = name[2]
                    WHEN database_name IN ('temp', system.main.current_database()) AND name[2] = schema_name THEN true
                    WHEN name[2] <> '' THEN database_name = name[2] AND schema_name = 'main'
                    ELSE database_name = 'temp'
                        OR (database_name = system.main.current_database() AND schema_name = system.main.current_schema())
                    END
            )
            SELECT column_name, data_type, CASE WHEN is_nullable THEN 'YES' ELSE 'NO' END FROM found
            WHERE place = 1 ORDER BY column_index
            """, text: "TABLE \(table)")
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
        try sideEffects.check(explained)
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
        let answer = try connection.textRows("""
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

    // MARK: - Text

    // DuckDB's parser does not take EXPLAIN and PRAGMA apart for us. What these patterns find is checked above like any
    // other text; a form they do not know is refused.

    /// The options are words and quoted words only: a comment or another quotation mark could end somewhere else for DuckDB.
    private static let explain = #/(?is)explain\b\s*(?<analyze>analy[sz]e\b)?\s*(?<options>\(\s*(?:analy[sz]e|format)\b(?:[a-z0-9_, \t\r\n]|'[a-z0-9_]+'|"[a-z0-9_]+")*\))?(?<explained>.*)/#
    private static let pragma = #/(?is)pragma(?:\s|--[^\n]*\n|/\*.*?\*/)+(?<name>\w+)\s*(?:\((?<argument>.*)\))?(?:[\s;]|--[^\n]*(?:\n|$)|/\*.*?\*/)*/#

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
        let end: Set<Unicode.Scalar> = [";", " ", "\t", "\n", "\r", "\u{0B}", "\u{0C}"]
        return String(String.UnicodeScalarView(sql.unicodeScalars.reversed().drop(while: end.contains).reversed()))
    }
}
