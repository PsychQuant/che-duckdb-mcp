## MODIFIED Requirements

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

`db_describe` SHALL refuse the same statements as `query`, and those that DuckDB's `DESCRIBE` does not accept in parentheses, such as `EXPLAIN` and `PRAGMA`. It SHALL give the columns of a table or view that is refused in a query too, from DuckDB's catalog and without planning it, but only for the whole name `database.schema.name`. For a shorter name of something refused it SHALL fail with a message that says why it is refused and, with the name that was given, that a table or view is described by its whole name, and SHALL show no columns: what a short name means is not worked out here. For a whole name that is refused although no table or view has it, for example because its last part is the name of something refused in another schema, the message SHALL say why and that there is no such table or view. Neither message SHALL have advice that is for a query, such as to use `db_execute`. The names of other tables and views can be short.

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

##### Example: a short name or a file when every statement is refused

- **GIVEN** the database of the examples with a view `p.columns` on `system.main.nextval('s')`, which has the name of a view of DuckDB
- **WHEN** `db_describe` gets `p.columns`, `t`, `'rows.csv'` or `nothing`, and then `test.main.t`
- **THEN** the first four fail with a message that says that the definition of `columns` names `nextval()` with its schema, and the last one returns the columns of `t`
