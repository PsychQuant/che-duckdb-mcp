## Problem

The sixth review of the read-only queries found that `db_describe` can still return the columns of another view when it gets a short name of something that a query refuses:

- A view `p.x` is refused, and an attached database `x` has a default table. DuckDB takes `x` for that table, and `db_describe` gave the columns of `p.x`.
- A name with a double quote was not looked up by DuckDB at all.

A test for queries that fail did not reach the code it was written for.

## Root Cause

`db_describe` worked out which table or view a short name means. DuckDB decides that from the search path, the attached databases and its own views, and each correction covered only a part of it.

## Proposed Solution

- For something that a query refuses, `db_describe` takes only the whole name `database.schema.name`, which fits one table or view. For a shorter name it asks for the whole one and shows no columns. The code that worked out short names is removed.
- The test uses a query that fails after DuckDB has made the tables for rejected lines and that leaves the transaction open.

## Non-Goals

- Tables and views that a query can read: their short names work as before.

## Success Criteria

- `ReadStatementTests` cover each of these, and all other tests pass. The test for failing queries fails when the clean-up is taken out.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Sources/CheDuckDBMCP/Server.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md
  - New: none
  - Removed: none
