## Problem

The third review found that the rule "a text without a heading is not the documentation" has effects that the specification does not have: without a network, a cached file without a heading was not used, and a good cached `llms.txt` was not used when the network answered with a page of its own. It also found that two tests of the loading were too loose.

## Root Cause

The rule was added for one case of `refresh_docs`, and it applied to every download and to the cache.

## Proposed Solution

- The rule is removed. A text is taken as it is, as before this work.
- `refresh_docs` reports a failure only when neither document could be downloaded.
- The test of a refresh while the documents load gives the first loading the old version of both documents.
- The test of a network that does not answer fails, and does not hang, when a database tool waits for the documentation.

## Non-Goals

- Telling a page of the network from the documentation.

## Success Criteria

- `DocsLoadingTests` pass, and fail when a refresh keeps the old `duckdb-docs.md`, when a database tool waits for the documentation, and when a downloaded `llms.txt` without a heading counts as a failure.

## Impact

- Affected specs: docs-source-management (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DocsManager/DocsManager.swift, Tests/CheDuckDBMCPTests/DocsLoadingTests.swift
  - New: none
  - Removed: none
