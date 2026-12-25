## Problem

The seventh review of the read-only queries found two defects in the last correction:

- When a definition in the database makes every statement be refused, `db_describe` of a file or of a name that does not exist answers only that the whole name `database.schema.name` is needed. A file has no such name, and the message does not say why the call was refused.
- The test for short names of refused views accepts either of two errors for every name, so it would not notice when a name gets the wrong one.

## Root Cause

The message for a short name replaced the message of the refusal instead of adding to it.

## Proposed Solution

- The message for a short name starts with the reason of the refusal and then says that a table or view is described by its whole name.
- The tests state for each name which of the two errors it gets, and describe a file and a name that does not exist.

## Non-Goals

- What is refused and what is described does not change, only the message.

## Success Criteria

- The tests in `ReadStatementTests` fail with the old message, and when a short name gets the other error, and they pass after the change. All other tests pass.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests/ReadStatementTests.swift, CHANGELOG.md
  - New: none
  - Removed: none
