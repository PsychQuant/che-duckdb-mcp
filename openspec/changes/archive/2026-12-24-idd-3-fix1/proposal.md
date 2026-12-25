## Problem

The check of `db_query` and `db_describe` could be passed by a query that does something else when it runs. `SELECT * FROM query(CASE WHEN random() < 0.5 THEN 'SELECT 1' ELSE 'SELECT * FROM enable_logging()' END)` switched logging on in about one of four calls. A text with an apostrophe next to a combining character reached DuckDB outside the quotes the check had put around it.

## Root Cause

- The check looked at DuckDB's plan of the statement, and the statement was planned again to run. The two plans can differ: by chance, because a function sees the text it runs in (`current_query()`), or because the optimizer drops a branch.
- The text was put into the statement that asks the parser by doubling its apostrophes. Swift compares characters, not code points, and does not see an apostrophe that has a combining character next to it.

## Proposed Solution

- Look at the names in the parsed query instead of the plan. A query is refused when it names a function with side effects, or a view or macro whose definition leads to one. `query()` is on the list, because it puts a statement together while it runs.
- Bind the text as a parameter. The same for the schema filter of `db_list_tables`.
- Refuse `nextval` by name. A database with sequences can then be read while the user has a transaction open.

## Non-Goals

- Nothing changes for `db_execute`.
- Functions of extensions the user loads are still not known to the check.

## Success Criteria

- The queries above are refused every time, and settings and files stay unchanged.
- Views without side effects can be read in a database that also has a view with side effects.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md
  - New: Tests/CheDuckDBMCPTests/reviewed-functions.txt
  - Removed: Tests/CheDuckDBMCPTests/reviewed-table-functions.txt
