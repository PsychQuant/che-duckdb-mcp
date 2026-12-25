import Foundation
import Testing
@testable import CheDuckDBMCP

/// Deep statements ended the whole process, and these tests with it. DuckDB's limit is 1000.
struct DeepStatementTests {
    enum Shape: CaseIterable {
        case sum
        case chain
        /// Computed for each row of `many`, so on the threads of DuckDB too.
        case calls

        func sql(_ depth: Int) -> String {
            switch self {
            case .sum: "SELECT " + repeatElement("1", count: depth).joined(separator: "+") + " AS n"
            case .chain: "WITH c0 AS (SELECT 1 AS n)" + (1..<depth).map { ", c\($0) AS (FROM c\($0 - 1))" }.joined() + " FROM c\(depth - 1)"
            case .calls: "SELECT max(" + String(repeating: "abs(", count: depth) + "a" + String(repeating: ")", count: depth) + ") AS n FROM many"
            }
        }

        /// Enough to end the process on a stack of 512 KB. In a debug build DuckDB checks the plan again at each level, so
        /// that more would take minutes.
        var depth: Int { self == .chain ? 100 : 250 }
    }

    private func manager() async throws -> DatabaseManager {
        let manager = DatabaseManager()
        try await manager.connect()
        _ = try await manager.execute("SET memory_limit = '1GB'")
        _ = try await manager.execute("CREATE TABLE many AS SELECT 1 AS a FROM range(200000)")
        return manager
    }

    // spectra-scenario: statement-depth / A deep statement / within the limit
    @Test(arguments: Shape.allCases)
    func `A deep statement runs`(shape: Shape) async throws {
        let manager = try await manager()
        let sql = shape.sql(shape.depth)
        #expect(try await manager.scalar(sql) == (shape == .sum ? "\(shape.depth)" : "1"))
        #expect(try await manager.describeQuery(sql).map(\.name) == ["n"])
        #expect(try await manager.execute(sql) == 1)
    }

    // spectra-scenario: statement-depth / A deep statement / over the limit
    @Test(arguments: Shape.allCases)
    func `A statement over the limit is an error, and the next one runs`(shape: Shape) async throws {
        let manager = try await manager()
        let sql = shape.sql(1100)
        let calls: [() async throws -> Void] = [
            { _ = try await manager.query(sql) }, { _ = try await manager.describeQuery(sql) }, { _ = try await manager.execute(sql) },
        ]
        for call in calls {
            let error = await #expect(throws: DatabaseError.self) { try await call() }
            #expect(try #require(error?.errorDescription).contains("Max expression depth limit of 1000 exceeded"))
            #expect(try await manager.scalar("SELECT 42") == "42")
        }
    }

    // spectra-scenario: statement-depth / A deep statement / with a definition that cannot be checked
    /// Then the names in the statement are looked up first, which walks through it once more.
    @Test func `A deep statement runs next to a definition that cannot be checked`() async throws {
        let manager = try await manager()
        _ = try await manager.execute("CREATE SEQUENCE s")
        _ = try await manager.execute("CREATE VIEW odd AS SELECT system.main.nextval('s') AS n")
        #expect(try await manager.scalar(Shape.chain.sql(100)) == "1")
    }
}
