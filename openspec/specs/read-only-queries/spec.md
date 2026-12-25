# read-only-queries Specification

## Purpose

What `db_query` and `db_describe` accept, so that neither changes data nor writes files, and what `read_only: true` on `db_connect` means.

### The database of the examples

A DuckDB file in a temporary folder. Its table `t` has the columns `a INTEGER` and `b VARCHAR` and the rows (1, 'x'), (2, 'y'), (3, 'z'). The folder also has `rows.csv` with the same rows.

## Requirements

### Requirement: Query tools run one statement that only reads

`db_query` and `db_describe` SHALL run exactly one statement, and only when it reads. That the text is one query SHALL come from DuckDB's parser, and a text SHALL NOT be prepared before the parser has found that. The statement SHALL run in DuckDB's read-only transaction and SHALL be rolled back. When the user has a transaction open, it SHALL run in that one, and what it adds to the temporary tables SHALL be taken out again. What a name means SHALL be decided by DuckDB: while the statement runs, a temporary macro stands in for every function with side effects, and a call of it fails before any of its arguments run, wherever the name comes from. For the functions that a definition or the statement names with their schema, as in `system.main.nextval('s')`, which the macros cannot stop, the parsed text of the statement and of the definitions SHALL be used.

The decision SHALL be the same each time the same text is sent to the same database. It SHALL NOT come from a search in the text of the statement. Only the words before the query in an `EXPLAIN`, and the name and argument of a `PRAGMA`, are taken from the text, because the parser does not take these statements apart; the query they stand for SHALL be checked like any other. The decision SHALL be the same whether or not the connection was opened with `read_only: true`. No call SHALL change data, sequences, settings, the state of the session, attached databases or files, and none SHALL leave a table or a macro behind. The temporary macros are listed by `duckdb_functions()` while the statement runs.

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

- **GIVEN** the database of the examples with a view on `enable_logging`, a view on that view, macros that read the views, and a table with a generated column that calls `write_log`
- **WHEN** `db_query` gets a query of `enable_profiling`, `enable_logging`, `force_checkpoint`, `write_log`, `setseed` or `json_execute_serialized_sql`, directly, in a subquery, in a common table expression that is used, or through the views, the macros or the generated column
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

##### Example: arguments that run while a statement is planned

- **GIVEN** the database of the examples with a sequence `s` and a view `drawn` on `range(nextval('s'))`
- **WHEN** `db_query` gets `FROM range(nextval('s'))`, `EXPLAIN FROM range(nextval('s'))`, `DESCRIBE drawn`, `FROM pragma_show('drawn')`, `PRAGMA table_info('drawn')` or `SELECT json_serialize_plan('FROM drawn')`
- **THEN** each call fails, and the sequence has not moved

##### Example: names in other schemas

- **GIVEN** the database of the examples with a schema `arch` that has a view `t` and a macro `next`, both on `nextval`, and a view `next` on `arch.t`
- **WHEN** `db_query` gets `FROM arch.t`, `FROM query_table('arch.t')`, `SELECT arch.next()`, or a query with a common table expression `next` that uses the view `next` in the expression itself or outside the query the expression belongs to
- **AND** `db_query` gets `SELECT a.drawn() FROM t`, where `drawn` is a macro that calls `enable_logging`
- **THEN** each call fails, the sequence has not moved and logging is still off

##### Example: tables for rejected lines

- **GIVEN** the database of the examples, a CSV file with a line that cannot be read, and a view that reads the file with `store_rejects = true, rejects_table = 't'`
- **WHEN** `db_query` reads the file with these parameters, directly and through the view
- **THEN** its rows are returned, `t` still has 3 rows, and no temporary table or type is left, also in a transaction the user opened and also when the query fails after it has read the file

##### Example: names that DuckDB looks up while the query runs

- **GIVEN** the database of the examples with a view `v` on `enable_logging()`, a view `紀錄` on it, a view `p.v` that calls `nextval`, and a macro that gives its argument to `query_table()`
- **WHEN** `db_query` gets `FROM query_table('v')`, or the same with `v.`, `test..v`, ` v `, `紀錄`, `p.v` or `['t', 'v']`, or gives such a text to `pragma_show()`, `pragma_table_info()`, `histogram()` or the macro
- **THEN** each call fails, the sequence has not moved and logging is still off

##### Example: another search path

- **GIVEN** the same database after `USE p`, `USE test.p`, `SET schema = 'arch'`, `SET search_path = 'p,arch'`, `SET search_path = 'arch,p'` or `USE other` through `db_execute`, where `arch.v` is a table and `other` an attached database
- **WHEN** `db_query` gets `FROM test.p.v`, `FROM test.main.v`, `FROM query_table('test.p.v')`, `SELECT nextval('test.main.s')` or `FROM enable_logging()`
- **THEN** each call fails, the sequence has not moved and logging is still off, and `FROM v` returns the row of `arch.v` where `arch` comes first and fails elsewhere

##### Example: the default table of a database

- **GIVEN** the same database, attached as `other` with `(DEFAULT_TABLE 'v')`
- **WHEN** `db_query` gets `FROM other` or `FROM query_table('other')`
- **THEN** the call fails and logging is still off, and `FROM other.t` returns 3 rows

##### Example: a function named with its schema

- **GIVEN** the database of the examples with a view on `system.main.nextval('s')`, views on that view, macros that name `nextval` and `enable_logging` with their schema, and a view on `query('FROM system.main.enable_logging()')`
- **WHEN** `db_query` gets `SELECT system.main.nextval('s')`, `FROM system.main.enable_logging()`, or a query of one of the views or macros, also through `query_table()` or `system.main.query_table()`, and also in a transaction the user opened
- **THEN** each call is refused, the sequence has not moved and logging is still off

---
### Requirement: Reads keep working

`db_query` SHALL run every single statement that only reads, except those that the requirement "Reads that cannot be checked are refused" lists. `db_describe` SHALL describe tables, files and queries. A name, an alias or a text that only looks like the name of a function with side effects SHALL NOT make a call fail.

#### Scenario: Statements that read

- **WHEN** the text is one statement that only reads
- **THEN** its rows are returned

##### Example: files

- **GIVEN** the database of the examples and a Parquet file with the rows of `t`
- **WHEN** `db_query` reads `rows.csv`, the Parquet file or a glob of files, by name or through `read_csv` and `read_parquet`
- **THEN** the 3 rows are returned, also on a connection opened with `read_only: true`

##### Example: other statements that read

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets `WITH`, `FROM`, `VALUES`, `SHOW TABLES`, `DESCRIBE`, `SUMMARIZE`, `PIVOT` with an `IN` list, `EXPLAIN`, `EXPLAIN ANALYZE` of a query, `PRAGMA table_info('t')`, `PRAGMA table_info='t'`, `PRAGMA "version"`, or a query with a trailing semicolon or comment
- **THEN** each returns rows

##### Example: names that only look like functions

- **GIVEN** the database of the examples with a macro `b` that calls `enable_logging`, and a view that returns the text `call checkpoint() weekly, or run query(1)`
- **WHEN** `db_query` reads the column `b`, the view with the text, or a column with the alias `query`
- **THEN** the rows are returned

##### Example: names that something refused has too

- **GIVEN** the database of the examples with a view `arch.t`, a view `ids` and a macro `arch.total` that call `nextval`, a table `arch.ids`, a macro `total` without side effects, and a table with a column `store_rejects`
- **WHEN** `db_query` reads `t`, `main.t`, `test.t`, `arch.ids`, `total(1)`, a common table expression `ids`, or the column `store_rejects`, also in a transaction the user opened
- **THEN** the rows are returned

##### Example: a view that is refused in a query

- **GIVEN** the database of the examples with a view `numbered` that calls `nextval`
- **WHEN** `db_describe` gets `numbered`
- **THEN** its columns are returned, and the sequence has not moved

##### Example: a common table expression that nothing uses

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets `WITH w AS (FROM enable_logging()) SELECT * FROM t`, which DuckDB runs without looking at `w`
- **THEN** the 3 rows of `t` are returned and logging is still off; with `w` in the last `FROM` the call fails

##### Example: a refused view with a name that others have

- **GIVEN** the database of the examples with views `numbered` and `o.numbered` that call `nextval`, and any search path
- **WHEN** `db_describe` gets `numbered`, `main.numbered` or `test.o.numbered`
- **THEN** the first fails with a message that asks for `database.schema.name`, and the others return the columns of the view they name

##### Example: a refused view in another schema

- **GIVEN** the database of the examples with a view `only_main` and, in the schema `p`, a view `only_p`, whose definitions name `system.main.nextval('s')`
- **WHEN** `db_describe` gets `only_main`, `test.only_main`, `p.only_p`, `test.p.only_p`, `only_p` and `test.only_p`
- **THEN** the first four return the columns of the view, and the last two fail with DuckDB's message that they do not exist; after `USE test.p` the last two return the columns, and `test.only_main` does not exist

##### Example: a refused view with a name of DuckDB

- **GIVEN** the database of the examples with a view `p.duckdb_views` whose definition names `system.main.nextval('s')`
- **WHEN** `db_describe` gets `duckdb_views` or `test.p.duckdb_views`
- **THEN** the first fails with a message that asks for `database.schema.name`, because DuckDB has a view with this name too, and the second returns the columns

##### Example: what db_describe describes

- **GIVEN** the database of the examples
- **WHEN** `db_describe` gets the table `t`, the table `main.t`, the file `'rows.csv'`, or a query with a trailing semicolon or comment
- **THEN** it returns the columns `a` and `b` with their types

##### Example: errors in the words of DuckDB

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets a query of a file that does not exist, `SELECT CAST(b AS INTEGER) FROM t`, a query with an unknown column in its second line, `PRAGMA version('x')`, `PRAGMA table_info('nothing')` or `EXPLAIN SELECT nothing`
- **THEN** the call fails with DuckDB's own message, which shows the line in the text of the user, or no line for a PRAGMA and an EXPLAIN, or with the message that the PRAGMA takes no argument

#### Scenario: A transaction the user opened

- **WHEN** a transaction opened through `db_execute` has not ended
- **THEN** `db_query` reads what the transaction wrote, refuses changes, and leaves the transaction open

##### Example: reading before the commit

- **GIVEN** the database of the examples, after `BEGIN` and an `INSERT` of a fourth row through `db_execute`
- **WHEN** `db_query` counts the rows of `t`, then gets a query whose common table expression inserts into `t`, and then `ROLLBACK` runs through `db_execute`
- **THEN** the count is 4, the second call fails, and `t` has 3 rows after the `ROLLBACK`

##### Example: nothing is left behind

- **GIVEN** the database of the examples, after `BEGIN`, `CREATE TEMP MACRO enable_logging() AS 7` and `CREATE TEMP MACRO setseed(x) AS x + 1` through `db_execute`
- **WHEN** `db_query` gets `FROM t`, `SELECT setseed(1)`, a view on `setseed(1)`, a view on `FROM enable_logging()`, and `SELECT nextval('s')`
- **THEN** the first returns 3 rows, the next two return 2, the others fail, and the macros of the user are still the only temporary macros

##### Example: tables of an earlier call for rejected lines

- **GIVEN** the database of the examples, a view that reads a CSV file with `store_rejects = true`, and the tables `reject_errors` and `reject_scans` that `db_execute` made with it
- **WHEN** `db_query` reads the view, also in a transaction the user opened
- **THEN** its rows are returned, and the two tables have the same rows as before

---
### Requirement: The row limit does not depend on the text

`db_query` SHALL return at most `limit` rows. The words in the text SHALL NOT change that. A column name that occurs twice MAY get a suffix, as DuckDB gives it in a subquery. The markdown output SHALL say when there were more rows.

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

`db_connect` with `read_only: true` SHALL open the file in DuckDB's read-only mode, and `db_execute` SHALL refuse to run on that connection. A database in memory cannot be opened in that mode; there, `read_only: true` SHALL make `db_execute` refuse to run and nothing else. `db_connect` SHALL report a storage version mismatch only when DuckDB does; any other error SHALL keep DuckDB's message.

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

##### Example: other errors on opening

- **GIVEN** a file that is not a database, a folder that does not exist, and a folder that does not exist whose name has the words `storage version`
- **WHEN** `db_connect` gets a path to each, without `read_only`
- **THEN** each call fails with DuckDB's message and without the advice about storage versions

---
### Requirement: Reads that cannot be checked are refused

Some statements can lead past the check, so `db_query` SHALL refuse the following statements although they may only read, and SHALL refuse no others that read. The message SHALL say what is refused.

- A statement given as a text: `query()`, `json_serialize_plan()` and `json_execute_serialized_sql()`.
- `DESCRIBE`, `SHOW`, `SUMMARIZE` or `EXPLAIN` of something refused, and a statement in which something refused is planned but would not run.
- A macro with the name of a function that has a side effect, whatever the macro does. In a transaction the user opened, a temporary macro of the user with such a name is used instead, unless the name is written with its schema.
- A view whose definition DuckDB does not give, because a client created it without SQL.
- When such a view exists, or a definition that names a function with side effects with its schema, such as `system.main.nextval('s')`:
  - every table, view and common table expression that has the name of that view or table in any schema, or of the database it is in, every macro that has the name of that macro in any schema, and everything whose definition uses such a name;
  - every statement, when that view or table has the name of a view of DuckDB, or that macro the name of a function of DuckDB, because DuckDB can use it in any statement;
  - `query_table()`, `pragma_show()`, `pragma_table_info()`, the PRAGMAs `show` and `table_info`, the built-in macros that use them, such as `histogram()`, and everything whose definition names one of these functions with its schema.

  A common table expression is refused with such a name because the server does not work out which of the two the name means. It can be read when it gets another name, and the message SHALL say so.
- A `PIVOT` without an `IN` list, which DuckDB turns into several statements.
- A `PRAGMA` that is not one of `collations`, `database_list`, `database_size`, `metadata_info`, `platform`, `show`, `show_databases`, `show_tables`, `show_tables_expanded`, `table_info`, `user_agent` and `version`.
- A text with a NUL character.

`db_describe` SHALL refuse the same statements as `query`, and those that DuckDB's `DESCRIBE` does not accept in parentheses, such as `EXPLAIN` and `PRAGMA`. It SHALL describe a table or view of the user that is refused in a query too, without planning it, when DuckDB finds it by the name that was given. When that name fits more than one table or view, it SHALL refuse and ask for `database.schema.name`; it SHALL NOT choose one. A name without a schema fits every table and view with that name, those of DuckDB in `main` and `pg_catalog` included, and `x.t` fits every `t` in a schema `x` or in a database `x`.

#### Scenario: A read that cannot be checked

- **WHEN** the text is one of these statements
- **THEN** the call fails, and the message says why

##### Example: refused reads

- **GIVEN** the database of the examples
- **WHEN** `db_query` gets `SELECT * FROM query('SELECT 1')`, `PIVOT t ON b USING sum(a)`, `PRAGMA functions`, or `SELECT 1` with a NUL character at the end
- **THEN** each call fails, with a message that names `query()`, `PIVOT with an IN list`, the PRAGMAs that are allowed, and the NUL character

##### Example: a view without SQL

- **GIVEN** a database file with a view that a client created through DuckDB's relational API, and a view on that view
- **WHEN** `db_query` reads either view
- **THEN** the call fails with a message about the definition, and a table of the same file can still be read

##### Example: something with a name of DuckDB

- **GIVEN** the database of the examples with a macro `||`, `approx_count_distinct`, `read_csv_auto`, `query_table`, `pragma_show`, `list_value`, `get_current_time`, `current_date` or `current_schema`, a view `duckdb_tables`, `duckdb_views` or `duckdb_databases`, or a table `duckdb_columns` with a generated column, that leads to `enable_logging` or `write_log`
- **WHEN** `db_query` gets a statement for which DuckDB uses its own function or view of that name, such as `SHOW TABLES`
- **THEN** the call fails, and logging is still off; `db_describe` with the name of a table, `db_list_tables` and `db_info` still work

##### Example: next to a function named with its schema

- **GIVEN** the database of the examples with a view on `system.main.nextval('s')`
- **WHEN** `db_query` gets `FROM t`, `SHOW TABLES`, `SUMMARIZE t` and `FROM 'rows.csv'`, and then `FROM query_table('t')`, `PRAGMA table_info('t')` and `FROM histogram('t', a)`
- **THEN** the first four return rows, and the others fail with the message that something in the database cannot be checked

##### Example: a common table expression with the name of a refused view

- **GIVEN** the database of the examples with a view `direct` on `system.main.nextval('s')`
- **WHEN** `db_query` gets `WITH direct AS (SELECT 1 AS a) SELECT * FROM direct`, and then the same with the name `mine` in place of `direct`
- **THEN** the first call fails with a message that says to give the common table expression another name, and the second returns 1 row

##### Example: next to a function named with its schema, with names of the other kind

- **GIVEN** a file `log.duckdb` with the table `t`, a view `ln` on `system.main.nextval('s')`, a table `same`, and a macro `same` that calls `system.main.nextval('s')`
- **WHEN** `db_query` gets `FROM t`, `SELECT log(10)`, `SELECT ln(1)` and `FROM same`, and then `FROM ln`, `SELECT same()` and `FROM log`
- **THEN** the first four return rows and the others fail

##### Example: the words for a generated column in a text

- **GIVEN** the database of the examples with a view on `system.main.nextval('s')`, and a table `words` with a column whose default is the text ` GENERATED ALWAYS AS(system.main.nextval(1)`
- **WHEN** `db_query` gets `SELECT a FROM words`
- **THEN** the rows are returned

##### Example: a function named with its schema under a name of DuckDB

- **GIVEN** the database of the examples with a view `duckdb_tables` on `system.main.enable_logging()`
- **WHEN** `db_query` gets `SHOW TABLES` or `SELECT 1`
- **THEN** the call fails with a message that names `duckdb_tables`, and logging is still off
