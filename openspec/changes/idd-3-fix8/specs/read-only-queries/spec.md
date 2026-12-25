## MODIFIED Requirements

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
