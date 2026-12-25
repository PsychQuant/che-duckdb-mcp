import DuckDB
import Foundation

/// Runs statements for the tools that only read (`db_query`, `db_describe`).
///
/// DuckDB decides, in three steps:
/// 1. The text has to be one query. The parser says so before anything else happens with it: preparing an
///    `EXPORT DATABASE` already creates the folder.
/// 2. While the query runs, functions with side effects cannot be called; see `SideEffects`.
/// 3. It runs in a read-only transaction, in which DuckDB refuses changes to the data, and which is rolled back.
///
/// This is not a sandbox: a query can read every file the process can read, and functions of extensions that the user
/// loaded are not known here.
struct ReadOnlyGuard {
    /// `PRAGMA`s that only report, and the query each one stands for. The parser does not take the `PRAGMA`
    /// form apart, so the query is checked and run instead. `%@` is the argument.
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
        func runInTransaction(ofUser: Bool) throws -> Result {
            let sideEffects = try SideEffects(connection: connection, inUserTransaction: ofUser)
            return try sideEffects.block { try body(ReadOnlyGuard(connection: connection, sideEffects: sideEffects)) }
        }
        guard try userTransactionIsOpen(on: connection) else {
            try connection.execute("BEGIN TRANSACTION READ ONLY")
            // Never committed: DuckDB lets a read-only transaction create temporary macros and tables, as `SideEffects`
            // does and `read_csv` for rejected lines.
            defer { try? connection.execute("ROLLBACK") }
            return try runInTransaction(ofUser: false)
        }
        let tables = try TemporaryTables(on: connection)
        let result: Result
        do {
            result = try runInTransaction(ofUser: true)
        } catch {
            // Fails when the error ended the transaction, and then there is nothing to take out.
            try? tables.restore()
            throw error
        }
        try tables.restore()
        return result
    }

    /// Outside a transaction every statement gets a transaction, and an id, of its own. `BEGIN` cannot be used to find
    /// out: inside a transaction it fails and takes the user's transaction with it.
    private static func userTransactionIsOpen(on connection: Connection) throws -> Bool {
        let sql = "SELECT system.main.current_transaction_id()::VARCHAR"
        return try connection.textRows(sql) == connection.textRows(sql)
    }

    // MARK: - Checking

    /// Runs one statement that only reads and whose columns are all text, such as a `DESCRIBE`. The binding of DuckDB does not
    /// know every type, and ends the process when it is asked for the type of such a column.
    /// - Parameter lineOffset: How many lines the caller has put before the text of the user, or nil when the text was put
    ///   together from parts of it. An error then does not show a line.
    func read(_ sql: String, lineOffset: Int?) throws -> ResultSet {
        guard try QueryParser.isOneQuery(sql) else { throw Self.notAQuery }
        try sideEffects.check(sql)
        return try Self.namingLines(lineOffset) { try prepare(sql).execute() }
    }

    /// Runs one statement that only reads and returns at most `maxRows` rows if DuckDB can apply that limit to it.
    /// - Returns: The rows with every value as DuckDB writes it as a text. When `hasTypes`, the second half of the columns has
    ///   the types of those in the first half, in every row.
    func readAsText(_ sql: String, maxRows: Int?, lineOffset: Int? = 0) throws -> (result: ResultSet, hasTypes: Bool) {
        if let query = try Self.queryForPragma(sql) {
            return try readAsText(query, maxRows: maxRows, lineOffset: nil)
        }
        guard try QueryParser.isOneQuery(sql) else {
            let explain = try checkedExplain(sql)
            return (try Self.namingLines(nil) { try prepare(explain).execute() }, false)
        }
        try sideEffects.check(sql)
        let query = try Self.asText(sql, maxRows: maxRows)
        return (try Self.namingLines(lineOffset.map { $0 + 1 }) { try prepare(query).execute() }, true)
    }

    /// The query that has the values of `sql` as texts and then the types of its columns.
    private static func asText(_ sql: String, maxRows: Int?) throws -> String {
        func around(_ query: String) -> String {
            """
            SELECT COLUMNS(*)::VARCHAR, system.main.typeof(COLUMNS(*)) FROM (
            \(query)
            )\(maxRows.map { " LIMIT \($0)" } ?? "")
            """
        }
        // Parentheses cannot turn a text into something else that is one query by itself, and the parser is asked again.
        let query = around(StatementText.withoutTerminator(sql))
        do {
            guard try QueryParser.isOneQuery(query) else { throw notAQuery }
            return query
        } catch {
            // It does not fit into parentheses when a comment follows its semicolon.
            guard let query = QueryParser.withoutSemicolons(sql).map(around), (try? QueryParser.isOneQuery(query)) == true else { throw error }
            return query
        }
    }

    /// Runs `body` and corrects the line that DuckDB's error shows, when `offset` lines stand before the text of the user.
    /// Without an offset the line is left out.
    private static func namingLines<Result>(_ offset: Int?, _ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch {
            let message = DatabaseManager.extractMessage(from: error)
            guard offset != 0, let mark = message.range(of: "\nLINE ", options: [.literal, .backwards]),
                let end = message[mark.upperBound...].firstIndex(of: ":"), let line = Int(message[mark.upperBound..<end])
            else { throw DatabaseManager.readError(message) }
            // An error in something the query leads to can point to the start of the whole text, which is not the user's.
            guard let offset, line > offset else {
                throw DatabaseManager.readError(message[..<mark.lowerBound].trimmingCharacters(in: .newlines))
            }
            throw DatabaseManager.readError(message.replacingCharacters(in: mark.upperBound..<end, with: String(line - offset)))
        }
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
        PIVOT with an IN list, EXPLAIN of one of these, or a PRAGMA that only reports.
        """, advice: "Use db_execute for everything else.")

    /// The query a reporting `PRAGMA` stands for, or nil when the text is not a `PRAGMA`.
    private static func queryForPragma(_ sql: String) throws -> String? {
        guard let pragma = StatementText.pragma(sql) else { return nil }
        guard let query = pragma.name.flatMap({ reportingPragmas[$0] }) else {
            let allowed = reportingPragmas.keys.sorted().joined(separator: ", ")
            throw DatabaseError.queryNotAllowed("Only these PRAGMAs are allowed: \(allowed).", advice: "Use db_execute for everything else.")
        }
        guard query.contains("%@") || pragma.argument.isEmpty else {
            throw DatabaseError.queryFailed("PRAGMA \(pragma.name ?? "") does not take an argument")
        }
        return query.replacingOccurrences(of: "%@", with: pragma.argument, options: .literal)
    }

    // MARK: - Looking up without planning

    /// The name, type and nullability of the columns of a table or view as the catalog has them, without planning a view.
    /// Empty when there is none with this name.
    func columnsInCatalog(of table: QueryParser.TableName) throws -> [[String?]] {
        try connection.textRows("""
            SELECT database_name, schema_name, table_name, column_name, data_type, CASE WHEN is_nullable THEN 'YES' ELSE 'NO' END
            FROM system.main.duckdb_columns() ORDER BY column_index
            """)
            .filter { $0[0...2].map { QueryParser.folded($0 ?? "") } == [table.catalog, table.schema, table.name] }
            .map { Array($0[3...5]) }
    }
}

/// The temporary tables before a query in a transaction of the user.
///
/// DuckDB lets a query that reads fill temporary tables: `read_csv` keeps the lines it rejects there, in new tables or in
/// those of an earlier call. A transaction of the user is not rolled back, so what a query added is taken out again.
private struct TemporaryTables {
    private let connection: Connection
    private let rows: [String: Int]
    private let types: Set<String>

    init(on connection: Connection) throws {
        self.connection = connection
        (rows, types) = try Self.read(connection)
    }

    /// Takes out what was added since this was made.
    func restore() throws {
        let (rowsNow, typesNow) = try Self.read(connection)
        for (table, count) in rowsNow {
            guard let before = rows[table] else {
                try connection.execute("DROP TABLE \(Self.path(table))")
                continue
            }
            guard count > before else { continue }
            // New rows are the last ones.
            try connection.execute("""
                DELETE FROM \(Self.path(table)) WHERE rowid IN (SELECT rowid FROM \(Self.path(table)) ORDER BY rowid DESC LIMIT \(count - before))
                """)
        }
        for type in typesNow.subtracting(types) { try connection.execute("DROP TYPE \(Self.path(type))") }
    }

    private static func read(_ connection: Connection) throws -> (rows: [String: Int], types: Set<String>) {
        var rows: [String: Int] = [:]
        let place = "database_name = 'temp' AND schema_name = 'main'"
        for table in try connection.textRows("SELECT table_name FROM system.main.duckdb_tables() WHERE \(place)").compactMap(\.[0]) {
            rows[table] = try connection.textRows("SELECT system.main.count_star()::VARCHAR FROM \(path(table))")[0][0].flatMap(Int.init)
        }
        return (rows, Set(try connection.textRows("SELECT type_name FROM system.main.duckdb_types() WHERE \(place)").compactMap(\.[0])))
    }

    private static func path(_ name: String) -> String {
        "temp.main.\"\(name.replacingOccurrences(of: "\"", with: "\"\"", options: .literal))\""
    }
}
