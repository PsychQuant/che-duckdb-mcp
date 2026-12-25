import Foundation
import DuckDB

/// Manages DuckDB database connections and query execution. Everything that DuckDB does here is done in `LargeStack.run`.
public actor DatabaseManager {
    /// Current database instance
    private var database: Database?

    /// Current connection
    private var connection: Connection?

    /// Current database path (nil = in-memory)
    private var currentPath: String?

    /// Read-only mode flag
    private var isReadOnly: Bool = false

    /// The tables and views of the user. `information_schema.tables` has the same rows, but it reads `duckdb_views` by a
    /// name that something of the user can have too.
    private static let tablesAndViews = """
        (SELECT schema_name AS table_schema, table_name, CASE WHEN temporary THEN 'LOCAL TEMPORARY' ELSE 'BASE TABLE' END AS table_type
            FROM system.main.duckdb_tables()
         UNION ALL SELECT schema_name, view_name, 'VIEW' FROM system.main.duckdb_views() WHERE NOT internal)
        """

    // MARK: - Public Interface

    public init() {}

    /// Pinned duckdb-swift revision for version reporting
    /// Tag v1.6.0-dev3343 (commit 4d9fb7c) — engine newer than R duckdb 1.5.2 writer
    static let swiftBindingRevision = "4d9fb7c"

    /// Extract a human-readable message from a DuckDB error.
    ///
    /// `DuckDB.DatabaseError` is an enum whose cases carry the underlying DuckDB
    /// message in a `reason: String?` associated value. The default
    /// `error.localizedDescription` bridges to NSError and produces opaque
    /// strings like "error 4" that drop the reason. This helper pattern-matches
    /// the enum to surface the real message.
    ///
    /// Note: DuckDB error messages may include file paths, schema / column
    /// names, and SQL fragments. This is acceptable for local-use MCP
    /// contexts; sanitization would be required before any remote / shared
    /// deployment.
    static func extractMessage(from error: Error) -> String {
        if let db = error as? DuckDB.DatabaseError {
            switch db {
            case .appenderFailedToAppendItem(let reason),
                 .appenderFailedToEndRow(let reason),
                 .appenderFailedToFlush(let reason),
                 .appenderFailedToInitialize(let reason),
                 .connectionQueryError(let reason),
                 .databaseFailedToInitialize(let reason),
                 .preparedStatementFailedToInitialize(let reason),
                 .preparedStatementFailedToBindParameter(let reason),
                 .preparedStatementQueryError(let reason):
                if let r = reason, !r.isEmpty { return r }
                return String(describing: db)
            default:
                return String(describing: db)
            }
        }
        return error.localizedDescription
    }

    /// Connect to a DuckDB database
    /// - Parameters:
    ///   - path: Database file path. nil for in-memory database.
    ///   - readOnly: Whether DuckDB opens the file read-only. A database in memory has no such mode; there the flag
    ///     only makes `execute` refuse to run.
    public func connect(path: String? = nil, readOnly: Bool = false) async throws {
        try LargeStack.run {
            // Close existing connection if any
            close()

            do {
                if let path = path {
                    // Storage version compatibility check
                    if let versionInfo = self.readStorageVersion(at: path) {
                        // Log version for diagnostics; actual compatibility is enforced by DuckDB itself
                        FileHandle.standardError.write(Data("[INFO] Database storage version: \(versionInfo)\n".utf8))
                    }

                    let fileURL = URL(fileURLWithPath: path)
                    let store = try Database.Store.file(at: fileURL)
                    let config = Database.Configuration()
                    if readOnly {
                        try config.setValue("READ_ONLY", forKey: "access_mode")
                    }
                    database = try Database(store: store, configuration: config)
                } else {
                    // In-memory database — skip version check
                    database = try Database(store: .inMemory)
                }

                connection = try database?.connect()
                currentPath = path
                isReadOnly = readOnly
            } catch {
                let errorMsg = Self.extractMessage(from: error)
                // DuckDB reports a version mismatch as an IO Error, like a missing or locked file. Only its two wordings
                // for the version are told apart here; any other IO Error keeps its own message.
                let words = errorMsg.replacingOccurrences(of: path ?? "", with: "", options: .literal)
                if words.contains("file with version number") || words.contains("storage version") {
                    throw DatabaseError.storageVersionMismatch(
                        details: errorMsg,
                        suggestion: "The database file was created with a newer DuckDB version. Upgrade che-duckdb-mcp or use the DuckDB CLI to export/re-import the data."
                    )
                }
                throw DatabaseError.connectionFailed(errorMsg)
            }
        }
    }

    /// Read storage format version from a .duckdb file header
    /// Returns a description string or nil if the file can't be read
    private func readStorageVersion(at path: String) -> String? {
        guard let fileHandle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { fileHandle.closeFile() }

        // DuckDB storage version is at offset 0x30 (48 bytes)
        fileHandle.seek(toFileOffset: 0x30)
        let data = fileHandle.readData(ofLength: 8)
        guard data.count >= 8 else { return nil }

        let version = data.withUnsafeBytes { $0.load(as: UInt64.self) }
        return "v\(version)"
    }

    /// Disconnect from current database
    public func disconnect() async {
        try? LargeStack.run { close() }
    }

    private func close() {
        connection = nil
        database = nil
        currentPath = nil
        isReadOnly = false
    }

    /// Check if connected to a database
    public func isConnected() -> Bool {
        return connection != nil
    }

    /// Get current connection info
    public func getConnectionInfo() -> ConnectionInfo {
        ConnectionInfo(
            isConnected: connection != nil,
            path: currentPath,
            isInMemory: currentPath == nil && connection != nil,
            isReadOnly: isReadOnly
        )
    }

    /// Run one statement that only reads and return its rows
    /// - Parameters:
    ///   - sql: One statement; `ReadOnlyGuard` decides whether it only reads
    ///   - limit: Maximum number of rows to return
    /// - Returns: Query result set
    public func query(_ sql: String, limit: Int = 1000) async throws -> QueryResultSet {
        try LargeStack.run {
            guard limit >= 0 else {
                throw DatabaseError.invalidParameter("limit must not be negative")
            }
            // One row more than asked for shows whether there are more.
            let maxRows = limit == .max ? nil : limit + 1
            return try read { try extractResultSet(from: $0.read(sql, maxRows: maxRows), limit: limit) }
        }
    }

    /// Run `body` with the checks of the tools that only read
    private func read<Result>(_ body: (ReadOnlyGuard) throws -> Result) throws -> Result {
        guard let conn = connection else {
            throw DatabaseError.notConnected
        }
        do {
            return try ReadOnlyGuard.run(on: conn, body)
        } catch let error as DatabaseError {
            throw error
        } catch {
            throw Self.readError(Self.extractMessage(from: error))
        }
    }

    /// DuckDB has already refused the statement; this only words the refusal for the user of the tools.
    static func readError(_ message: String) -> DatabaseError {
        if let refusal = SideEffects.refusal(for: message) { return refusal }
        if message.contains("read-only mode") {
            return .queryNotAllowed("The statement changes data. (DuckDB: \(message))")
        }
        return .queryFailed(message)
    }

    /// Execute a DDL/DML statement (CREATE, INSERT, UPDATE, DELETE, etc.)
    /// - Parameter sql: SQL statement
    /// - Returns: Number of affected rows (if applicable)
    public func execute(_ sql: String) async throws -> Int {
        try LargeStack.run {
            guard let conn = connection else {
                throw DatabaseError.notConnected
            }

            // Check if read-only
            if isReadOnly {
                throw DatabaseError.readOnlyViolation
            }

            do {
                let result = try conn.query(sql)
                // DuckDB doesn't return affected rows directly for all operations
                // Return row count if available
                return Int(result.rowCount)
            } catch {
                throw DatabaseError.executionFailed(Self.extractMessage(from: error))
            }
        }
    }

    /// List all tables and optionally views
    /// - Parameters:
    ///   - includeViews: Whether to include views
    ///   - schema: Filter by schema name
    /// - Returns: List of table information
    public func listTables(includeViews: Bool = true, schema: String? = nil) async throws -> [TableInfo] {
        try LargeStack.run {
            guard let conn = connection else {
                throw DatabaseError.notConnected
            }

            var sql = """
                SELECT table_schema, table_name, table_type
                FROM \(Self.tablesAndViews)
                WHERE table_schema NOT IN ('information_schema', 'pg_catalog')
                """

            if !includeViews {
                sql += " AND table_type = 'BASE TABLE'"
            }

            if schema != nil {
                sql += " AND table_schema = $1"
            }

            sql += " ORDER BY table_schema, table_name"

            do {
                let statement = try PreparedStatement(connection: conn, query: sql)
                if let schema { try statement.bind(schema, at: 1) }
                let result = try statement.execute()
                var tables: [TableInfo] = []

                let schemaCol = result[DBInt(0)].cast(to: String.self)
                let nameCol = result[DBInt(1)].cast(to: String.self)
                let typeCol = result[DBInt(2)].cast(to: String.self)

                for i: DBInt in 0..<result.rowCount {
                    let schema = schemaCol[i] ?? ""
                    let name = nameCol[i] ?? ""
                    let type = typeCol[i] ?? ""

                    tables.append(TableInfo(
                        schema: schema,
                        name: name,
                        type: type == "VIEW" ? .view : .table
                    ))
                }

                return tables
            } catch {
                throw DatabaseError.queryFailed(Self.extractMessage(from: error))
            }
        }
    }

    /// Describe a table's structure
    /// - Parameter table: Table name (optionally schema-qualified) or a quoted file name. What a query refuses is described
    ///   only by its whole name, `database.schema.name`.
    /// - Returns: Column information
    public func describeTable(_ table: String) async throws -> [ColumnInfo] {
        try LargeStack.run {
            do {
                return try describe("DESCRIBE \(table)", lineOffset: nil)
            } catch let refusal as DatabaseError {
                // DuckDB plans a view to describe it. One that may not be planned can still be looked up.
                // Then the advice is for a name and not for a query.
                guard case .queryNotAllowed(let reason, _) = refusal, let name = try QueryParser.tableName(table) else { throw refusal }
                guard name.isWhole else {
                    throw DatabaseError.queryNotAllowed(reason, advice: """
                        If \(table) is the name of a table or view, db_describe gives its columns for the whole name, \
                        database.schema.name.
                        """)
                }
                let columns = try read { try $0.columnsInCatalog(of: name) }
                guard !columns.isEmpty else {
                    throw DatabaseError.queryNotAllowed(reason, advice: "There is no table or view \(table).")
                }
                return columns.map { ColumnInfo(name: $0[0] ?? "", type: $0[1] ?? "", nullable: $0[2] == "YES") }
            }
        }
    }

    /// Describe a query's result structure
    /// - Parameter query: SQL query
    /// - Returns: Column information for the result
    public func describeQuery(_ query: String) async throws -> [ColumnInfo] {
        try LargeStack.run {
            do {
                return try describe("DESCRIBE (\n\(StatementText.withoutTerminator(query))\n)", lineOffset: 1)
            } catch let error as DatabaseError {
                // A comment after the semicolon does not fit into the parentheses. Without them a name is a table, not a query.
                guard (try? QueryParser.isOneQuery(query)) == true, let columns = try? describe("DESCRIBE \(query)") else { throw error }
                return columns
            }
        }
    }

    private func describe(_ sql: String, lineOffset: Int? = 0) throws -> [ColumnInfo] {
        try read { session in
            let result = try session.read(sql, lineOffset: lineOffset)
            // `DESCRIBE TABLES` lists tables and has other columns.
            guard result.columnCount >= 3, result[0].name == "column_name" else {
                throw DatabaseError.invalidParameter("Not the name of a table or a query")
            }
            let names = result[0].cast(to: String.self)
            let types = result[1].cast(to: String.self)
            let nullable = result[2].cast(to: String.self)
            return (0..<result.rowCount).map { row in
                ColumnInfo(name: names[row] ?? "", type: types[row] ?? "", nullable: nullable[row] == "YES")
            }
        }
    }

    /// Get database information
    public func getDatabaseInfo() async throws -> DatabaseInfo {
        try LargeStack.run {
            guard let conn = connection else {
                throw DatabaseError.notConnected
            }

            let version: String
            let tableCount: Int64

            do {
                // Get DuckDB version
                let versionResult = try conn.query("SELECT system.main.version()")
                version = versionResult[DBInt(0)].cast(to: String.self)[DBInt(0)] ?? "unknown"

                // Get table count
                let tableCountResult = try conn.query("""
                    SELECT system.main.count_star() FROM \(Self.tablesAndViews)
                    WHERE table_schema NOT IN ('information_schema', 'pg_catalog')
                    """)
                tableCount = tableCountResult[DBInt(0)].cast(to: Int64.self)[DBInt(0)] ?? 0
            } catch {
                throw DatabaseError.queryFailed(Self.extractMessage(from: error))
            }

            return DatabaseInfo(
                version: version,
                swiftBindingRevision: Self.swiftBindingRevision,
                path: currentPath,
                isInMemory: currentPath == nil,
                isReadOnly: isReadOnly,
                tableCount: Int(tableCount)
            )
        }
    }

    // MARK: - Private Helpers

    private func extractResultSet(from result: ResultSet, limit: Int) -> QueryResultSet {
        var columns: [String] = []
        var types: [String] = []
        var rows: [[String?]] = []

        // Extract column names and types
        for i: DBInt in 0..<result.columnCount {
            let col = result[i]
            columns.append(col.name)
            types.append(col.underlyingDatabaseType.description)
        }

        // Extract rows
        let rowCount = min(Int(result.rowCount), limit)
        for rowIdx in 0..<rowCount {
            var row: [String?] = []
            for colIdx: DBInt in 0..<result.columnCount {
                let value = extractCellValue(from: result, row: DBInt(rowIdx), column: colIdx)
                row.append(value)
            }
            rows.append(row)
        }

        return QueryResultSet(
            columns: columns,
            types: types,
            rows: rows,
            rowCount: rows.count,
            hasMoreRows: Int(result.rowCount) > limit
        )
    }

    private func extractCellValue(from result: ResultSet, row: DBInt, column: DBInt) -> String? {
        let col = result[column]
        let dataType = col.underlyingDatabaseType

        // Handle based on the underlying type
        switch dataType {
        case .varchar, .blob:
            return col.cast(to: String.self)[row]

        case .boolean:
            if let value = col.cast(to: Bool.self)[row] {
                return String(value)
            }

        case .tinyint:
            if let value = col.cast(to: Int8.self)[row] {
                return String(value)
            }

        case .smallint:
            if let value = col.cast(to: Int16.self)[row] {
                return String(value)
            }

        case .integer:
            if let value = col.cast(to: Int32.self)[row] {
                return String(value)
            }

        case .bigint:
            if let value = col.cast(to: Int64.self)[row] {
                return String(value)
            }

        case .utinyint:
            if let value = col.cast(to: UInt8.self)[row] {
                return String(value)
            }

        case .usmallint:
            if let value = col.cast(to: UInt16.self)[row] {
                return String(value)
            }

        case .uinteger:
            if let value = col.cast(to: UInt32.self)[row] {
                return String(value)
            }

        case .ubigint:
            if let value = col.cast(to: UInt64.self)[row] {
                return String(value)
            }

        case .float:
            if let value = col.cast(to: Float.self)[row] {
                return String(value)
            }

        case .double:
            if let value = col.cast(to: Double.self)[row] {
                return String(value)
            }

        case .decimal:
            if let value = col.cast(to: Decimal.self)[row] {
                return "\(value)"
            }

        case .date:
            if let value = col.cast(to: Date.self)[row] {
                return String(describing: value)
            }

        case .timestamp, .timestampS, .timestampMS, .timestampNS:
            if let value = col.cast(to: Timestamp.self)[row] {
                return String(describing: value)
            }

        case .time:
            if let value = col.cast(to: Time.self)[row] {
                return String(describing: value)
            }

        case .interval:
            if let value = col.cast(to: Interval.self)[row] {
                return String(describing: value)
            }

        case .uuid:
            if let value = col.cast(to: UUID.self)[row] {
                return value.uuidString
            }

        default:
            // For unknown types, try String conversion
            return col.cast(to: String.self)[row]
        }

        return nil
    }
}

// MARK: - Supporting Types

/// Connection information
public struct ConnectionInfo: Codable, Sendable {
    public let isConnected: Bool
    public let path: String?
    public let isInMemory: Bool
    public let isReadOnly: Bool
}

/// Table information
public struct TableInfo: Codable, Sendable {
    public let schema: String
    public let name: String
    public let type: TableType

    public enum TableType: String, Codable, Sendable {
        case table = "TABLE"
        case view = "VIEW"
    }
}

/// Column information
public struct ColumnInfo: Codable, Sendable {
    public let name: String
    public let type: String
    public let nullable: Bool
}

/// Database information
public struct DatabaseInfo: Codable, Sendable {
    public let version: String
    public let swiftBindingRevision: String
    public let path: String?
    public let isInMemory: Bool
    public let isReadOnly: Bool
    public let tableCount: Int
}

/// Query result set
public struct QueryResultSet: Codable, Sendable {
    public let columns: [String]
    public let types: [String]
    public let rows: [[String?]]
    public let rowCount: Int
    /// Whether the statement produced more rows than `rows` holds
    public let hasMoreRows: Bool
}

/// Database errors
public enum DatabaseError: Error, LocalizedError {
    case notConnected
    case connectionFailed(String)
    case queryFailed(String)
    case executionFailed(String)
    case queryNotAllowed(_ reason: String, advice: String = "Use db_execute.")
    case readOnlyViolation
    case invalidParameter(String)
    case storageVersionMismatch(details: String, suggestion: String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to a database. Use db_connect first."
        case .connectionFailed(let msg):
            return "Connection failed: \(msg)"
        case .queryFailed(let msg):
            return "Query failed: \(msg)"
        case .executionFailed(let msg):
            return "Execution failed: \(msg)"
        case .queryNotAllowed(let reason, let advice):
            return "Query not allowed: \(reason) \(advice)"
        case .readOnlyViolation:
            return "Cannot execute write operations in read-only mode"
        case .invalidParameter(let msg):
            return "Invalid parameter: \(msg)"
        case .storageVersionMismatch(let details, let suggestion):
            return "Storage version mismatch: \(details). \(suggestion)"
        }
    }
}
