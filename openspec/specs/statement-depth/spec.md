# statement-depth Specification

## Purpose

TBD - created by archiving change 'idd-8-deep-statements'. Update Purpose after archive.

## Requirements

### Requirement: Deep statements do not end the server

The depth of a statement SHALL NOT end the server, as long as DuckDB's own limit for it, `max_expression_depth`, has its default of 1000. `db_query`, `db_describe` and `db_execute` SHALL run a statement within the limit, as DuckDB counts the levels. For a deeper one they SHALL return DuckDB's error, and the server SHALL go on.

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
