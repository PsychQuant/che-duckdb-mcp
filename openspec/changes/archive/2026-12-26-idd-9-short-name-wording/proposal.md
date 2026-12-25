## Problem

When `db_describe` refuses a short name, its message has advice that is for queries: to give a common table expression another name, and to use `db_execute`. A name is not a query, and `db_execute` does not show columns. The message also says "If this is the name of a table or view" without saying which name.

## Root Cause

The error of a refusal had one text, in which the reason and the advice for queries were already put together.

## Proposed Solution

- The error keeps the reason and the advice apart. `db_query` shows both as before.
- For a short name `db_describe` shows the reason, and says with the name that was given that a table or view is described by its whole name.
- For a whole name that does not exist, when every statement is refused, it shows the reason and says that there is no such table or view.

## Non-Goals

- What is refused and what is described does not change, only the message.

## Success Criteria

- The tests in `ReadStatementTests` fail with the old message and pass after the change. All other tests pass.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Tests/CheDuckDBMCPTests/ReadStatementTests.swift, Tests/CheDuckDBMCPTests/RefusedStatementTests.swift
  - New: none
  - Removed: none
