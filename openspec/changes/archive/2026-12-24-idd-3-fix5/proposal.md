## Problem

The third review round of issue 3 found names that DuckDB and the check read differently:

- `query_table('v.')`, `query_table('main.v')` after `USE p`, and the name of a database with a default table led to a view that the check did not look at, so that a query could change a setting or move a sequence.
- `histogram('t', a)`, `query_table('資料')` and `test.t` were refused because of something else with side effects in the same database.
- An error while a query ran became "transaction is aborted", or named the text around the query. `PRAGMA version('x')` ignored its argument. A `VALUES` list of 10000 rows took 17 seconds.

## Root Cause

The check repeated DuckDB's name lookup in Swift. Every difference between the two is either a way past the check or a read that is refused for no reason, and each fix added code that could differ again.

## Proposed Solution

- DuckDB looks the names up. While a query runs, a temporary macro stands in for each function with side effects. DuckDB looks into the temporary schema first, and refuses the call while it plans, before an argument runs. The macros go away with the read-only transaction, or are dropped in a transaction of the user.
- Two things pass by the macros: a function named with its schema in a definition, and a view whose definition DuckDB does not give. Only for these, names are still compared, without their schema, so that the comparison can only refuse too much.
- The code that compared names with their schemas, databases and common table expressions is removed.
- A query that fails while it runs is not prepared again, and the line number in the error is the one in the text of the user.

## Non-Goals

- Nothing changes for `db_execute`.

## Success Criteria

- The 16 rows of the third report behave as the spec says, each with a test.
- Without a definition that names such a function with its schema, no read is refused because of something else in the database.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/QueryParser.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/StatementText.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md
  - New: Tests/CheDuckDBMCPTests/NameLookupTests.swift
  - Removed: none
