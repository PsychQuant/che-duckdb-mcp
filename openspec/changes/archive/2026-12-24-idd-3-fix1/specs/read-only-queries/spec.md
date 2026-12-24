## MODIFIED Requirements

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
