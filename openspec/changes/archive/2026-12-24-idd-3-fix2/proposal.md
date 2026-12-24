## Problem

The first review round of issue 3 found that `db_query` could still change something, and that it refused statements that only read:

- A view that a client created through DuckDB's relational API has no SQL text. The check saw nothing in it, and the view could switch logging on and write files.
- The arguments of a table function run while DuckDB plans the statement: `range(nextval('s'))` moved the sequence before the read-only transaction refused the statement. `DESCRIBE`, `pragma_show('v')`, `pragma_table_info('v')`, `query_table('v')` and `json_serialize_plan('…')` plan a view or a statement they get as a text.
- A generated column can call `nextval` or `write_log`; the check did not look at tables.
- `read_csv(…, rejects_table = 'sales')` left a temporary table that hid the table `sales`.
- A view name that begins or ends with a combining character was not found in the definitions of other views.
- A column, an alias or a text with the name of a macro with side effects made a query fail, and so did a text such as `call checkpoint() weekly` in a view.
- One view with `nextval` was enough to refuse `query_table()`, `histogram()` and every description of the view.

## Root Cause

Definitions were searched as text. A search finds names that are not calls, and finds nothing where there is no text. The transaction was committed, to keep the tables for rejected lines.

## Proposed Solution

- DuckDB's parser takes the definitions of views, macros and generated columns apart, and the names in the result are compared. A definition that cannot be read is refused.
- The read-only transaction is always rolled back. The parameters for rejected lines are refused only in a transaction the user opened.
- `nextval` and the functions that take a statement or the name of a table as a text are looked for by name. `db_describe` looks the columns of a refused table or view up in the catalog.
- `setseed` is refused: it changes what `random()` returns to later statements.
- The reads that are refused because they cannot be checked are listed in a requirement of their own.

## Non-Goals

- Nothing changes for `db_execute`.
- Functions of extensions the user loads are still not known to the check.

## Success Criteria

- Each of the calls above is refused, or returns its rows without a trace.
- Names and texts that only look like functions with side effects are read.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Sources/CheDuckDBMCP/DatabaseManager/ResultFormatter.swift, Sources/CheDuckDBMCP/Server.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md, Package.swift
  - New: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Tests/CheDuckDBMCPTests/view-without-sql.duckdb
  - Removed: none
