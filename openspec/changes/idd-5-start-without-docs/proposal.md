## Problem

Without a network and without a cache of the documentation the server ends at the start. The database tools do not need the documentation, and cannot be used either.

## Root Cause

The server downloads the documentation before it answers anything. When both documents cannot be had, the error leaves the initializer, and nothing catches it. A network that does not answer has the same effect in another way: the server says nothing until the requests time out.

## Proposed Solution

- The server starts at once and loads the documentation in the background.
- A documentation tool waits for the loading. When it failed, the tool tries again; when it fails again, the answer is an error that says so.
- The search index is made where the documentation is loaded, so that a documentation tool never sees one without the other.
- Metadata of the cache that cannot be read is ignored, and does not keep the documentation from loading.

## Non-Goals

- What is downloaded, from where, and when the cache is used does not change.
- `refresh_docs` still reports success when the network is down and the cache was used.

## Success Criteria

- With no network and an empty cache the database tools work and each documentation tool says that the documentation has not been downloaded. When the network is back, the next call of any of them works. The tests use no network.

## Impact

- Affected specs: docs-source-management (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DocsManager/DocsManager.swift, Sources/CheDuckDBMCP/DocsManager/SearchEngine.swift, Sources/CheDuckDBMCP/Server.swift, Sources/CheDuckDBMCP/main.swift, Sources/CheDuckDBMCP/Version.swift, README.md, README_zh-TW.md, CHANGELOG.md
  - New: Tests/CheDuckDBMCPTests/DocsLoadingTests.swift
  - Removed: none
