import Foundation
import MCP
import Testing
@testable import CheDuckDBMCP

/// The answers the server puts together itself have to be JSON, whatever text of the user is in them. The tools are called as
/// a client calls them, without documentation.
struct ToolResponseTests {
    private func answer(_ server: CheDuckDBMCPServer, _ tool: String, _ arguments: [String: Value] = [:]) async throws -> String {
        let result = await server.executeToolCall(.init(name: tool, arguments: arguments))
        guard case .text(let text, _, _) = try #require(result.content.first), result.isError != true else {
            throw DatabaseError.queryFailed("\(result.content)")
        }
        return text
    }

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

        let server = await CheDuckDBMCPServer(docsManager: DocsManager())
        let connected = try await answer(server, "db_connect", ["path": .string(path)])
        let fields = try object(connected)
        #expect(fields["path"] as? String == path)
        #expect(fields["success"] as? Bool == true)
        #expect(fields["is_in_memory"] as? Bool == false)
        #expect(fields["is_read_only"] as? Bool == false)
        #expect(FileManager.default.fileExists(atPath: path.replacingOccurrences(of: "\\", with: "/")))
        // A path without special characters can be read, and searched for, in the answer.
        #expect(connected.contains(path) == (name == "plain/file.duckdb" || name.hasPrefix("中文")))
    }

    // spectra-scenario: tool-responses / Text of the user in an answer / documentation that was not found
    @Test(arguments: ["no\"such\\fn", "a\nb", "\", \"error\": \"x"])
    func `What was not found is given back as it was given`(name: String) async throws {
        let server = await CheDuckDBMCPServer(docsManager: DocsManager())
        let function = try object(try await answer(server, "get_function_docs", ["function_name": .string(name)]))
        #expect(function["function_name"] as? String == name)
        #expect(function["error"] as? String == "Function not found")
        let statement = try object(try await answer(server, "get_sql_syntax", ["statement": .string(name)]))
        #expect(statement["statement"] as? String == name)
        #expect(statement["error"] as? String == "SQL syntax not found")
        #expect(function.count == 3 && statement.count == 3)
    }

    @Test func `The other answers keep their fields`() async throws {
        let server = await CheDuckDBMCPServer(docsManager: DocsManager())
        #expect(try object(try await answer(server, "db_info"))["connected"] as? Bool == false)
        let connected = try object(try await answer(server, "db_connect"))
        #expect(connected["path"] is NSNull && connected["is_in_memory"] as? Bool == true)
        let executed = try object(try await answer(server, "db_execute", ["sql": "CREATE TABLE t AS SELECT 1 AS a"]))
        #expect(executed["success"] as? Bool == true && executed["affected_rows"] is Int)
        let functions = try object(try await answer(server, "list_functions"))
        #expect(functions["count"] as? Int == 0 && (functions["functions"] as? [Any])?.isEmpty == true)
    }
}
