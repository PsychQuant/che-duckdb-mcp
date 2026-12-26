import Foundation
import MCP
import Testing
@testable import CheDuckDBMCP

/// The server without its documentation. Nothing here uses the network or the cache of the user.
@Suite(.timeLimit(.minutes(1)))
final class DocsLoadingTests {
    /// Stands in for the network. It fails until `isUp` is set. What it sends names the version, and has that as its ETag.
    private actor Network {
        private var isUp: Bool
        private var answers: Bool
        private var version = "v1"
        private var next: (version: String, after: Int)?
        private var page: String?
        private(set) var requests: [URLRequest] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(isUp: Bool = false, answers: Bool = true) {
            self.isUp = isUp
            self.answers = answers
        }

        func setUp(_ isUp: Bool = true) { self.isUp = isUp }
        /// The requests after this number of them get this version.
        func publish(_ version: String, after count: Int = 0) { next = (version, count) }
        /// `llms.txt` has this text now, and the other document is gone.
        func showOnly(_ page: String) { self.page = page }

        /// Lets the requests that got no answer until now go on.
        func answer() {
            answers = true
            waiting.forEach { $0.resume() }
            waiting = []
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            if let next, requests.count > next.after { version = next.version }
            let version = version
            if !answers { await withCheckedContinuation { waiting.append($0) } }
            guard isUp, let url = request.url else { throw URLError(.notConnectedToInternet) }
            if page != nil, url.lastPathComponent != "llms.txt" { throw URLError(.fileDoesNotExist) }
            let known = request.value(forHTTPHeaderField: "If-None-Match") == version
            let text = page ?? """
                # DuckDB

                ## SELECT statement

                Reads rows.

                ## sum(arg)

                `sum(arg)` adds up.

                ## About \(url.lastPathComponent)

                This is \(version) of \(url.lastPathComponent).

                """
            let headers = ["ETag": version, "Last-Modified": "date of \(version)"]
            return (known ? Data() : Data(text.utf8), try #require(HTTPURLResponse(url: url, statusCode: known ? 304 : 200, httpVersion: nil, headerFields: headers)))
        }
    }

    private final class Warnings: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = []
        func add(_ text: String) { lock.withLock { texts.append(text) } }
        func contains(_ text: String) -> Bool { lock.withLock { texts.contains { $0.contains(text) } } }
    }

    private let warnings = Warnings()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("che-duckdb-mcp-tests-\(UUID().uuidString)")
    private var cache: URL { folder.appendingPathComponent("cache") }
    private var metadata: URL { cache.appendingPathComponent("cache-meta.json") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Fails after 20 seconds. The network answers then, so that no call of the test waits for ever.
    private func wait(_ network: Network, until isTrue: () async -> Bool) async throws {
        for _ in 0..<2000 {
            if await isTrue() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        await network.answer()
        Issue.record("What the test waits for did not happen")
    }

    /// Fails after 20 seconds, unless it is cancelled before. The network answers then, for a call that waits although it should not.
    private func limit(_ network: Network) -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(20))
            Issue.record("A call waited for the network")
            await network.answer()
        }
    }

    /// The version of each document that the sections have.
    private func versions(_ manager: DocsManager) async -> [String] {
        await manager.getAllSections().compactMap { section in
            ["v1", "v2"].first { section.content.contains("This is \($0) of") }.map { "\(section.source) \($0)" }
        }
    }

    private func docs(_ network: Network) -> DocsManager {
        DocsManager(cacheDir: cache, fetch: { try await network.data(for: $0) }, warn: { [warnings] in warnings.add($0) })
    }

    private func call(_ server: CheDuckDBMCPServer, _ tool: String, _ arguments: [String: Value] = [:]) async throws -> (text: String, failed: Bool) {
        let result = await server.executeToolCall(.init(name: tool, arguments: arguments))
        guard case .text(let text, _, _) = try #require(result.content.first) else { throw DocsError.invalidContent }
        return (text, result.isError == true)
    }

    /// Each documentation tool, and what its answer has when the documentation is there. `get_doc_info` is the last one.
    private static let docsCalls: [(tool: String, arguments: [String: Value], answer: String)] = [
        ("search_docs", ["query": "rows"], "SELECT statement"), ("list_sections", [:], "SELECT statement"),
        ("get_section", ["title": "SELECT"], "Reads rows."), ("get_function_docs", ["function_name": "sum"], "adds up"),
        ("list_functions", [:], "\"sum\""), ("get_sql_syntax", ["statement": "SELECT"], "Reads rows."),
        ("refresh_docs", [:], "\"sources_loaded\" : 2"), ("get_doc_info", [:], "\"isLoaded\" : true"),
    ]

    // spectra-scenario: docs-source-management / No documentation at the start / no network and no cache
    @Test func `Without network and cache the database tools work and the documentation tools say what is missing`() async throws {
        let server = await CheDuckDBMCPServer(docsManager: docs(Network()))
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "db_query", ["sql": "SELECT 42 AS a"]).text.contains("42"))
        for (tool, arguments, _) in Self.docsCalls.dropLast() {
            let answer = try await call(server, tool, arguments)
            #expect(answer.failed, "\(tool): \(answer.text)")
            #expect(answer.text.contains("has not been downloaded yet"), "\(tool): \(answer.text)")
        }
        let info = try await call(server, "get_doc_info")
        #expect(!info.failed && info.text.contains("\"isLoaded\" : false"), "\(info.text)")
        #expect(!warnings.contains("cache-meta.json"))
    }

    // spectra-scenario: docs-source-management / No documentation at the start / the network comes back
    @Test(arguments: docsCalls.indices)
    func `The next call of a documentation tool tries again`(index: Int) async throws {
        let network = Network()
        let server = await CheDuckDBMCPServer(docsManager: docs(network))
        #expect(try await call(server, "search_docs", ["query": "rows"]).failed)
        await network.setUp()
        let (tool, arguments, expected) = Self.docsCalls[index]
        let answer = try await call(server, tool, arguments)
        #expect(!answer.failed && answer.text.contains(expected), "\(tool): \(answer.text)")
        let requests = await network.requests.count
        // The others have it too, and nothing is downloaded again.
        for (tool, arguments, expected) in Self.docsCalls where tool != "refresh_docs" {
            let answer = try await call(server, tool, arguments)
            #expect(!answer.failed && answer.text.contains(expected), "\(tool): \(answer.text)")
        }
        #expect(await network.requests.count == requests)
    }

    // spectra-scenario: docs-source-management / No documentation at the start / a network that does not answer
    @Test func `The database tools do not wait for a network that does not answer`() async throws {
        let network = Network(isUp: true, answers: false)
        let timer = limit(network)
        let manager = docs(network)
        let server = await CheDuckDBMCPServer(docsManager: manager)
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "db_query", ["sql": "SELECT 42 AS a"]).text.contains("42"))
        async let first = call(server, "search_docs", ["query": "rows"])
        async let second = call(server, "list_sections")
        // These two and the loading at the start
        try await wait(network) { await manager.waiting == 3 }
        try await wait(network) { await !network.requests.isEmpty }
        #expect(await network.requests.count == 1)
        timer.cancel()
        await network.answer()
        #expect(try await first.text.contains("SELECT statement"))
        #expect(try await second.text.contains("SELECT statement"))
        #expect(await network.requests.count == 2)
    }

    // spectra-scenario: docs-source-management / Documentation is downloaded again / while it is loading
    @Test func `A refresh waits for the loading at the start and its documents stay`() async throws {
        let network = Network(answers: false)
        let manager = docs(network)
        let server = await CheDuckDBMCPServer(docsManager: manager)
        async let refresh = call(server, "refresh_docs")
        try await wait(network) { await manager.waiting == 2 }
        // Time for a download that should not start yet
        try await Task.sleep(for: .milliseconds(50))
        #expect(await network.requests.count == 1)
        await network.setUp()
        // The first loading gets the old version of both documents.
        await network.publish("v2", after: 2)
        await network.answer()
        #expect(try await refresh.text.contains("\"sources_loaded\" : 2"))
        #expect(await network.requests.map { $0.url?.lastPathComponent } == ["llms.txt", "duckdb-docs.md", "llms.txt", "duckdb-docs.md"])
        let info = await manager.getDocInfo()
        #expect(info.totalSectionCount == 8 && info.sources.map(\.sectionCount) == [4, 4], "\(info)")
        #expect(await versions(manager) == ["llms.txt v2", "duckdb-docs.md v2"])
        let found = try await call(server, "search_docs", ["query": "v2"]).text
        #expect(found.contains("v2 of llms.txt") && found.contains("v2 of duckdb-docs.md"), "\(found)")
    }

    // spectra-scenario: docs-source-management / Documentation is downloaded again / it changed, and then the network is gone
    @Test(arguments: [true, false])
    func `A refresh downloads both documents, and one that fails changes nothing`(cacheIsThere: Bool) async throws {
        let network = Network(isUp: true)
        let manager = docs(network)
        let server = await CheDuckDBMCPServer(docsManager: manager)
        try await manager.ensureLoaded()
        #expect(await versions(manager) == ["llms.txt v1", "duckdb-docs.md v1"])
        await network.publish("v2")
        #expect(try await call(server, "refresh_docs").failed == false)
        #expect(await network.requests.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        #expect(await versions(manager) == ["llms.txt v2", "duckdb-docs.md v2"])

        await network.setUp(false)
        if !cacheIsThere { try FileManager.default.removeItem(at: cache) }
        let before = try await call(server, "get_doc_info").text
        let answer = try await call(server, "refresh_docs")
        #expect(answer.failed && answer.text.contains("What was loaded before is still used"), "\(answer.text)")
        #expect(try await call(server, "get_doc_info").text == before)
        #expect(await versions(manager) == ["llms.txt v2", "duckdb-docs.md v2"])
    }

    // spectra-scenario: docs-source-management / Documentation is downloaded again / only one of the two
    @Test func `A refresh that gets only llms txt is no failure, whatever its text is`() async throws {
        let network = Network(isUp: true)
        let manager = docs(network)
        let server = await CheDuckDBMCPServer(docsManager: manager)
        try await manager.ensureLoaded()
        await network.publish("v2")
        await network.showOnly("no heading")
        let answer = try await call(server, "refresh_docs")
        #expect(!answer.failed, "\(answer.text)")
        #expect(await versions(manager) == ["duckdb-docs.md v1"])
        let llms = try #require(await manager.getDocInfo().sources.first)
        #expect(llms.source.hasSuffix("llms.txt") && llms.contentSize == 10 && llms.sectionCount == 0, "\(llms)")
        #expect(try String(contentsOf: cache.appendingPathComponent("llms.txt"), encoding: .utf8) == "no heading")
    }

    // spectra-scenario: docs-source-management / Cache is still valid (304 Not Modified)
    // spectra-scenario: docs-source-management / Cache metadata is read on startup
    @Test func `The next start asks only whether the documents changed`() async throws {
        let network = Network(isUp: true)
        try await docs(network).ensureLoaded()
        let before = try Data(contentsOf: metadata)
        let manager = docs(network)
        try await manager.ensureLoaded()
        #expect(try Data(contentsOf: metadata) == before)
        let asked = await network.requests.suffix(2)
        #expect(asked.map { $0.value(forHTTPHeaderField: "If-None-Match") } == ["v1", "v1"])
        #expect(asked.map { $0.value(forHTTPHeaderField: "If-Modified-Since") } == ["date of v1", "date of v1"])
        #expect(await manager.getDocInfo().totalSectionCount == 8)
        #expect(!warnings.contains("cache-meta.json"))
    }

    // spectra-scenario: docs-source-management / Cache metadata is read on startup
    @Test(arguments: [true, false])
    func `Metadata that cannot be read gets a warning, and the documents are downloaded`(isFolder: Bool) async throws {
        let network = Network(isUp: true)
        try await docs(network).ensureLoaded()
        try FileManager.default.removeItem(at: metadata)
        if isFolder {
            try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        } else {
            try "not JSON".write(to: metadata, atomically: true, encoding: .utf8)
        }
        let manager = docs(network)
        try await manager.ensureLoaded()
        #expect(warnings.contains("Ignoring cache-meta.json"))
        #expect(await network.requests.suffix(2).allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        #expect(await manager.getDocInfo().totalSectionCount == 8)
    }

    // spectra-scenario: docs-source-management / No documentation at the start / only the cache
    @Test func `Without network the cache is used, also when its metadata cannot be read`() async throws {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try "# Cached\n\n## Window functions\n\ntext\n".write(to: cache.appendingPathComponent("duckdb-docs.md"), atomically: true, encoding: .utf8)
        try "not JSON".write(to: metadata, atomically: true, encoding: .utf8)
        let server = await CheDuckDBMCPServer(docsManager: docs(Network()))
        let answer = try await call(server, "search_docs", ["query": "window"])
        #expect(!answer.failed && answer.text.contains("Window functions"), "\(answer.text)")
        #expect(warnings.contains("Ignoring cache-meta.json"))
    }

    // spectra-scenario: docs-source-management / No documentation at the start / a cached text without a heading
    @Test(arguments: ["search_docs", "refresh_docs"])
    func `A cached llms txt without a heading does not end the attempts to load`(tool: String) async throws {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try "".write(to: cache.appendingPathComponent("llms.txt"), atomically: true, encoding: .utf8)
        let network = Network()
        let server = await CheDuckDBMCPServer(docsManager: docs(network))
        let answer = try await call(server, tool, ["query": "rows"])
        #expect(answer.failed && answer.text.contains("has not been downloaded yet"), "\(answer.text)")
        await network.setUp()
        #expect(try await call(server, "search_docs", ["query": "rows"]).text.contains("SELECT statement"))
    }

    // spectra-scenario: docs-source-management / The cache cannot be written
    @Test func `A cache folder that cannot be made does not keep the documentation away`() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "a file".write(to: cache, atomically: true, encoding: .utf8)
        let server = await CheDuckDBMCPServer(docsManager: docs(Network(isUp: true)))
        #expect(try await call(server, "db_connect").failed == false)
        #expect(try await call(server, "search_docs", ["query": "rows"]).text.contains("SELECT statement"))
        #expect(warnings.contains("Cannot cache duckdb-docs.md"))
    }

    // spectra-scenario: docs-source-management / The cache cannot be written / a cached file that cannot be replaced
    @Test func `A document that could not be cached does not get the metadata of the new one`() async throws {
        let network = Network(isUp: true)
        try await docs(network).ensureLoaded()
        await network.publish("v2")
        let locked = cache.appendingPathComponent("llms.txt").path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked)
        let manager = docs(network)
        try await manager.ensureLoaded()
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked)
        #expect(warnings.contains("Cannot cache llms.txt"))
        #expect(await versions(manager) == ["llms.txt v2", "duckdb-docs.md v2"])
        let next = docs(network)
        try await next.ensureLoaded()
        #expect(await versions(next) == ["llms.txt v2", "duckdb-docs.md v2"])
    }
}
