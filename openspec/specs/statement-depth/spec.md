# statement-depth Specification

## Purpose

How deep a statement can be, and what happens when it is deeper.

## Requirements

### Requirement: Deep statements do not end the server

The depth of a query or statement SHALL NOT end the server, as long as DuckDB's own limit for it, `max_expression_depth`, has its default of 1000. `db_query`, `db_describe` and `db_execute` SHALL run a statement within the limit, as DuckDB counts the levels. `db_query` puts the query into another one, which counts as one level. For a deeper one they SHALL return DuckDB's error, and the server SHALL go on. `db_connect` SHALL open and close a file whose definitions are that deep.

This requirement does not cover the threads that DuckDB starts itself, which have a stack of 512 KB. They work with the expressions in the definition of a table: they bind generated columns when rows are inserted, and turn every definition into text when tables are listed and when `db_query` or `db_describe` look for side effects. In a release build a generated column with 600 levels ended the server at an insert, and a `CHECK`, a `DEFAULT` or a generated column with 950 levels at a query or a list. With 400 levels nothing did.

When the system has no thread left, the tools SHALL do the work on the thread at hand, where the depth is not covered either.

This requirement does not limit the memory and the time that a statement takes. Some deep statements, such as a list nested hundreds of levels deep, need gigabytes.

#### Scenario: A deep statement

- **WHEN** a tool gets a statement with a deep expression or a long chain of common table expressions
- **THEN** the statement runs or the call fails with DuckDB's error, and the next call works

##### Example: within the limit

- **GIVEN** a table with 200000 rows
- **WHEN** `db_query`, `db_describe` and `db_execute` get a sum of 250 terms, a chain of 100 common table expressions, or 250 nested calls of `abs()` on a column of the table
- **THEN** each of them runs

##### Example: over the limit

- **GIVEN** the same table
- **WHEN** the tools get the same three with 1100 levels
- **THEN** each call fails with `Max expression depth limit of 1000 exceeded`, and `SELECT 42` runs after it

##### Example: with a definition that cannot be checked

- **GIVEN** a database with a view on `system.main.nextval('s')`
- **WHEN** `db_query` gets a chain of 100 common table expressions
- **THEN** it returns 1 row

##### Example: in a view

- **GIVEN** a view on a sum of 250 terms
- **WHEN** `db_list_tables`, `db_info`, `db_describe` with its name, and `db_query` with `FROM deep` are called
- **THEN** each of them works, and the last one returns 250

##### Example: in a file that was not closed

- **GIVEN** a file with a table whose `CHECK` has 900 nested calls, left behind by a server that was ended
- **WHEN** `db_connect` opens it, and the file is closed
- **THEN** each of them works
