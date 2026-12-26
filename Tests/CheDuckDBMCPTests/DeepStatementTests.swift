import Foundation
import Testing
@testable import CheDuckDBMCP

/// Deep statements ended the whole process, and these tests with it. DuckDB's limit is 1000.
struct DeepStatementTests {
    enum Shape: CaseIterable {
        case sum
        case chain
        /// Computed for each row of `many`; threads of DuckDB can take part.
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

    // spectra-scenario: statement-depth / A deep statement / in a view
    @Test func `A deep view can be listed, described and read`() async throws {
        let manager = try await manager()
        _ = try await manager.execute("CREATE VIEW deep AS " + Shape.sum.sql(250))
        #expect(try await manager.listTables().map(\.name) == ["deep", "many"])
        #expect(try await manager.getDatabaseInfo().tableCount == 2)
        #expect(try await manager.describeTable("deep").map(\.name) == ["n"])
        #expect(try await manager.scalar("FROM deep") == "250")
    }

    // spectra-scenario: statement-depth / A deep statement / in a file that was not closed
    /// DuckDB reads the definitions when it opens the file, and releases them by recursion too when it closes it. A query here
    /// could end on a thread of DuckDB, whose stack is too small for this definition.
    @Test func `A file with a deep definition can be opened and closed after the server was ended`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        let calls = String(repeating: "abs(", count: 900) + "a" + String(repeating: ")", count: 900)
        _ = try await manager.execute("CREATE TABLE checked (a INTEGER CHECK (\(calls) > 0))")
        for end in ["", ".wal"] { try FileManager.default.copyItem(atPath: db.path + end, toPath: db.file("copy.duckdb") + end) }

        try await manager.connect(path: db.file("copy.duckdb"))
        #expect(await manager.isConnected())
        await manager.disconnect()
        #expect(await manager.isConnected() == false)
    }

    /// No system gives a thread this stack.
    @Test func `Without a new thread the work is done all the same`() throws {
        #expect(try LargeStack.run(stackSize: 1 << 60) { pthread_self() } == pthread_self())
        #expect(try LargeStack.run { pthread_self() } != pthread_self())
        #expect(throws: DatabaseError.self) { try LargeStack.run(stackSize: 1 << 60) { throw DatabaseError.notConnected } }
    }
}
