## MODIFIED Requirements

### Requirement: Dual documentation source loading

The system SHALL download and parse two documentation sources when it starts:
1. `https://duckdb.org/llms.txt` (lightweight LLM reference, ~3KB)
2. `https://blobs.duckdb.org/docs/duckdb-docs.md` (full documentation, ~5MB)

Each source SHALL be stored in a separate cache file and parsed independently. A text without a heading is not the documentation: the download has failed then, and the text SHALL NOT be cached.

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

#### Scenario: An answer that is not the documentation

- **WHEN** the network answers a download with a text that has no heading, such as a login page
- **THEN** the download SHALL count as failed, and the text SHALL NOT be cached

### Requirement: Conditional HTTP caching with ETag and Last-Modified

The system SHALL store the `ETag` and `Last-Modified` response headers from each documentation download. On subsequent cache checks, the system SHALL send conditional HTTP requests using `If-None-Match` (for ETag) and `If-Modified-Since` (for Last-Modified).

#### Scenario: Cache is still valid (304 Not Modified)

- **WHEN** cache validation is triggered and the server responds with HTTP 304
- **THEN** the system SHALL use the existing cached file without re-downloading
- **AND** the cache metadata (ETag, Last-Modified) SHALL remain unchanged
- **AND** when the cached file cannot be read or has no heading, the system SHALL download it again

#### Scenario: Cache is stale (200 OK with new content)

- **WHEN** cache validation is triggered and the server responds with HTTP 200
- **THEN** the system SHALL replace the cached file with the new content
- **AND** the cache metadata SHALL be updated with the new ETag and Last-Modified values
- **AND** the search index SHALL be rebuilt from the new content

#### Scenario: Cache validation fails (network error)

- **WHEN** cache validation is triggered but the HTTP request fails
- **THEN** the system SHALL use the existing cached file if it exists
- **AND** the system SHALL log a warning about the failed validation
