## Problem

The review found that the spec promises too much. It named one case in which a deep definition still ends the server; there are more of the same kind. It also found that a call waits for ever when the system has no thread left.

## Root Cause

DuckDB runs parts of a statement on threads that it starts itself, with a stack of 512 KB. They bind the generated columns of a table when rows are inserted, and turn the definitions of all tables into text when tables are listed and when a query is checked for side effects.

`Thread.start()` does not say that it failed, so the caller waited for work that never began.

## Proposed Solution

- The spec says what it covers: the statement itself, and not the threads of DuckDB. It names what was measured there.
- The thread is made with `pthread_create`. When that fails, the work is done on the thread at hand, as before the change.

## Non-Goals

- The stack of the threads of DuckDB. That is issue 16.

## Success Criteria

- `DeepStatementTests` pass each time in 20 runs, and have the case without a new thread.

## Impact

- Affected specs: statement-depth (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/LargeStack.swift, Tests/CheDuckDBMCPTests/DeepStatementTests.swift, CHANGELOG.md
  - New: none
  - Removed: none
