## Problem

The fifth review of the read-only queries found no way to change anything through `db_query` or `db_describe`. It found:

- When a definition names a function with side effects with its schema, a common table expression with the name of that view is refused, and neither the spec nor the README said so.
- `db_describe` with the name of a refused view could return the columns of a view in another schema, for a name that DuckDB does not find.
- The changelog did not say when `db_describe` asks for `database.schema.name`.
- A test about rejected CSV lines passed without the code it was written for.

## Root Cause

The server compares names there and does not work out which of two things a name means. An attempt to do so, in the second correction, led to a way past the check and was taken out. `db_describe` looked in the catalog for every table and view with the name, without asking DuckDB whether it finds one of them by it.

## Proposed Solution

- What is refused stays the same. The spec and the README say that a common table expression with such a name is refused, and that another name solves it. The message says so too.
- Before `db_describe` takes the columns from the catalog, DuckDB looks the name up: `pragma_show` is prepared and not run, so that a view is not planned. When DuckDB does not find the name, its error is the answer.
- The views of DuckDB count too when a name fits more than one.
- The test says what DuckDB does after such an error, and checks a query that fails without ending the transaction.

## Non-Goals

- Telling common table expressions apart from views.

## Success Criteria

- `NameLookupTests` and `ReadStatementTests` cover each of these, and all other tests pass.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md, CHANGELOG.md
  - New: none
  - Removed: none
