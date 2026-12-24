import Foundation
import Testing
@testable import CheDuckDBMCP

/// The calls in the table of issue 3: tools described as read-only that dropped a table or wrote a file.
struct IssueThreeTests {
    @Test(arguments: [false, true])
    func `db_query refuses DROP TABLE after a statement that contains limit`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.query("SELECT 1 LIMIT 1; DROP TABLE t")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    @Test(arguments: [false, true])
    func `db_query refuses COPY TO after a statement that contains limit`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.query("SELECT 1 LIMIT 1; COPY t TO '\(db.file("leak.csv"))'")
        }
        #expect(!db.exists("leak.csv"))
    }

    @Test(arguments: [false, true])
    func `db_describe table refuses a second statement`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.describeTable("t; DROP TABLE t")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    @Test(arguments: [false, true])
    func `db_describe query refuses a second statement`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.describeQuery("SELECT 1 AS a); DROP TABLE t; --")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    /// Without the word limit the text was wrapped in parentheses, which one closing parenthesis undoes.
    @Test(arguments: [false, true])
    func `db_query refuses a statement that closes the LIMIT wrapper`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.query("SELECT 1 AS a); DROP TABLE t; --")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    @Test func `read_only opens the file read-only in DuckDB itself`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: true)
        #expect(try await manager.scalar("SELECT readonly FROM duckdb_databases() WHERE database_name = 'test'") == "true")
    }
}
