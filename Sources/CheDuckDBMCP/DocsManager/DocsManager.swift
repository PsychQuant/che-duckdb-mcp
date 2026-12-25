import Foundation

/// Manages DuckDB documentation download, caching, and access
public actor DocsManager {
    /// Documentation URLs
    private static let llmsURL = "https://duckdb.org/llms.txt"
    private static let docsURL = "https://blobs.duckdb.org/docs/duckdb-docs.md"

    /// Cache directory
    private let cacheDir: URL

    /// Cache file paths
    private var llmsCacheFile: URL { cacheDir.appendingPathComponent("llms.txt") }
    private var docsCacheFile: URL { cacheDir.appendingPathComponent("duckdb-docs.md") }
    private var metadataFile: URL { cacheDir.appendingPathComponent("cache-meta.json") }

    /// How a document is downloaded; tests use no network.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let fetch: Fetch

    /// Where warnings go: stderr, because stdout belongs to MCP.
    private let warn: @Sendable (String) -> Void

    /// Source identifier constants
    private static let llmsSourceName = "llms.txt"
    private static let docsSourceName = "duckdb-docs.md"

    /// Parsed documentation sections (from both sources)
    private var sections: [Section] = []

    /// The search index of these sections
    private(set) var searchEngine = SearchEngine()

    /// One of the two documents
    private struct Document {
        var content = ""
        var sections: [Section] = []
        var lastUpdated: Date?
    }

    private var llms = Document()
    private var docs = Document()

    /// Cache metadata for conditional HTTP
    private var cacheMetadata: CacheMetadata = CacheMetadata()

    /// Whether documentation is loaded
    private var isLoaded: Bool = false

    /// The loading that runs now. There is only one at a time.
    private var loading: Task<Void, Error>?

    /// How many calls wait for a loading now.
    private(set) var waiting = 0

    // MARK: - Public Interface

    public init(
        cacheDir: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/che-duckdb-mcp"),
        fetch: @escaping Fetch = { try await URLSession.shared.data(for: $0) },
        warn: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data("[WARNING] \($0)\n".utf8)) }
    ) {
        self.cacheDir = cacheDir
        self.fetch = fetch
        self.warn = warn
    }

    /// Load the documentation unless it is there. After a failure the next call tries again.
    public func ensureLoaded() async throws {
        if isLoaded { return }
        do {
            try await wait(for: loading ?? startLoading(force: false))
        } catch {
            throw DocsError.notLoaded(reason: error.localizedDescription)
        }
    }

    private func startLoading(force: Bool) -> Task<Void, Error> {
        let task = Task {
            defer { loading = nil }
            try await loadAllSources(force: force)
        }
        loading = task
        return task
    }

    private func wait(for task: Task<Void, Error>) async throws {
        waiting += 1
        defer { waiting -= 1 }
        try await task.value
    }

    /// Get documentation info (per-source)
    public func getDocInfo() -> DocInfo {
        var sources: [SourceInfo] = []

        if !llms.content.isEmpty {
            sources.append(SourceInfo(
                source: Self.llmsURL,
                cachePath: llmsCacheFile.path,
                lastUpdated: llms.lastUpdated,
                sectionCount: llms.sections.count,
                contentSize: llms.content.count
            ))
        }

        if !docs.content.isEmpty {
            sources.append(SourceInfo(
                source: Self.docsURL,
                cachePath: docsCacheFile.path,
                lastUpdated: docs.lastUpdated,
                sectionCount: docs.sections.count,
                contentSize: docs.content.count
            ))
        }

        return DocInfo(
            sources: sources,
            isLoaded: isLoaded,
            totalSectionCount: sections.count
        )
    }

    /// Download both documents again. What was loaded before stays in use when that fails.
    public func refresh() async throws {
        // A loading that runs already may have asked before the documents changed.
        while let loading { try? await wait(for: loading) }
        do {
            try await wait(for: startLoading(force: true))
        } catch {
            throw isLoaded
                ? DocsError.notRefreshed(reason: error.localizedDescription)
                : DocsError.notLoaded(reason: error.localizedDescription)
        }
    }

    /// Get all sections
    public func getAllSections() -> [Section] {
        sections
    }

    /// Get sections by level
    public func getSections(level: Int? = nil, parentId: String? = nil) -> [Section] {
        var result = sections

        if let level = level {
            result = result.filter { $0.level == level }
        }

        if let parentId = parentId {
            result = result.filter { $0.parentId == parentId }
        }

        return result
    }

    /// Get section by ID or title
    public func getSection(id: String? = nil, title: String? = nil, includeChildren: Bool = true) -> Section? {
        var section: Section?

        if let id = id {
            section = sections.first { $0.id == id }
        } else if let title = title {
            let lowerTitle = title.lowercased()
            section = sections.first { $0.title.lowercased().contains(lowerTitle) }
        }

        if var result = section, includeChildren {
            result.children = sections.filter { $0.parentId == result.id }
            return result
        }

        return section
    }

    /// Search documentation (delegates to SearchEngine for TF-IDF in v2)
    public func search(query: String, mode: SearchMode = .all, limit: Int = 10) -> [SearchResult] {
        let lowerQuery = query.lowercased()
        var results: [SearchResult] = []

        for section in sections {
            var score = 0
            var matches: [String] = []

            if mode == .title || mode == .all {
                if section.title.lowercased().contains(lowerQuery) {
                    score += 10
                    matches.append("title")
                }
            }

            if mode == .content || mode == .all {
                if section.content.lowercased().contains(lowerQuery) {
                    score += 5
                    matches.append("content")
                }
            }

            // Bonus for llms.txt source
            if section.source == Self.llmsSourceName {
                score = Int(Double(score) * 1.5)
            }

            if score > 0 {
                results.append(SearchResult(
                    section: section,
                    score: score,
                    matches: matches,
                    snippet: extractSnippet(from: section.content, around: lowerQuery),
                    source: section.source
                ))
            }
        }

        results.sort { $0.score > $1.score }
        return Array(results.prefix(limit))
    }

    /// Get raw content (combined)
    public func getRawContent() -> String {
        docs.content
    }

    // MARK: - Private: Source Loading

    /// Changes what is loaded only at the end, in one step: calls use it while this waits for the network.
    private func loadAllSources(force: Bool) async throws {
        if !isLoaded { loadCacheMetadata() }

        // llms.txt first, because it is small. The documentation can be used without it.
        var newLlms: Document?
        do {
            newLlms = try await loadSource(url: Self.llmsURL, cacheFile: llmsCacheFile, sourceKey: Self.llmsSourceName, force: force)
        } catch {
            warn("Failed to load llms.txt: \(error.localizedDescription)")
        }

        var newDocs: Document?
        do {
            newDocs = try await loadSource(url: Self.docsURL, cacheFile: docsCacheFile, sourceKey: Self.docsSourceName, force: force)
        } catch {
            warn("Failed to load duckdb-docs.md: \(error.localizedDescription)")
            if !force, let cached = try? cachedDocument(docsCacheFile, sourceKey: Self.docsSourceName) {
                warn("Using the cached duckdb-docs.md")
                newDocs = cached
            } else if newLlms == nil {
                throw error
            }
        }

        llms = newLlms ?? llms
        docs = newDocs ?? docs
        sections = llms.sections + docs.sections
        searchEngine.buildIndex(sections: sections)
        isLoaded = true
    }

    /// A text without a heading is not the documentation: some networks answer every address with a page of their own.
    private func document(_ content: String, sourceKey: String, lastUpdated: Date?) throws -> Document {
        var sections = MarkdownParser().parse(content)
        if sections.isEmpty { throw DocsError.invalidContent }
        for i in sections.indices { sections[i].source = sourceKey }
        return Document(content: content, sections: sections, lastUpdated: lastUpdated)
    }

    private func cachedDocument(_ file: URL, sourceKey: String) throws -> Document {
        let content = try String(contentsOf: file, encoding: .utf8)
        let written = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        return try document(content, sourceKey: sourceKey, lastUpdated: cacheMetadata.entries[sourceKey]?.downloadedAt ?? written)
    }

    /// Load a single source with conditional HTTP caching; `force` downloads it whether it changed or not, and never uses the cache.
    private func loadSource(url urlString: String, cacheFile: URL, sourceKey: String, force: Bool) async throws -> Document {
        guard let url = URL(string: urlString) else {
            throw DocsError.invalidURL
        }

        let fm = FileManager.default
        let hasCachedFile = fm.fileExists(atPath: cacheFile.path)
        let entry = cacheMetadata.entries[sourceKey]

        // Build conditional request
        var request = URLRequest(url: url)
        if !force, hasCachedFile, let entry = entry {
            if let etag = entry.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = entry.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        do {
            let (data, response) = try await fetch(request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw DocsError.downloadFailed
            }

            if httpResponse.statusCode == 304, !force {
                // Not modified — use cache, unless it is damaged
                if let cached = try? cachedDocument(cacheFile, sourceKey: sourceKey) { return cached }
                return try await loadSource(url: urlString, cacheFile: cacheFile, sourceKey: sourceKey, force: true)
            }

            guard httpResponse.statusCode == 200 else {
                throw DocsError.downloadFailed
            }

            guard let content = String(data: data, encoding: .utf8) else {
                throw DocsError.invalidContent
            }

            var newEntry = CacheMetadata.CacheEntry(downloadedAt: Date())
            newEntry.etag = httpResponse.value(forHTTPHeaderField: "ETag")
            newEntry.lastModified = httpResponse.value(forHTTPHeaderField: "Last-Modified")
            let downloaded = try document(content, sourceKey: sourceKey, lastUpdated: newEntry.downloadedAt)
            do {
                try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                try content.write(to: cacheFile, atomically: true, encoding: .utf8)
                cacheMetadata.entries[sourceKey] = newEntry
                try saveCacheMetadata()
            } catch {
                // The document is here; only the next start has to download it again.
                warn("Cannot cache \(sourceKey): \(error.localizedDescription)")
            }

            return downloaded
        } catch let error as DocsError {
            throw error
        } catch {
            // Network error — fall back to cache if available
            if !force, hasCachedFile {
                warn("Network error for \(sourceKey), using cache: \(error.localizedDescription)")
                return try cachedDocument(cacheFile, sourceKey: sourceKey)
            }
            throw error
        }
    }

    // MARK: - Private: Cache Metadata

    private func loadCacheMetadata() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            cacheMetadata = try decoder.decode(CacheMetadata.self, from: Data(contentsOf: metadataFile))
        } catch CocoaError.fileReadNoSuchFile {
            // Nothing was downloaded yet.
        } catch {
            // Only needed to ask whether the documents changed.
            warn("Ignoring cache-meta.json: \(error.localizedDescription)")
        }
    }

    private func saveCacheMetadata() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(cacheMetadata)
        try data.write(to: metadataFile, options: .atomic)
    }

    // MARK: - Private: Helpers

    private func extractSnippet(from content: String, around query: String, contextChars: Int = 100) -> String {
        guard let range = content.lowercased().range(of: query) else {
            let endIndex = content.index(content.startIndex, offsetBy: min(contextChars, content.count))
            return String(content[..<endIndex]) + "..."
        }

        let matchStart = content.distance(from: content.startIndex, to: range.lowerBound)
        let snippetStart = max(0, matchStart - contextChars / 2)
        let snippetEnd = min(content.count, matchStart + query.count + contextChars / 2)

        let startIdx = content.index(content.startIndex, offsetBy: snippetStart)
        let endIdx = content.index(content.startIndex, offsetBy: snippetEnd)

        var snippet = String(content[startIdx..<endIdx])

        if snippetStart > 0 { snippet = "..." + snippet }
        if snippetEnd < content.count { snippet = snippet + "..." }

        return snippet
    }
}

// MARK: - Supporting Types

/// Documentation section
public struct Section: Codable, Sendable {
    public let id: String
    public let title: String
    public let level: Int
    public let content: String
    public let startLine: Int
    public let endLine: Int
    public var parentId: String?
    public var children: [Section]
    public var source: String

    public init(id: String, title: String, level: Int, content: String,
                startLine: Int, endLine: Int, parentId: String? = nil,
                children: [Section] = [], source: String = "duckdb-docs.md") {
        self.id = id
        self.title = title
        self.level = level
        self.content = content
        self.startLine = startLine
        self.endLine = endLine
        self.parentId = parentId
        self.children = children
        self.source = source
    }
}

/// Per-source documentation info
public struct SourceInfo: Codable, Sendable {
    public let source: String
    public let cachePath: String
    public let lastUpdated: Date?
    public let sectionCount: Int
    public let contentSize: Int
}

/// Overall documentation info
public struct DocInfo: Codable, Sendable {
    public let sources: [SourceInfo]
    public let isLoaded: Bool
    public let totalSectionCount: Int
}

/// Cache metadata for conditional HTTP requests
public struct CacheMetadata: Codable, Sendable {
    public var entries: [String: CacheEntry]

    public struct CacheEntry: Codable, Sendable {
        public var etag: String?
        public var lastModified: String?
        public var downloadedAt: Date
    }

    public init() {
        entries = [:]
    }
}

/// Search mode
public enum SearchMode: String, Codable, Sendable {
    case title
    case content
    case all
}

/// Search result
public struct SearchResult: Codable, Sendable {
    public let section: Section
    public let score: Int
    public let matches: [String]
    public let snippet: String
    public let source: String
}

/// Documentation errors
public enum DocsError: Error, LocalizedError {
    case invalidURL
    case downloadFailed
    case invalidContent
    case notLoaded(reason: String)
    case notRefreshed(reason: String)
    case sectionNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid documentation URL"
        case .downloadFailed:
            return "Failed to download documentation"
        case .invalidContent:
            return "Invalid documentation content"
        case .notLoaded(let reason):
            return """
                The DuckDB documentation has not been downloaded yet. The next call of a documentation tool tries again. \
                The database tools work without it. (Download: \(reason))
                """
        case .notRefreshed(let reason):
            return "The DuckDB documentation could not be downloaded again. What was loaded before is still used. (Download: \(reason))"
        case .sectionNotFound:
            return "Section not found"
        }
    }
}
