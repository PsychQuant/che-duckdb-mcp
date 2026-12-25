# docs-source-management Specification

## Purpose

TBD - created by archiving change 'v2-upgrade'. Update Purpose after archive.

## Requirements

### Requirement: Dual documentation source loading

The system SHALL download and parse two documentation sources when it starts:
1. `https://duckdb.org/llms.txt` (lightweight LLM reference, ~3KB)
2. `https://blobs.duckdb.org/docs/duckdb-docs.md` (full documentation, ~5MB)

Each source SHALL be stored in a separate cache file and parsed independently.

The server SHALL answer requests while this runs, and also when it fails: the database tools do not need the documentation. A documentation tool SHALL wait for it. When neither source could be had, the next call of a documentation tool, including `refresh_docs`, SHALL try again, and when that fails too the tool SHALL return an error that says that the documentation has not been downloaded. `get_doc_info` SHALL then return `isLoaded` as false instead of an error.

There SHALL be only one loading at a time, and it SHALL change what the tools use only when it has ended, in one step. `refresh_docs` SHALL wait for a loading that runs, and SHALL then download both documents again whether they changed or not, without using the cache. A document that cannot be had SHALL stay as it was loaded before. When that is so for both, `refresh_docs` SHALL return an error that says that the download failed and that what was loaded before is still used.

A document that was downloaded and cannot be written to the cache SHALL be used all the same, with a warning.

#### Scenario: Both sources loaded successfully

- **WHEN** the MCP server starts and both URLs are reachable
- **THEN** both `llms.txt` and `duckdb-docs.md` SHALL be downloaded and cached
- **AND** sections from both sources SHALL be available for search

#### Scenario: llms.txt download fails

- **WHEN** the `llms.txt` URL returns an error or is unreachable
- **THEN** the system SHALL log a warning and continue with only `duckdb-docs.md`
- **AND** all documentation tools SHALL remain functional

#### Scenario: duckdb-docs.md download fails

- **WHEN** the `duckdb-docs.md` URL returns an error or is unreachable
- **THEN** the system SHALL log a warning and continue with only `llms.txt` if available
- **AND** if neither source is available and no cache exists, the documentation tools SHALL return an error indicating documentation is unavailable

#### Scenario: No documentation at the start

- **WHEN** the MCP server starts and neither source can be downloaded
- **THEN** the server SHALL start, and the database tools SHALL work

##### Example: no network and no cache

- **GIVEN** no network and an empty cache
- **WHEN** `db_connect`, `db_query`, each documentation tool and `get_doc_info` are called
- **THEN** the first two work, the documentation tools return the error, and `get_doc_info` returns `isLoaded` as false

##### Example: the network comes back

- **GIVEN** a server that started without network and cache
- **WHEN** the network is there and any documentation tool is called
- **THEN** it returns what it finds, the search works too, and the following calls download nothing

##### Example: a network that does not answer

- **GIVEN** a network that takes requests and does not answer them
- **WHEN** `db_connect` and `db_query` are called, and then two documentation tools at once
- **THEN** the first two work at once, and the other two wait for the same download

##### Example: only the cache

- **GIVEN** no network, a cached `duckdb-docs.md` and a `cache-meta.json` that is not JSON
- **WHEN** `search_docs` is called
- **THEN** it searches the cached document

#### Scenario: Documentation is downloaded again

- **WHEN** `refresh_docs` is called
- **THEN** both documents are downloaded again, and the documentation tools use the new ones

##### Example: while it is loading

- **GIVEN** a server whose first download has no answer yet
- **WHEN** `refresh_docs` is called, and then both documents change and the network answers
- **THEN** the documents are downloaded once more after the first download has ended, and `get_doc_info`, the sections and the search have both new documents

##### Example: it changed, and then the network is gone

- **GIVEN** a server with loaded documentation, with its cache or with the cache removed
- **WHEN** both documents change and `refresh_docs` is called, and then the network goes away and it is called again
- **THEN** the first call gets the new documents; the second returns the error, and `get_doc_info` and the sections stay the same

#### Scenario: The cache cannot be written

- **WHEN** a document is downloaded and the cache folder cannot be made, or the cached file cannot be replaced
- **THEN** the documentation tools SHALL use it, and the system SHALL log a warning
- **AND** the metadata SHALL still belong to the file that is there, so that the next start gets the new document

##### Example: a cached file that cannot be replaced

- **GIVEN** a cache of both documents whose `llms.txt` is locked
- **WHEN** both documents change and the server starts, and then the file is unlocked and the server starts again
- **THEN** both starts have both new documents

---
### Requirement: Conditional HTTP caching with ETag and Last-Modified

The system SHALL store the `ETag` and `Last-Modified` response headers from each documentation download. On subsequent cache checks, the system SHALL send conditional HTTP requests using `If-None-Match` (for ETag) and `If-Modified-Since` (for Last-Modified).

#### Scenario: Cache is still valid (304 Not Modified)

- **WHEN** cache validation is triggered and the server responds with HTTP 304
- **THEN** the system SHALL use the existing cached file without re-downloading
- **AND** the cache metadata (ETag, Last-Modified) SHALL remain unchanged

#### Scenario: Cache is stale (200 OK with new content)

- **WHEN** cache validation is triggered and the server responds with HTTP 200
- **THEN** the system SHALL replace the cached file with the new content
- **AND** the cache metadata SHALL be updated with the new ETag and Last-Modified values
- **AND** the search index SHALL be rebuilt from the new content

#### Scenario: Cache validation fails (network error)

- **WHEN** cache validation is triggered but the HTTP request fails
- **THEN** the system SHALL use the existing cached file if it exists
- **AND** the system SHALL log a warning about the failed validation


<!-- @trace
source: v2-upgrade
updated: 2026-04-12
code:
  - .agents/skills/spectra-discuss/SKILL.md
  - .remember/logs/autonomous/save-202136.log
  - .remember/logs/autonomous/save-192925.log
  - .remember/logs/autonomous/save-202126.log
  - .remember/logs/autonomous/save-202251.log
  - .remember/logs/autonomous/save-192859.log
  - .remember/logs/autonomous/save-202543.log
  - .remember/logs/autonomous/save-192947.log
  - .remember/logs/autonomous/save-202257.log
  - .remember/logs/autonomous/save-202523.log
  - .remember/logs/autonomous/save-202642.log
  - .remember/logs/autonomous/save-202824.log
  - .remember/logs/autonomous/save-202513.log
  - .remember/logs/autonomous/save-202900.log
  - Sources/CheDuckDBMCP/DocsManager/DocsManager.swift
  - .remember/logs/autonomous/save-200916.log
  - .remember/logs/autonomous/save-202450.log
  - .remember/logs/autonomous/save-200228.log
  - .remember/logs/autonomous/save-202638.log
  - .remember/logs/autonomous/save-201116.log
  - .remember/logs/autonomous/save-193024.log
  - .remember/logs/autonomous/save-201953.log
  - .remember/logs/autonomous/save-200356.log
  - .remember/logs/autonomous/save-200607.log
  - .remember/logs/autonomous/save-200743.log
  - .remember/logs/autonomous/save-202659.log
  - .agents/skills/spectra-archive/SKILL.md
  - .remember/logs/autonomous/save-201907.log
  - .remember/logs/autonomous/save-193027.log
  - .remember/logs/autonomous/save-200518.log
  - .remember/logs/autonomous/save-202654.log
  - .remember/logs/autonomous/save-202816.log
  - .remember/logs/autonomous/save-194035.log
  - .remember/logs/autonomous/save-200903.log
  - .remember/logs/autonomous/save-200511.log
  - .remember/logs/autonomous/save-201147.log
  - .remember/logs/autonomous/save-203224.log
  - .remember/logs/autonomous/save-202116.log
  - .remember/logs/autonomous/save-200105.log
  - .remember/logs/autonomous/save-200448.log
  - .remember/logs/autonomous/save-200549.log
  - .remember/logs/autonomous/save-201504.log
  - .remember/logs/autonomous/save-195915.log
  - .remember/logs/autonomous/save-192943.log
  - .remember/logs/autonomous/save-200203.log
  - .remember/logs/autonomous/save-192908.log
  - .remember/logs/autonomous/save-200553.log
  - .remember/logs/autonomous/save-203202.log
  - .remember/logs/autonomous/save-203234.log
  - .remember/logs/autonomous/save-203351.log
  - CHANGELOG.md
  - .remember/logs/autonomous/save-194101.log
  - .remember/logs/autonomous/save-195006.log
  - Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift
  - Sources/CheDuckDBMCP/Server.swift
  - .remember/logs/autonomous/save-195031.log
  - .remember/logs/autonomous/save-202634.log
  - .remember/logs/autonomous/save-194112.log
  - .remember/logs/autonomous/save-202904.log
  - .remember/logs/autonomous/save-203217.log
  - .remember/logs/autonomous/save-200620.log
  - .remember/logs/autonomous/save-195906.log
  - .remember/logs/autonomous/save-195911.log
  - .remember/logs/autonomous/save-202207.log
  - .remember/logs/autonomous/save-194051.log
  - .remember/logs/autonomous/save-194118.log
  - .remember/logs/autonomous/save-200403.log
  - .remember/logs/autonomous/save-202837.log
  - Package.swift
  - .remember/logs/autonomous/save-201103.log
  - .agents/skills/spectra-propose/SKILL.md
  - .remember/logs/autonomous/save-195957.log
  - .remember/logs/autonomous/save-192946.log
  - .remember/logs/autonomous/save-200414.log
  - .remember/logs/autonomous/save-192927.log
  - .remember/logs/autonomous/save-194059.log
  - .remember/logs/autonomous/save-194041.log
  - .remember/tmp/save-session.pid
  - .remember/logs/autonomous/save-202334.log
  - AGENTS.md
  - .remember/logs/autonomous/save-200502.log
  - .remember/logs/autonomous/save-200658.log
  - .remember/logs/autonomous/save-192950.log
  - .remember/logs/autonomous/save-192920.log
  - .remember/logs/autonomous/save-192919.log
  - .agents/skills/spectra-ingest/SKILL.md
  - .remember/logs/autonomous/save-194110.log
  - .remember/logs/autonomous/save-195035.log
  - .remember/logs/autonomous/save-195905.log
  - .remember/logs/autonomous/save-200232.log
  - .remember/logs/autonomous/save-200506.log
  - .remember/logs/autonomous/save-202318.log
  - .agents/skills/spectra-audit/SKILL.md
  - .remember/logs/autonomous/save-200005.log
  - .remember/logs/autonomous/save-200908.log
  - .remember/logs/autonomous/save-203213.log
  - .remember/logs/autonomous/save-200321.log
  - .remember/logs/autonomous/save-200541.log
  - .remember/logs/autonomous/save-202444.log
  - .remember/logs/autonomous/save-202646.log
  - .remember/logs/autonomous/save-200325.log
  - .remember/logs/autonomous/save-202245.log
  - .remember/logs/autonomous/save-200633.log
  - .remember/logs/autonomous/save-201943.log
  - .remember/logs/autonomous/save-193002.log
  - .remember/logs/autonomous/save-200427.log
  - .remember/logs/autonomous/save-202531.log
  - CLAUDE.md
  - .remember/logs/autonomous/save-202159.log
  - .remember/logs/autonomous/save-195851.log
  - .agents/skills/spectra-apply/SKILL.md
  - .remember/logs/autonomous/save-202822.log
  - .remember/logs/autonomous/save-200342.log
  - .remember/logs/autonomous/save-201123.log
  - .remember/logs/autonomous/save-201859.log
  - .remember/logs/autonomous/save-201111.log
  - .remember/logs/autonomous/save-202842.log
  - .remember/logs/autonomous/save-203346.log
  - .remember/logs/autonomous/save-203352.log
  - .remember/logs/autonomous/save-200223.log
  - .remember/logs/autonomous/save-202926.log
  - .remember/logs/autonomous/save-193021.log
  - .remember/logs/autonomous/save-200146.log
  - .agents/skills/spectra-debug/SKILL.md
  - .remember/logs/autonomous/save-200630.log
  - .remember/logs/autonomous/save-194957.log
  - .remember/logs/autonomous/save-200539.log
  - Sources/CheDuckDBMCP/Version.swift
  - .remember/logs/autonomous/save-194124.log
  - .remember/logs/autonomous/save-194241.log
  - .agents/skills/spectra-ask/SKILL.md
  - .remember/logs/autonomous/save-203229.log
  - .remember/logs/autonomous/save-200458.log
  - .remember/logs/autonomous/save-201518.log
  - .remember/logs/autonomous/save-201938.log
  - .remember/logs/autonomous/save-202553.log
  - .remember/logs/autonomous/save-200650.log
  - .remember/logs/autonomous/save-201529.log
  - .remember/logs/autonomous/save-195001.log
  - .remember/logs/autonomous/save-200410.log
  - .remember/logs/autonomous/save-201932.log
  - .remember/logs/autonomous/save-200115.log
  - .remember/logs/autonomous/save-202002.log
  - .remember/logs/autonomous/save-200349.log
  - .remember/logs/autonomous/save-200125.log
  - .remember/logs/autonomous/save-201925.log
  - .remember/logs/autonomous/save-202237.log
  - .remember/logs/autonomous/save-195000.log
  - .remember/logs/autonomous/save-200657.log
  - .remember/logs/autonomous/save-195026.log
  - .remember/logs/autonomous/save-200545.log
  - .remember/logs/autonomous/save-202907.log
  - .remember/logs/autonomous/save-200443.log
  - .remember/logs/autonomous/save-200614.log
  - .remember/logs/autonomous/save-200751.log
  - .remember/logs/autonomous/save-202921.log
  - .remember/logs/autonomous/save-200856.log
  - .remember/logs/autonomous/save-195015.log
  - .remember/logs/autonomous/save-200927.log
  - .remember/logs/autonomous/save-202109.log
  - .remember/logs/autonomous/save-200646.log
  - .remember/logs/autonomous/save-195009.log
  - .remember/logs/autonomous/save-195953.log
  - .remember/logs/autonomous/save-195014.log
  - .remember/logs/autonomous/save-202229.log
  - .remember/logs/autonomous/save-202305.log
  - .remember/logs/autonomous/save-200639.log
  - .remember/logs/autonomous/save-202620.log
  - .remember/logs/autonomous/save-200436.log
  - .remember/logs/autonomous/save-203207.log
  - .remember/logs/autonomous/save-201948.log
  - .remember/logs/autonomous/save-200218.log
  - .remember/logs/autonomous/save-200712.log
  - .remember/logs/autonomous/save-192918.log
  - .remember/logs/autonomous/save-192953.log
  - .remember/logs/autonomous/save-194125.log
  - .remember/logs/autonomous/save-202628.log
  - .spectra.yaml
  - Sources/CheDuckDBMCP/DocsManager/SearchEngine.swift
-->

---
### Requirement: Cache metadata persistence

The system SHALL persist cache metadata (ETag, Last-Modified, download timestamp) in a JSON file alongside each cached documentation file at `~/.cache/che-duckdb-mcp/cache-meta.json`.

#### Scenario: Cache metadata is saved after download

- **WHEN** a documentation file is downloaded successfully
- **THEN** the system SHALL write a `cache-meta.json` file containing `etag`, `lastModified`, and `downloadedAt` fields for each source

#### Scenario: Cache metadata is read on startup

- **WHEN** the MCP server starts and cached files exist
- **THEN** the system SHALL read `cache-meta.json` to determine whether conditional HTTP requests are needed
- **AND** when the file is there and cannot be opened or understood, the system SHALL log a warning and go on without it

---
### Requirement: Documentation source identification in results

The `get_doc_info` tool SHALL report information for each documentation source separately, including source URL, cache status, last update time, and section count.

#### Scenario: get_doc_info reports both sources

- **WHEN** user calls `get_doc_info` and both sources are loaded
- **THEN** the response SHALL include an array of source objects, each containing `source` (URL), `cachePath`, `lastUpdated`, `sectionCount`, and `contentSize`

<!-- @trace
source: v2-upgrade
updated: 2026-04-12
code:
  - .agents/skills/spectra-discuss/SKILL.md
  - .remember/logs/autonomous/save-202136.log
  - .remember/logs/autonomous/save-192925.log
  - .remember/logs/autonomous/save-202126.log
  - .remember/logs/autonomous/save-202251.log
  - .remember/logs/autonomous/save-192859.log
  - .remember/logs/autonomous/save-202543.log
  - .remember/logs/autonomous/save-192947.log
  - .remember/logs/autonomous/save-202257.log
  - .remember/logs/autonomous/save-202523.log
  - .remember/logs/autonomous/save-202642.log
  - .remember/logs/autonomous/save-202824.log
  - .remember/logs/autonomous/save-202513.log
  - .remember/logs/autonomous/save-202900.log
  - Sources/CheDuckDBMCP/DocsManager/DocsManager.swift
  - .remember/logs/autonomous/save-200916.log
  - .remember/logs/autonomous/save-202450.log
  - .remember/logs/autonomous/save-200228.log
  - .remember/logs/autonomous/save-202638.log
  - .remember/logs/autonomous/save-201116.log
  - .remember/logs/autonomous/save-193024.log
  - .remember/logs/autonomous/save-201953.log
  - .remember/logs/autonomous/save-200356.log
  - .remember/logs/autonomous/save-200607.log
  - .remember/logs/autonomous/save-200743.log
  - .remember/logs/autonomous/save-202659.log
  - .agents/skills/spectra-archive/SKILL.md
  - .remember/logs/autonomous/save-201907.log
  - .remember/logs/autonomous/save-193027.log
  - .remember/logs/autonomous/save-200518.log
  - .remember/logs/autonomous/save-202654.log
  - .remember/logs/autonomous/save-202816.log
  - .remember/logs/autonomous/save-194035.log
  - .remember/logs/autonomous/save-200903.log
  - .remember/logs/autonomous/save-200511.log
  - .remember/logs/autonomous/save-201147.log
  - .remember/logs/autonomous/save-203224.log
  - .remember/logs/autonomous/save-202116.log
  - .remember/logs/autonomous/save-200105.log
  - .remember/logs/autonomous/save-200448.log
  - .remember/logs/autonomous/save-200549.log
  - .remember/logs/autonomous/save-201504.log
  - .remember/logs/autonomous/save-195915.log
  - .remember/logs/autonomous/save-192943.log
  - .remember/logs/autonomous/save-200203.log
  - .remember/logs/autonomous/save-192908.log
  - .remember/logs/autonomous/save-200553.log
  - .remember/logs/autonomous/save-203202.log
  - .remember/logs/autonomous/save-203234.log
  - .remember/logs/autonomous/save-203351.log
  - CHANGELOG.md
  - .remember/logs/autonomous/save-194101.log
  - .remember/logs/autonomous/save-195006.log
  - Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift
  - Sources/CheDuckDBMCP/Server.swift
  - .remember/logs/autonomous/save-195031.log
  - .remember/logs/autonomous/save-202634.log
  - .remember/logs/autonomous/save-194112.log
  - .remember/logs/autonomous/save-202904.log
  - .remember/logs/autonomous/save-203217.log
  - .remember/logs/autonomous/save-200620.log
  - .remember/logs/autonomous/save-195906.log
  - .remember/logs/autonomous/save-195911.log
  - .remember/logs/autonomous/save-202207.log
  - .remember/logs/autonomous/save-194051.log
  - .remember/logs/autonomous/save-194118.log
  - .remember/logs/autonomous/save-200403.log
  - .remember/logs/autonomous/save-202837.log
  - Package.swift
  - .remember/logs/autonomous/save-201103.log
  - .agents/skills/spectra-propose/SKILL.md
  - .remember/logs/autonomous/save-195957.log
  - .remember/logs/autonomous/save-192946.log
  - .remember/logs/autonomous/save-200414.log
  - .remember/logs/autonomous/save-192927.log
  - .remember/logs/autonomous/save-194059.log
  - .remember/logs/autonomous/save-194041.log
  - .remember/tmp/save-session.pid
  - .remember/logs/autonomous/save-202334.log
  - AGENTS.md
  - .remember/logs/autonomous/save-200502.log
  - .remember/logs/autonomous/save-200658.log
  - .remember/logs/autonomous/save-192950.log
  - .remember/logs/autonomous/save-192920.log
  - .remember/logs/autonomous/save-192919.log
  - .agents/skills/spectra-ingest/SKILL.md
  - .remember/logs/autonomous/save-194110.log
  - .remember/logs/autonomous/save-195035.log
  - .remember/logs/autonomous/save-195905.log
  - .remember/logs/autonomous/save-200232.log
  - .remember/logs/autonomous/save-200506.log
  - .remember/logs/autonomous/save-202318.log
  - .agents/skills/spectra-audit/SKILL.md
  - .remember/logs/autonomous/save-200005.log
  - .remember/logs/autonomous/save-200908.log
  - .remember/logs/autonomous/save-203213.log
  - .remember/logs/autonomous/save-200321.log
  - .remember/logs/autonomous/save-200541.log
  - .remember/logs/autonomous/save-202444.log
  - .remember/logs/autonomous/save-202646.log
  - .remember/logs/autonomous/save-200325.log
  - .remember/logs/autonomous/save-202245.log
  - .remember/logs/autonomous/save-200633.log
  - .remember/logs/autonomous/save-201943.log
  - .remember/logs/autonomous/save-193002.log
  - .remember/logs/autonomous/save-200427.log
  - .remember/logs/autonomous/save-202531.log
  - CLAUDE.md
  - .remember/logs/autonomous/save-202159.log
  - .remember/logs/autonomous/save-195851.log
  - .agents/skills/spectra-apply/SKILL.md
  - .remember/logs/autonomous/save-202822.log
  - .remember/logs/autonomous/save-200342.log
  - .remember/logs/autonomous/save-201123.log
  - .remember/logs/autonomous/save-201859.log
  - .remember/logs/autonomous/save-201111.log
  - .remember/logs/autonomous/save-202842.log
  - .remember/logs/autonomous/save-203346.log
  - .remember/logs/autonomous/save-203352.log
  - .remember/logs/autonomous/save-200223.log
  - .remember/logs/autonomous/save-202926.log
  - .remember/logs/autonomous/save-193021.log
  - .remember/logs/autonomous/save-200146.log
  - .agents/skills/spectra-debug/SKILL.md
  - .remember/logs/autonomous/save-200630.log
  - .remember/logs/autonomous/save-194957.log
  - .remember/logs/autonomous/save-200539.log
  - Sources/CheDuckDBMCP/Version.swift
  - .remember/logs/autonomous/save-194124.log
  - .remember/logs/autonomous/save-194241.log
  - .agents/skills/spectra-ask/SKILL.md
  - .remember/logs/autonomous/save-203229.log
  - .remember/logs/autonomous/save-200458.log
  - .remember/logs/autonomous/save-201518.log
  - .remember/logs/autonomous/save-201938.log
  - .remember/logs/autonomous/save-202553.log
  - .remember/logs/autonomous/save-200650.log
  - .remember/logs/autonomous/save-201529.log
  - .remember/logs/autonomous/save-195001.log
  - .remember/logs/autonomous/save-200410.log
  - .remember/logs/autonomous/save-201932.log
  - .remember/logs/autonomous/save-200115.log
  - .remember/logs/autonomous/save-202002.log
  - .remember/logs/autonomous/save-200349.log
  - .remember/logs/autonomous/save-200125.log
  - .remember/logs/autonomous/save-201925.log
  - .remember/logs/autonomous/save-202237.log
  - .remember/logs/autonomous/save-195000.log
  - .remember/logs/autonomous/save-200657.log
  - .remember/logs/autonomous/save-195026.log
  - .remember/logs/autonomous/save-200545.log
  - .remember/logs/autonomous/save-202907.log
  - .remember/logs/autonomous/save-200443.log
  - .remember/logs/autonomous/save-200614.log
  - .remember/logs/autonomous/save-200751.log
  - .remember/logs/autonomous/save-202921.log
  - .remember/logs/autonomous/save-200856.log
  - .remember/logs/autonomous/save-195015.log
  - .remember/logs/autonomous/save-200927.log
  - .remember/logs/autonomous/save-202109.log
  - .remember/logs/autonomous/save-200646.log
  - .remember/logs/autonomous/save-195009.log
  - .remember/logs/autonomous/save-195953.log
  - .remember/logs/autonomous/save-195014.log
  - .remember/logs/autonomous/save-202229.log
  - .remember/logs/autonomous/save-202305.log
  - .remember/logs/autonomous/save-200639.log
  - .remember/logs/autonomous/save-202620.log
  - .remember/logs/autonomous/save-200436.log
  - .remember/logs/autonomous/save-203207.log
  - .remember/logs/autonomous/save-201948.log
  - .remember/logs/autonomous/save-200218.log
  - .remember/logs/autonomous/save-200712.log
  - .remember/logs/autonomous/save-192918.log
  - .remember/logs/autonomous/save-192953.log
  - .remember/logs/autonomous/save-194125.log
  - .remember/logs/autonomous/save-202628.log
  - .spectra.yaml
  - Sources/CheDuckDBMCP/DocsManager/SearchEngine.swift
-->
