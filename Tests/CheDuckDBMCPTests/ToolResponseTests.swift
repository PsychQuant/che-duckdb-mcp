import Foundation
import MCP
import Testing
@testable import CheDuckDBMCP

/// The answers the server puts together itself have to be JSON, whatever text of the user is in them.
struct ToolResponseTests {
    private func object(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(json)")
    }

    // spectra-scenario: tool-responses / Text of the user in an answer / the path of a database
    /// DuckDB takes `\` for a separator on every system, so it stands between a folder and a file here.
    @Test(arguments: ["plain/file.duckdb", "a\"b/c\"d.duckdb", "a\"b\\c.duckdb", "line\nbreak/\ttab.duckdb", "中文 é/檔.duckdb"])
    func `The path of a database is given back as it was given`(name: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("che-duckdb-mcp-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path + "/" + name
        let end = try #require(name.lastIndex { $0 == "/" || $0 == "\\" })
        try FileManager.default.createDirectory(atPath: folder.path + "/" + name[..<end], withIntermediateDirectories: true)

        let manager = DatabaseManager()
        try await manager.connect(path: path)
        let answer = try ToolResponse.connected(await manager.getConnectionInfo())
        await manager.disconnect()

        let fields = try object(answer)
        #expect(fields["path"] as? String == path)
        #expect(fields["success"] as? Bool == true)
        #expect(fields["is_in_memory"] as? Bool == false)
        #expect(fields["is_read_only"] as? Bool == false)
        // A path without special characters can be read, and searched for, in the answer.
        #expect(answer.contains(path) == (name == "plain/file.duckdb" || name.hasPrefix("中文")))
    }

    @Test func `A database in memory has no path`() async throws {
        let manager = DatabaseManager()
        try await manager.connect()
        let fields = try object(try ToolResponse.connected(await manager.getConnectionInfo()))
        #expect(fields["path"] is NSNull)
        #expect(fields["is_in_memory"] as? Bool == true)
    }

    // spectra-scenario: tool-responses / Text of the user in an answer / documentation that was not found
    @Test(arguments: ["no\"such\\fn", "a\nb", "\", \"error\": \"x"])
    func `What was not found is given back as it was given`(name: String) throws {
        let function = try object(try ToolResponse.functionNotFound(name))
        #expect(function["function_name"] as? String == name)
        #expect(function["error"] as? String == "Function not found")
        let statement = try object(try ToolResponse.syntaxNotFound(name))
        #expect(statement["statement"] as? String == name)
        #expect(statement["error"] as? String == "SQL syntax not found")
        #expect(function.count == 3 && statement.count == 3)
    }
}
