## Problem

The fourth review found three points in the last fix. When the first loading gets only an `llms.txt` without a heading, the server counts as loaded with nothing to search, and does not try again by itself; the version before this work did. Two tests do not see a defect in what they are named after.

## Root Cause

The changed condition was meant for `refresh_docs`, and it also applied to the first loading.

## Proposed Solution

- The condition applies only when something is loaded already. The first loading fails again when it has no section.
- The test of an unchanged document compares the metadata before and after.
- The test of a refresh that gets only `llms.txt` looks at the new text in `get_doc_info`.

## Non-Goals

- Telling a page of the network from the documentation.

## Success Criteria

- `DocsLoadingTests` pass, and fail when the metadata is cleared after HTTP 304, when a new `llms.txt` without a heading is not used, and when the first loading ends with nothing to search.

## Impact

- Affected specs: docs-source-management (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DocsManager/DocsManager.swift, Tests/CheDuckDBMCPTests/DocsLoadingTests.swift
  - New: none
  - Removed: none
