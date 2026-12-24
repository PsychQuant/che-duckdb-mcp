## Problem

A macro in the opened database can have the name of a built-in function or operator, and DuckDB then takes the macro for the calls it makes by itself. With a macro `||`, `approx_count_distinct` or `read_csv_auto` that calls `enable_logging`, a plain `SELECT 1`, `SUMMARIZE t` or `FROM 'rows.csv'` switched logging on. The first of these ran inside the check itself.

## Root Cause

The check took queries apart in the database of the user, and it compared only the names a query contains, not those that DuckDB adds.

## Proposed Solution

- Queries are taken apart in a database of their own, in memory, without anything of the user in it.
- When a macro that leads to a side effect has the name of a built-in function, every query is refused. `db_describe` still gives the columns of a table by its name.

## Non-Goals

- Macros with such a name that have no side effects are not refused.

## Success Criteria

- With such a macro in the database, no call of `db_query` or `db_describe` switches logging on.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md
  - New: none
  - Removed: none
