import DuckDB
import Foundation

/// Runs statements for the tools that only read (`db_query`, `db_describe`).
///
/// The decision comes from what DuckDB's parser finds in the text:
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
        guard try QueryParser.isOneQuery(sql) else {
            return try prepare(checkedExplain(sql)).execute()
        }
        if let maxRows {
            // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
            // It does not fit into them when a comment follows its semicolon.
            let limited = "SELECT * FROM (\(StatementText.withoutTerminator(sql))\n) LIMIT \(maxRows)"
            if (try? QueryParser.isOneQuery(limited)) == true {
                try sideEffects.check(limited)
                // When DuckDB refuses it, the statement itself is tried, so that an error shows the text of the user.
                if let statement = try? prepare(limited) { return try statement.execute() }
            }
        }
        try sideEffects.check(sql)
        return try prepare(sql).execute()
    }

    /// Prepared, not passed to `query`, which would run a second statement.
    private func prepare(_ sql: String) throws -> PreparedStatement {
        try PreparedStatement(connection: connection, query: sql)
    }

    /// `EXPLAIN ANALYZE` runs what it explains. So the explained text is checked on its own, and the statement that runs
    /// is put together from the parts that were checked.
    private func checkedExplain(_ sql: String) throws -> String {
        guard let parts = StatementText.explain(sql), try QueryParser.isOneQuery(parts.explained) else { throw Self.notAQuery }
        try sideEffects.check(parts.explained)
        return "EXPLAIN \(parts.isAnalyze ? "ANALYZE" : "") \(parts.options) \(parts.explained)"
    }

    private static let notAQuery = DatabaseError.queryNotAllowed("""
        Only a single statement that reads is allowed: SELECT, WITH, FROM, VALUES, SHOW, DESCRIBE, SUMMARIZE, \
        PIVOT with an IN list, EXPLAIN of one of these, or a PRAGMA that only reports. Use db_execute for everything else.
        """)

    /// The query a reporting `PRAGMA` stands for, or nil when the text is not a `PRAGMA`.
    private static func queryForPragma(_ sql: String) throws -> String? {
        guard let pragma = StatementText.pragma(sql) else { return nil }
        guard let query = pragma.name.flatMap({ reportingPragmas[$0] }) else {
            throw DatabaseError.queryNotAllowed("""
                Only these PRAGMAs are allowed: \(reportingPragmas.keys.sorted().joined(separator: ", ")). \
                Use db_execute for everything else.
                """)
        }
        return query.replacingOccurrences(of: "%@", with: pragma.argument, options: .literal)
    }

    // MARK: - Looking up without planning

    /// The name, type and nullability of the columns of a table or view as the catalog has them, without planning a view;
    /// empty when `table` is not the name of one.
    func columnsInCatalog(of table: String) throws -> [[String?]] {
        guard (try? QueryParser.isOneQuery("TABLE \(table)")) == true, let query = try QueryParser.parse(["TABLE \(table)"])[0],
            query.tables.count == 1, let name = query.tables.first else { return [] }
        let searchPath = try SearchPath(of: connection)
        let rows = try connection.textRows("""
            SELECT database_name, schema_name, table_name, column_name, data_type, CASE WHEN is_nullable THEN 'YES' ELSE 'NO' END
            FROM system.main.duckdb_columns() ORDER BY column_index
            """)
        let tables = Dictionary(grouping: rows.filter { QueryParser.folded($0[2] ?? "") == name.name }) { Place(database: $0[0], schema: $0[1]) }
        let place = tables.keys.filter { searchPath.canReach($0, by: name) }.min { searchPath.rank($0) < searchPath.rank($1) }
        return place.flatMap { tables[$0] }?.map { Array($0[3...5]) } ?? []
    }
}
