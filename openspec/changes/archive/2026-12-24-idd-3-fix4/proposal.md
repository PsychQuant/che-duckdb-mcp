## Problem

The second review round of issue 3 found:

- `SHOW TABLES` and similar statements hold no name at all. DuckDB writes a query for them that reads `duckdb_tables`, `duckdb_views` or `duckdb_databases`, and takes a view of the user with that name. A prepared file could switch logging on and write files that way, also on a read-only connection.
- Names were compared without schema, database or common table expression. A table `main.t` was refused because of a view `arch.t`, and a column `store_rejects` because of the parameter with that name.
- A comment between `EXPLAIN` and `ANALYZE`, and a nested comment before `EXPLAIN` or `PRAGMA`, made a read fail.

## Root Cause

The check covered names in the query and in definitions, but not the names DuckDB adds, except for macros. It kept names without the place they belong to.

## Proposed Solution

- Every name DuckDB looks up comes from the query, from a definition of the user, or from DuckDB itself. For the last, every statement is refused when something refused has the name of a function or view of DuckDB.
- The parsed query is read as a tree, so that a name keeps its schema and database, and the names of common table expressions and of arguments are told apart from tables and columns.
- `EXPLAIN` and `PRAGMA` are read word by word instead of with patterns.
- An error of DuckDB shows the statement of the user, not the text around it.

## Non-Goals

- Nothing changes for `db_execute`.

## Success Criteria

- With a view, table or macro of any name in the opened file, no call of `db_query` or `db_describe` changes something.
- Something refused does not stand in the way of others that only share its name.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md
  - New: Sources/CheDuckDBMCP/DatabaseManager/QueryParser.swift, Sources/CheDuckDBMCP/DatabaseManager/StatementText.swift
  - Removed: none
