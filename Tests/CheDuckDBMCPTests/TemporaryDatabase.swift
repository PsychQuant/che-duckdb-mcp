import Foundation
import DuckDB
import Testing
@testable import CheDuckDBMCP

/// A temporary folder with a small DuckDB file and a CSV in it, all generated here. Removed when the test ends.
///
/// `t` has the rows (1, 'x'), (2, 'y'), (3, 'z').
final class TemporaryDatabase {
    let folder: URL
    var path: String { folder.appendingPathComponent("test.duckdb").path }

    init(extraSetup: [String] = []) async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("che-duckdb-mcp-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "a,b\n1,x\n2,y\n3,z\n".write(to: folder.appendingPathComponent("rows.csv"), atomically: true, encoding: .utf8)

        let manager = DatabaseManager()
        try await manager.connect(path: path)
        _ = try await manager.execute("CREATE TABLE t (a INTEGER, b VARCHAR)")
        _ = try await manager.execute("INSERT INTO t VALUES (1, 'x'), (2, 'y'), (3, 'z')")
        for sql in extraSetup {
            _ = try await manager.execute(sql)
        }
        await manager.disconnect()
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    func file(_ name: String) -> String { folder.appendingPathComponent(name).path }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name)) }

    /// Names of everything in the folder, to show that a refused statement left nothing behind.
    func listing() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
    }

    func connect(readOnly: Bool = false) async throws -> DatabaseManager {
        let manager = DatabaseManager()
        try await manager.connect(path: path, readOnly: readOnly)
        return manager
    }
}

extension DatabaseManager {
    /// The first cell of the first row of a query.
    func scalar(_ sql: String) async throws -> String? {
        try await query(sql).rows.first?.first ?? nil
    }

    /// Asked through `execute`, because `query` is what is tested.
    func loggingIsOff() async throws -> Bool {
        try await execute("SELECT 1 FROM duckdb_settings() WHERE name = 'enable_logging' AND value::VARCHAR IN ('0', 'false')") == 1
    }

    func rowsInT() async throws -> String? { try await scalar("SELECT count(*) FROM t") }
}

extension DocsManager {
    /// Documentation with one heading and no functions, which uses neither the network nor the cache of the user. The two small
    /// files stay in the temporary folder of the system.
    static func withoutNetwork() -> DocsManager {
        DocsManager(cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("che-duckdb-mcp-tests-docs")) { request in
            let url = try #require(request.url)
            return (Data("# DuckDB\n".utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }
}
