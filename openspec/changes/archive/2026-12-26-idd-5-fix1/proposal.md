## Problem

The review of the loading in the background found cases in which the documentation tools answer wrongly:

- A `refresh_docs` that comes while the documentation is still loading runs at the same time. The older one can end last and take away half of what the refresh got.
- When a `refresh_docs` fails although the documentation is loaded, the message says that it was never downloaded, and one document disappears from `get_doc_info`. When the cache is there, it reports success instead.
- A `cache-meta.json` that is there but cannot be opened is ignored without a warning.
- When the cache cannot be written, a document that was downloaded is thrown away.

## Root Cause

A loading changed what is loaded step by step while it waited for the network, and `refresh_docs` started a second one next to it. A refresh first forgot what was known about the cache, so a failure could not be undone.

## Proposed Solution

- There is one loading at a time. A refresh waits for the one that runs and then downloads again. A loading changes what is loaded in one step at its end, and not when it fails.
- A refresh asks without conditional headers and never uses the cache. When neither document could be had, it says so, and that what was loaded is still used.
- A document that cannot be cached is used, with a warning. The metadata names only what was written.
- Metadata that is there and cannot be read gets a warning, whatever the reason.

## Non-Goals

- When only one of the two documents can be had, `refresh_docs` still reports success.
- How long a download can take does not change.

## Success Criteria

- `DocsLoadingTests` have each case, and fail without the change that belongs to it.

## Impact

- Affected specs: docs-source-management (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DocsManager/DocsManager.swift, Sources/CheDuckDBMCP/Version.swift, Tests/CheDuckDBMCPTests/DocsLoadingTests.swift, CHANGELOG.md
  - New: none
  - Removed: none
