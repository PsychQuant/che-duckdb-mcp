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

    /// Runs one statement that only reads and returns at most `maxRows` rows if DuckDB can apply that limit to it.
    /// - Parameter lineOffset: How many lines the caller has put before the text of the user, or nil when the text was put
    ///   together from parts of it. An error then does not show a line.
    func read(_ sql: String, maxRows: Int? = nil, lineOffset: Int? = 0) throws -> ResultSet {
        if let query = try Self.queryForPragma(sql) {
            return try read(query, maxRows: maxRows, lineOffset: nil)
        }
        guard try QueryParser.isOneQuery(sql) else {
            let explain = try checkedExplain(sql)
            return try Self.namingLines(nil) { try prepare(explain).execute() }
        }
        try sideEffects.check(sql)
        guard let maxRows else { return try Self.namingLines(lineOffset) { try prepare(sql).execute() } }
        // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
        // It does not fit into them when a comment follows its semicolon.
        let limited = "SELECT * FROM (\n\(StatementText.withoutTerminator(sql))\n) LIMIT \(maxRows)"
        guard (try? QueryParser.isOneQuery(limited)) == true else {
            return try Self.namingLines(lineOffset) { try prepare(sql).execute() }
        }
        let offsetInLimited = lineOffset.map { $0 + 1 }
        let statement: PreparedStatement
        do {
            statement = try prepare(limited)
        } catch {
            // DuckDB can take the text by itself although it refuses it in parentheses. If not, the first error is the one
            // to report: after some errors every other statement only fails because the transaction has ended.
            guard let own = try? prepare(sql) else { return try Self.namingLines(offsetInLimited) { throw error } }
            return try Self.namingLines(lineOffset) { try own.execute() }
        }
        return try Self.namingLines(offsetInLimited) { try statement.execute() }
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
        guard query.contains("%@") || pragma.argument.isEmpty else {
            throw DatabaseError.queryFailed("PRAGMA \(pragma.name ?? "") does not take an argument")
        }
        return query.replacingOccurrences(of: "%@", with: pragma.argument, options: .literal)
    }

    // MARK: - Looking up without planning

    /// The name, type and nullability of the columns of a table or view as the catalog has them, without planning a view.
    /// Those of `information_schema` are left out: `TABLES` is a word of `DESCRIBE`, not the name of one of them.
    /// Empty when `table` is not the name of one, and nil when it fits more than one: which of them DuckDB takes is not
    /// worked out here. Throws DuckDB's error when DuckDB finds none by this name, as for one in another schema.
    func columnsInCatalog(of table: String) throws -> [[String?]]? {
        guard let name = try QueryParser.tableName(table) else { return [] }
        let rows = try connection.textRows("""
            SELECT database_name, schema_name, table_name, column_name, data_type, CASE WHEN is_nullable THEN 'YES' ELSE 'NO' END
            FROM system.main.duckdb_columns() WHERE schema_name <> 'information_schema' ORDER BY column_index
            """)
        let tables = Dictionary(grouping: rows.filter { row in
            let place = row[0...2].map { QueryParser.folded($0 ?? "") }
            guard place[2] == name.name else { return false }
            if !name.catalog.isEmpty { return place[0] == name.catalog && place[1] == name.schema }
            // DuckDB reads the `x` in `x.t` as a schema or as a database.
            return name.schema.isEmpty || name.schema == place[1] || name.schema == place[0]
        }) { Array($0[0...2]) }
        guard tables.count < 2 else { return nil }
        guard let columns = tables.values.first else { return [] }
        // The text for `pragma_show` cannot hold a name with a quote.
        if name.catalog.isEmpty, !(name.schema + name.name).contains("\"") {
            // DuckDB looks the name up when this is prepared. It would plan a view only when this runs.
            let path = [name.schema, name.name].filter { !$0.isEmpty }.map { "\"\($0)\"" }.joined(separator: ".")
            let text = path.replacingOccurrences(of: "'", with: "''", options: .literal)
            _ = try Self.namingLines(nil) { try prepare("FROM system.main.pragma_show('\(text)')") }
        }
        return columns.map { Array($0[3...5]) }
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
