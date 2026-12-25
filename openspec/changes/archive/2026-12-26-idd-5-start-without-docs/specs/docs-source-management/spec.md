## MODIFIED Requirements

### Requirement: Dual documentation source loading

The system SHALL download and parse two documentation sources when it starts:
1. `https://duckdb.org/llms.txt` (lightweight LLM reference, ~3KB)
2. `https://blobs.duckdb.org/docs/duckdb-docs.md` (full documentation, ~5MB)

Each source SHALL be stored in a separate cache file and parsed independently.

The server SHALL answer requests while this runs, and also when it fails: the database tools do not need the documentation. A documentation tool SHALL wait for it. When neither source could be had, the next call of a documentation tool, including `refresh_docs`, SHALL try again, and when that fails too the tool SHALL return an error that says that the documentation has not been downloaded. `get_doc_info` SHALL then return `isLoaded` as false instead of an error.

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

### Requirement: Cache metadata persistence

The system SHALL persist cache metadata (ETag, Last-Modified, download timestamp) in a JSON file alongside each cached documentation file at `~/.cache/che-duckdb-mcp/cache-meta.json`.

#### Scenario: Cache metadata is saved after download

- **WHEN** a documentation file is downloaded successfully
- **THEN** the system SHALL write a `cache-meta.json` file containing `etag`, `lastModified`, and `downloadedAt` fields for each source

#### Scenario: Cache metadata is read on startup

- **WHEN** the MCP server starts and cached files exist
- **THEN** the system SHALL read `cache-meta.json` to determine whether conditional HTTP requests are needed
- **AND** when the file cannot be read, the system SHALL log a warning and go on without it
