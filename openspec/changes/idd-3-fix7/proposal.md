## Problem

The fourth review of the read-only queries found no way to change anything through `db_query` or `db_describe`, but it found harmless reads that were refused, and wrong answers:

- In a transaction of the user, a view that uses `store_rejects` made other tables with its name be refused, and `query_table()` and `PRAGMA table_info` for every table.
- `db_describe` with the name of a refused view could return the columns of another table with that name.
- When a definition named a function with side effects with its schema, a database file, a view or a table with the name of a DuckDB function, such as `log.duckdb`, made every statement be refused.
- A temporary macro of the user with the name of such a function was used through a view but refused in the query.
- Errors of a `PRAGMA` or an `EXPLAIN` showed the statement that the tool put together; `PRAGMA "version"` and `PRAGMA table_info='t'` were refused; a default text with the words of a generated column made its table be refused.
- An example in the spec used `USE` statements that DuckDB does not accept, and its test did not notice.

## Root Cause

Two places still worked out in Swift what DuckDB does: the check of the parameters for rejected lines, and the search path in `db_describe`. Names of functions were compared with names of tables, which DuckDB looks up apart.

## Proposed Solution

- The parameters for rejected lines are no longer looked for. After a query in a transaction of the user, new temporary tables, rows and types are taken out again.
- `db_describe` no longer follows the search path. When the name of something refused fits more than one table or view, it asks for `database.schema.name`.
- Macros are compared with functions, and tables and views with tables and views. The name of a database is compared only with names in `FROM`.
- A call without a schema is left to the temporary macros. Only calls with a schema are looked for in the parsed query.
- The other forms of a `PRAGMA` are read, and errors of statements the tool put together show no line.

## Non-Goals

- A table with the name of the database that has such a view stays refused: DuckDB does not say whether a database has a default table.

## Success Criteria

- `NameLookupTests` and `ReadStatementTests` cover each of these, and all other tests pass.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/QueryParser.swift, Sources/CheDuckDBMCP/DatabaseManager/StatementText.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md
  - New: none
  - Removed: none
