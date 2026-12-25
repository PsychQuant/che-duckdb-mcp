import Foundation
import Testing
@testable import CheDuckDBMCP

struct RowLimitTests {
    // spectra-scenario: read-only-queries / The word limit in the text / limit in names, comments and clauses
    @Test(arguments: [
        ("SELECT * FROM range(50)", 10, true),
        ("SELECT range AS \"limit\" FROM range(50)", 10, true),
        ("SELECT 'limit' AS word FROM range(50)", 10, true),
        ("SELECT * FROM range(50) -- limit", 10, true),
        ("SELECT * FROM range(50); -- limit", 10, true),
        ("SELECT * FROM range(50) LIMIT 20", 10, true),
        ("SELECT * FROM range(50) LIMIT 10", 10, false),
        ("SELECT * FROM range(50) LIMIT 5", 5, false),
    ] as [(String, Int, Bool)])
    func `The word limit does not change the number of rows`(sql: String, rows: Int, more: Bool) async throws {
        let manager = DatabaseManager()
        try await manager.connect()
        let result = try await manager.query(sql, limit: 10)
        #expect(result.rowCount == rows)
        #expect(result.rows.count == rows)
        #expect(result.hasMoreRows == more)
        let markdown = ResultFormatter().format(result, as: .markdown)
        #expect(markdown.contains("there are more") == more)
    }

    // spectra-scenario: read-only-queries / The word limit in the text / limits at the edges
    @Test func `Limits at the edges`() async throws {
        let manager = DatabaseManager()
        try await manager.connect()
        let sql = "SELECT * FROM range(3)"
        let exact = try await manager.query(sql, limit: 3)
        #expect(exact.rowCount == 3 && !exact.hasMoreRows)
        let none = try await manager.query(sql, limit: 0)
        #expect(none.rows.isEmpty && none.hasMoreRows && none.columns == ["range"])
        let largest = try await manager.query(sql, limit: .max)
        #expect(largest.rowCount == 3 && !largest.hasMoreRows)
        let error = await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql, limit: -1) }
        #expect("\(try #require(error))".contains("limit"))
    }

    @Test func `The order of the rows is kept`() async throws {
        let manager = DatabaseManager()
        try await manager.connect()
        for sql in ["SELECT * FROM range(300000) r(n) ORDER BY n DESC", "SELECT * FROM range(300000) r(n) ORDER BY n DESC LIMIT 5000"] {
            let numbers = try await manager.query(sql, limit: 1000).rows.compactMap { $0[0].flatMap { Int($0) } }
            #expect(numbers == Array((299_000..<300_000).reversed()))
        }
    }
}
