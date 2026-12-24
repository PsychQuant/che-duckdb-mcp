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
        let inUserTransaction = try userTransactionIsOpen(on: connection)
        if !inUserTransaction { try connection.execute("BEGIN TRANSACTION READ ONLY") }
        // Never committed: DuckDB lets a read-only transaction create temporary macros and tables, as `SideEffects` does and
        // `read_csv` for rejected lines.
        defer { if !inUserTransaction { try? connection.execute("ROLLBACK") } }
        let sideEffects = try SideEffects(connection: connection, inUserTransaction: inUserTransaction)
        return try sideEffects.block { try body(ReadOnlyGuard(connection: connection, sideEffects: sideEffects)) }
    }

    /// Outside a transaction every statement gets a transaction, and an id, of its own. `BEGIN` cannot be used to find
    /// out: inside a transaction it fails and takes the user's transaction with it.
    private static func userTransactionIsOpen(on connection: Connection) throws -> Bool {
        let sql = "SELECT system.main.current_transaction_id()::VARCHAR"
        return try connection.textRows(sql) == connection.textRows(sql)
    }

    // MARK: - Checking

    /// Runs one statement that only reads and returns at most `maxRows` rows if DuckDB can apply that limit to it.
    /// - Parameter lineOffset: How many lines the caller has put before the text of the user.
    func read(_ sql: String, maxRows: Int? = nil, lineOffset: Int = 0) throws -> ResultSet {
        if let query = try Self.queryForPragma(sql) {
            return try read(query, maxRows: maxRows)
        }
        guard try QueryParser.isOneQuery(sql) else {
            return try prepare(checkedExplain(sql)).execute()
        }
        try sideEffects.check(sql)
        guard let maxRows else { return try Self.namingLines(lineOffset) { try prepare(sql).execute() } }
        // Safe only because the text is known to be one query: parentheses cannot turn it into something else.
        // It does not fit into them when a comment follows its semicolon.
        let limited = "SELECT * FROM (\n\(StatementText.withoutTerminator(sql))\n) LIMIT \(maxRows)"
        guard (try? QueryParser.isOneQuery(limited)) == true else { return try prepare(sql).execute() }
        let statement: PreparedStatement
        do {
            statement = try prepare(limited)
        } catch {
            // DuckDB can take the text by itself although it refuses it in parentheses. If not, the first error is the one
            // to report: after some errors every other statement only fails because the transaction has ended.
            guard let own = try? prepare(sql) else { return try Self.namingLines(1) { throw error } }
            return try own.execute()
        }
        return try Self.namingLines(1) { try statement.execute() }
    }

    /// Runs `body` and corrects the line that DuckDB's error shows, when `offset` lines stand before the text of the user.
    private static func namingLines<Result>(_ offset: Int, _ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch {
            let message = DatabaseManager.extractMessage(from: error)
            guard offset > 0, let mark = message.range(of: "\nLINE ", options: [.literal, .backwards]),
                let end = message[mark.upperBound...].firstIndex(of: ":"), let line = Int(message[mark.upperBound..<end])
            else { throw DatabaseManager.readError(message) }
            // An error in something the query leads to can point to the start of the whole text, which is not the user's.
            throw DatabaseManager.readError(line > offset
                ? message.replacingCharacters(in: mark.upperBound..<end, with: String(line - offset))
                : message[..<mark.lowerBound].trimmingCharacters(in: .newlines))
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

    /// The name, type and nullability of the columns of a table or view as the catalog has them, without planning a view;
    /// empty when `table` is not the name of one.
    func columnsInCatalog(of table: String) throws -> [[String?]] {
        guard let name = try QueryParser.tableName(table) else { return [] }
        let searchPath = try SearchPath(of: connection)
        let rows = try connection.textRows("""
            SELECT database_name, schema_name, table_name, column_name, data_type, CASE WHEN is_nullable THEN 'YES' ELSE 'NO' END
            FROM system.main.duckdb_columns() ORDER BY column_index
            """)
        let tables = Dictionary(grouping: rows.filter { QueryParser.folded($0[2] ?? "") == name.name }) {
            Place(database: QueryParser.folded($0[0] ?? ""), schema: QueryParser.folded($0[1] ?? ""))
        }
        let place = tables.keys.compactMap { place in searchPath.rank(of: place, catalog: name.catalog, schema: name.schema).map { (place, $0) } }
            .min { $0.1 < $1.1 }?.0
        return place.flatMap { tables[$0] }?.map { Array($0[3...5]) } ?? []
    }
}

/// A schema of a database, with A-Z as a-z.
private struct Place: Hashable {
    let database: String
    let schema: String
}

/// Where DuckDB looks for a table.
private struct SearchPath {
    private let current: Place
    /// The setting as a text; the names in it are not taken apart, only looked for.
    private let setting: String

    init(of connection: Connection) throws {
        let row = try connection.textRows("""
            SELECT system.main.current_database()::VARCHAR, system.main.current_schema()::VARCHAR,
                (SELECT value::VARCHAR FROM system.main.duckdb_settings() WHERE name = 'search_path')
            """)[0]
        current = Place(database: QueryParser.folded(row[0] ?? ""), schema: QueryParser.folded(row[1] ?? ""))
        setting = QueryParser.folded(row[2] ?? "").replacingOccurrences(of: "\"\"", with: "\"", options: .literal)
    }

    /// How early DuckDB looks in a place for a name with this catalog and schema, or nil when it does not. DuckDB reads the
    /// `x` in `x.t` as a schema or as a database.
    func rank(of place: Place, catalog: String, schema: String) -> Int? {
        if !catalog.isEmpty { return catalog == place.database && schema == place.schema ? 0 : nil }
        let isKnownDatabase = ["temp", current.database].contains(place.database) || isInSetting(place.database)
        let isKnownSchema = ["main", current.schema].contains(place.schema) || isInSetting(place.schema)
        if !schema.isEmpty {
            if schema == place.schema, isKnownDatabase { return 0 }
            return schema == place.database && isKnownSchema ? 1 : nil
        }
        guard isKnownDatabase, isKnownSchema else { return nil }
        if place.database == "temp" { return 0 }
        if place == current { return 1 }
        return isInSetting(place.schema) ? 2 : 3
    }

    private func isInSetting(_ name: String) -> Bool { setting.range(of: name, options: .literal) != nil }
}
