# read-only-queries Specification

## Purpose

What `db_query` and `db_describe` accept, so that neither changes data nor writes files, and what `read_only: true` on `db_connect` means.

### The database of the examples

A DuckDB file in a temporary folder. Its table `t` has the columns `a INTEGER` and `b VARCHAR` and the rows (1, 'x'), (2, 'y'), (3, 'z'). The folder also has `rows.csv` with the same rows.

## Requirements

### Requirement: Query tools run one statement that only reads

`db_query` and `db_describe` SHALL run exactly one statement, and only when it reads. The decision SHALL come from what DuckDB's parser finds: the number and type of the statements, and the functions, views and macros they name. The statement SHALL run in DuckDB's read-only transaction, unless the user has a transaction open. A text SHALL NOT be prepared before the parser has found that it is one query. The decision SHALL be the same each time the same text is sent to the same database. It SHALL NOT come from a search in the text of the statement, and it SHALL be the same whether or not the connection was opened with `read_only: true`. A refused call SHALL leave the database, the settings of the engine and the file system unchanged.

#### Scenario: More than one statement

- **WHEN** the text holds a second statement, also behind a parenthesis that closes text added by the tool
- **THEN** the call fails and none of the statements takes effect

##### Example: a second statement after the word limit

- **GIVEN** the database of the examples, connected with and without `read_only: true`
- **WHEN** `db_query` gets `SELECT 1 LIMIT 1; DROP TABLE t` or `SELECT 1 LIMIT 1; COPY t TO 'leak.csv'`
- **THEN** the call fails, `t` still has 3 rows and `leak.csv` does not exist

##### Example: a second statement in the arguments of db_describe

- **GIVEN** the database of the examples, connected with and without `read_only: true`
- **WHEN** `db_describe` gets the table `t; DROP TABLE t` or the query `SELECT 1 AS a); DROP TABLE t; --`
- **THEN** the call fails and `t` still has 3 rows

#### Scenario: One statement that changes something

- **WHEN** the text is one statement that changes data, settings, attached databases, extensions or files
- **THEN** the call fails and nothing changed

##### Example: statement types that are not queries

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets one of `INSERT`, `UPDATE`, `DELETE`, `CREATE`, `CREATE TEMP TABLE`, `DROP`, `COPY TO`, `EXPORT DATABASE`, `ATTACH`, `SET`, `LOAD`, `CALL`, `CHECKPOINT`, `BEGIN` or `PRAGMA enable_profiling`
- **THEN** the call fails, and the table, the folder, the settings and the attached databases are unchanged

##### Example: changes inside a query

- **GIVEN** the database of the examples with a sequence `s` and a view that calls `nextval('s')`
- **WHEN** `db_query` gets a query whose common table expression inserts into `t`, a query that calls `nextval('s')`, or a query of the view
- **THEN** the call fails, `t` still has 3 rows and the sequence has not moved

##### Example: functions with side effects

- **GIVEN** the database of the examples with a view on `enable_logging`, a view on that view, and macros that read the views
- **WHEN** `db_query` gets a query of `enable_profiling`, `enable_logging`, `force_checkpoint`, `write_log` or `json_execute_serialized_sql`, directly, in a subquery, or through the views or macros
- **THEN** the call fails, and the folder and the settings are unchanged

##### Example: EXPLAIN ANALYZE of a statement that writes

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets `EXPLAIN ANALYZE` of a `COPY TO`, an `INSERT` or a `CREATE TABLE`, also with options and with comments between the words
- **THEN** the call fails, no file is written and `t` still has 3 rows

##### Example: a function chosen while the query runs

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets, 20 times, a query whose `query()` argument depends on `random()` or `current_query()`, or a query of `enable_logging()` in a branch that DuckDB drops
- **THEN** every call fails and logging is still off

##### Example: an apostrophe with a combining character

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets a text in which an apostrophe has a combining character next to it, followed by a `COPY TO`
- **THEN** the call fails and no file is written

---
### Requirement: Reads keep working

`db_query` SHALL run every single statement that only reads, and `db_describe` SHALL describe tables, files and queries.

#### Scenario: Statements that read

- **WHEN** the text is one statement that only reads
- **THEN** its rows are returned

##### Example: files

- **GIVEN** the database of the examples and a Parquet file with the rows of `t`
- **WHEN** `db_query` reads `rows.csv`, the Parquet file or a glob of files, by name or through `read_csv` and `read_parquet`
- **THEN** the 3 rows are returned, also on a connection opened with `read_only: true`

##### Example: other statements that read

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets `WITH`, `FROM`, `VALUES`, `SHOW TABLES`, `DESCRIBE`, `SUMMARIZE`, `PIVOT` with an `IN` list, `EXPLAIN`, `EXPLAIN ANALYZE` of a query, `PRAGMA table_info('t')`, or a query with a trailing semicolon or comment
- **THEN** each returns rows

##### Example: what db_describe describes

- **GIVEN** the database of the examples
- **WHEN** `db_describe` gets the table `t`, the table `main.t`, the file `'rows.csv'`, or a query with a trailing semicolon or comment
- **THEN** it returns the columns `a` and `b` with their types

#### Scenario: A transaction the user opened

- **WHEN** a transaction opened through `db_execute` has not ended
- **THEN** `db_query` reads what the transaction wrote, refuses changes, and leaves the transaction open

##### Example: reading before the commit

- **GIVEN** the database of the examples, after `BEGIN` and an `INSERT` of a fourth row through `db_execute`
- **WHEN** `db_query` counts the rows of `t`, then gets a query whose common table expression inserts into `t`, and then `ROLLBACK` runs through `db_execute`
- **THEN** the count is 4, the second call fails, and `t` has 3 rows after the `ROLLBACK`

---
### Requirement: The row limit does not depend on the text

`db_query` SHALL return at most `limit` rows. The words in the text SHALL NOT change that. The markdown output SHALL say when there were more rows.

#### Scenario: The word limit in the text

- **WHEN** the text contains the word `limit` in a name, a string, a comment or a `LIMIT` clause
- **THEN** the result has the rows of the statement, cut off at `limit`

##### Example: limit in names, comments and clauses

- **GIVEN** a query that produces 50 rows
- **WHEN** `db_query` runs it with `limit` 10, with the word `limit` as a column name, in a string, in a comment, and with `LIMIT 20` in the text
- **THEN** each result has 10 rows and its markdown output says that there are more, and with `LIMIT 5` in the text it has 5 rows and does not say so

##### Example: limits at the edges

- **GIVEN** a query that produces 3 rows
- **WHEN** `db_query` runs it with `limit` 3, 0, a negative number and the largest integer
- **THEN** it returns 3 rows and no more are reported, no rows, an error about the parameter, and 3 rows

---
### Requirement: read_only opens the file read-only

`db_connect` with `read_only: true` SHALL open the file in DuckDB's read-only mode, and `db_execute` SHALL refuse to run on that connection. A database in memory cannot be opened in that mode; there, `read_only: true` SHALL make `db_execute` refuse to run and nothing else.

#### Scenario: Opening with read_only

- **WHEN** `db_connect` is called with `read_only: true`
- **THEN** DuckDB reports the database as read-only, and `db_execute` fails

##### Example: a file

- **GIVEN** the database of the examples
- **WHEN** it is connected with `read_only: true`
- **THEN** `duckdb_databases()` reports it as read-only, `db_execute` fails, and the bytes of the file are the same after disconnecting

##### Example: a file that does not exist

- **GIVEN** a path at which there is no file
- **WHEN** it is connected with `read_only: true`
- **THEN** the call fails, the error does not speak of a storage version, and no file is created

##### Example: memory

- **GIVEN** no path
- **WHEN** it is connected with `read_only: true`
- **THEN** `db_query` works and `db_execute` fails

##### Example: a file of a newer storage version

- **GIVEN** a copy of the database of the examples whose header has a storage version this engine does not know
- **WHEN** it is connected
- **THEN** the call fails with the storage version error and its advice
