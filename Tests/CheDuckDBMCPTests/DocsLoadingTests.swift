import Foundation
import MCP
import Testing
@testable import CheDuckDBMCP

/// The server without its documentation. Nothing here uses the network or the cache of the user.
final class DocsLoadingTests {
    /// Stands in for the network. It fails until `isUp` is set.
    private actor Network {
        var isUp = false
        private(set) var requests = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var answers: Bool

        init(answers: Bool = true) { self.answers = answers }

        func setUp() { isUp = true }

        /// Lets the requests that got no answer until now go on.
        func answer() {
            answers = true
            waiting.forEach { $0.resume() }
            waiting = []
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            requests += 1
            if !answers { await withCheckedContinuation { waiting.append($0) } }
            guard isUp, let url = request.url else { throw URLError(.notConnectedToInternet) }
            let text = "# DuckDB\n\n## SELECT statement\n\nReads rows of \(url.lastPathComponent).\n"
            return (Data(text.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "x"])))
        }
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("che-duckdb-mcp-tests-\(UUID().uuidString)")
    private var cache: URL { folder.appendingPathComponent("cache") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func docs(_ network: Network) -> DocsManager {
        DocsManager(cacheDir: cache) { try await network.data(for: $0) }
    }

    private func call(_ server: CheDuckDBMCPServer, _ tool: String, _ arguments: [String: Value] = [:]) async throws -> (text: String, failed: Bool) {
        let result = await server.executeToolCall(.init(name: tool, arguments: arguments))
        guard case .text(let text, _, _) = try #require(result.content.first) else { throw DocsError.invalidContent }
        return (text, result.isError == true)
    }

    private let docsCalls: [(String, [String: Value])] = [
        ("search_docs", ["query": "select"]), ("list_sections", [:]), ("get_section", ["title": "SELECT"]),
        ("get_function_docs", ["function_name": "sum"]), ("list_functions", [:]), ("get_sql_syntax", ["statement": "SELECT"]), ("refresh_docs", [:]),
    ]

    // spectra-scenario: docs-source-management / No documentation at the start / no network and no cache
    @Test func `Without network and cache the database tools work and the documentation tools say what is missing`() async throws {
        let network = Network()
        let server = await CheDuckDBMCPServer(docsManager: docs(network))
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "db_query", ["sql": "SELECT 42 AS a"]).text.contains("42"))
        for (tool, arguments) in docsCalls {
            let answer = try await call(server, tool, arguments)
            #expect(answer.failed, "\(tool): \(answer.text)")
            #expect(answer.text.contains("has not been downloaded yet"), "\(tool): \(answer.text)")
        }
        let info = try await call(server, "get_doc_info")
        #expect(!info.failed && info.text.contains("\"isLoaded\" : false"), "\(info.text)")
    }

    // spectra-scenario: docs-source-management / No documentation at the start / the network comes back
    @Test(arguments: [0, 1, 2, 3, 4, 5, 6])
    func `The next call of a documentation tool tries again`(index: Int) async throws {
        let network = Network()
        let manager = docs(network)
        let server = await CheDuckDBMCPServer(docsManager: manager)
        #expect(try await call(server, "search_docs", ["query": "select"]).failed)
        await network.setUp()
        let (tool, arguments) = docsCalls[index]
        let answer = try await call(server, tool, arguments)
        #expect(!answer.failed, "\(tool): \(answer.text)")
        let requests = await network.requests
        // The index is there too, and nothing is downloaded again.
        #expect(try await call(server, "search_docs", ["query": "select"]).text.contains("SELECT statement"))
        #expect(try await call(server, "get_doc_info").text.contains("\"isLoaded\" : true"))
        #expect(await network.requests == requests)
    }

    // spectra-scenario: docs-source-management / No documentation at the start / a network that does not answer
    @Test func `The database tools do not wait for a network that does not answer`() async throws {
        let network = Network(answers: false)
        let server = await CheDuckDBMCPServer(docsManager: docs(network))
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "db_query", ["sql": "SELECT 42 AS a"]).text.contains("42"))
        // Calls that come while the documentation is loading wait for that one.
        async let first = call(server, "search_docs", ["query": "select"])
        async let second = call(server, "list_sections")
        while await network.requests == 0 { await Task.yield() }
        await network.setUp()
        await network.answer()
        #expect(try await first.text.contains("SELECT statement"))
        #expect(try await second.failed == false)
        #expect(await network.requests == 2)
    }

    // spectra-scenario: docs-source-management / No documentation at the start / only the cache
    // spectra-scenario: docs-source-management / Cache metadata is read on startup
    @Test func `Without network the cache is used, also when its metadata cannot be read`() async throws {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try "# Cached\n\n## Window functions\n\ntext\n".write(to: cache.appendingPathComponent("duckdb-docs.md"), atomically: true, encoding: .utf8)
        try "not JSON".write(to: cache.appendingPathComponent("cache-meta.json"), atomically: true, encoding: .utf8)
        let server = await CheDuckDBMCPServer(docsManager: docs(Network()))
        let answer = try await call(server, "search_docs", ["query": "window"])
        #expect(!answer.failed && answer.text.contains("Window functions"), "\(answer.text)")
    }

    @Test func `A cache folder that cannot be made does not stop the server`() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "a file".write(to: cache, atomically: true, encoding: .utf8)
        let server = await CheDuckDBMCPServer(docsManager: docs(Network()))
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "list_sections").text.contains("has not been downloaded yet"))
    }
}
