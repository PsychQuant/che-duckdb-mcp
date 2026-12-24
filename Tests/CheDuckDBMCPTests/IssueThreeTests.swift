import Foundation
import Testing
@testable import CheDuckDBMCP

/// The calls in the table of issue 3: tools described as read-only that dropped a table or wrote a file.
struct IssueThreeTests {
    // spectra-scenario: read-only-queries / More than one statement / a second statement after the word limit
    @Test(arguments: [false, true])
    func `db_query refuses DROP TABLE after a statement that contains limit`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.query("SELECT 1 LIMIT 1; DROP TABLE t")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    // spectra-scenario: read-only-queries / More than one statement / a second statement after the word limit
    @Test(arguments: [false, true])
    func `db_query refuses COPY TO after a statement that contains limit`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.query("SELECT 1 LIMIT 1; COPY t TO '\(db.file("leak.csv"))'")
        }
        #expect(!db.exists("leak.csv"))
    }

    // spectra-scenario: read-only-queries / More than one statement / a second statement in the arguments of db_describe
    @Test(arguments: [false, true])
    func `db_describe table refuses a second statement`(readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect(readOnly: readOnly)
        await #expect(throws: (any Error).self) {
            _ = try await manager.describeTable("t; DROP TABLE t")
        }
        #expect(try await manager.rowsInT() == "3")
    }

    // spectra-scenario: read-only-queries / More than one statement / a second statement in the arguments of db_describe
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
}
