## Problem

The second review found that `refresh_docs` can report a failed download although `llms.txt` was downloaded, when that text has no heading. The text was written to the cache all the same. A network that answers every address with a page of its own, such as a login page, has the same effect at the start. It also found that two tests did not look at the second document.

## Root Cause

A text without a heading counted as a document in one place and not in another.

## Proposed Solution

- A text without a heading is not the documentation: it is a failed download, and it is not cached.
- A cached file that has no heading or cannot be read is downloaded again also when the server answers that it did not change.
- The tests look at the version of both documents.

## Non-Goals

- A page that has a line with `#` at its start is still taken for a document.

## Success Criteria

- `DocsLoadingTests` have both cases, and fail without the change that belongs to it.

## Impact

- Affected specs: docs-source-management (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DocsManager/DocsManager.swift, Tests/CheDuckDBMCPTests/DocsLoadingTests.swift
  - New: none
  - Removed: none
