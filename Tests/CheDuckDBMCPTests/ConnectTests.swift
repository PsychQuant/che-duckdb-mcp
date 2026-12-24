import Foundation
import Testing
@testable import CheDuckDBMCP

struct ConnectTests {
    // spectra-scenario: read-only-queries / Opening with read_only / a file
    @Test func `read_only opens the file read-only in DuckDB itself`() async throws {
        let db = try await TemporaryDatabase()
        let before = try Data(contentsOf: URL(fileURLWithPath: db.path))
        let manager = try await db.connect(readOnly: true)
        #expect(try await manager.scalar("SELECT readonly FROM duckdb_databases() WHERE database_name = 'test'") == "true")
        #expect(await manager.getConnectionInfo().isReadOnly)
        await #expect(throws: DatabaseError.self) { _ = try await manager.execute("DROP TABLE t") }
        #expect(try await manager.rowsInT() == "3")
        await manager.disconnect()
        #expect(try Data(contentsOf: URL(fileURLWithPath: db.path)) == before)
    }

    /// A process that ended without a checkpoint leaves changes in the write-ahead log next to the file.
    @Test func `read_only reads the write-ahead log and leaves it alone`() async throws {
        let db = try await TemporaryDatabase()
        let writer = try await db.connect()
        _ = try await writer.execute("INSERT INTO t VALUES (4, 'w')")
        for suffix in ["", ".wal"] {
            try FileManager.default.copyItem(atPath: db.path + suffix, toPath: db.file("copy.duckdb") + suffix)
        }
        let files = ["copy.duckdb", "copy.duckdb.wal"].map { URL(fileURLWithPath: db.file($0)) }
        let before = try files.map { try Data(contentsOf: $0) }
        let reader = DatabaseManager()
        try await reader.connect(path: db.file("copy.duckdb"), readOnly: true)
        #expect(try await reader.rowsInT() == "4")
        await reader.disconnect()
        #expect(try files.map { try Data(contentsOf: $0) } == before)
    }

    @Test func `Without read_only the file is writable`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        #expect(try await manager.scalar("SELECT readonly FROM duckdb_databases() WHERE database_name = 'test'") == "false")
        _ = try await manager.execute("DROP TABLE t")
        #expect(try await manager.listTables().isEmpty)
    }

    // spectra-scenario: read-only-queries / Opening with read_only / a file that does not exist
    @Test func `read_only does not create a file`() async throws {
        let db = try await TemporaryDatabase()
        let error = await #expect(throws: DatabaseError.self) {
            try await DatabaseManager().connect(path: db.file("missing.duckdb"), readOnly: true)
        }
        guard case .connectionFailed(let reason) = try #require(error) else {
            Issue.record("expected connectionFailed, got \(String(describing: error))")
            return
        }
        #expect(reason.contains("does not exist"))
        #expect(!db.exists("missing.duckdb"))
    }

    // spectra-scenario: read-only-queries / Opening with read_only / other errors on opening
    @Test(arguments: ["text.duckdb", "no/such/folder.duckdb", "no/such/storage version/x.duckdb"])
    func `An I/O error is not reported as a storage version mismatch`(name: String) async throws {
        let db = try await TemporaryDatabase()
        try "not a database".write(toFile: db.file("text.duckdb"), atomically: true, encoding: .utf8)
        let error = await #expect(throws: DatabaseError.self) { try await DatabaseManager().connect(path: db.file(name)) }
        #expect("\(try #require(error))".hasPrefix("connectionFailed"))
    }

    // spectra-scenario: read-only-queries / Opening with read_only / memory
    @Test func `read_only on a database in memory only stops db_execute`() async throws {
        let manager = DatabaseManager()
        try await manager.connect(readOnly: true)
        #expect(try await manager.scalar("SELECT 42") == "42")
        await #expect(throws: DatabaseError.self) { _ = try await manager.execute("CREATE TABLE t (a INTEGER)") }
    }

    // spectra-scenario: read-only-queries / Opening with read_only / a file of a newer storage version
    @Test(arguments: [false, true])
    func `A newer storage version is reported as such`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        // The first 4096 bytes: a checksum of the rest (8 bytes), "DUCK" (4 bytes), the version (8 bytes), and more.
        let file = try FileHandle(forUpdating: URL(fileURLWithPath: db.path))
        var header = [UInt8](try #require(try file.read(upToCount: 4096)))
        header.replaceSubrange(12..<20, with: [0xE7, 0x03, 0, 0, 0, 0, 0, 0])
        header.replaceSubrange(0..<8, with: withUnsafeBytes(of: checksum(header[8...]).littleEndian) { Array($0) })
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Data(header))
        try file.close()
        let error = await #expect(throws: DatabaseError.self) { _ = try await db.connect(readOnly: readOnly) }
        guard case .storageVersionMismatch(_, let suggestion) = try #require(error) else {
            Issue.record("expected storageVersionMismatch, got \(String(describing: error))")
            return
        }
        #expect(suggestion.contains("Upgrade che-duckdb-mcp"))
    }

    /// DuckDB's checksum of a block whose size is a multiple of 8.
    private func checksum(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        stride(from: bytes.startIndex, to: bytes.endIndex, by: 8).reduce(5381) { sum, start in
            let word = bytes[start..<start + 8].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return sum ^ (word &* 0xBF58_476D_1CE4_E5B9)
        }
    }
}
