## MODIFIED Requirements

### Requirement: Reads that cannot be checked are refused

The tools decide by names, before DuckDB plans the statement. So `db_query` SHALL refuse the following statements although they may only read, and SHALL refuse no others that read. The message SHALL say what is refused.

- A statement given as a text: `query()`, `json_serialize_plan()` and `json_execute_serialized_sql()`.
- `query_table()`, `pragma_show()`, `pragma_table_info()` and the built-in macros that use them, such as `histogram()`, when the database has a table or view that is refused and the name is not written out as a text without quotation marks.
- A statement that names something refused without using the part with the side effect, such as another column of the same table, and `DESCRIBE`, `SHOW`, `SUMMARIZE` or `EXPLAIN` of something refused.
- Every statement in a database that has a macro with the name of a built-in function or operator when that macro leads to a side effect. DuckDB calls built-in functions by itself, for `||`, `SUMMARIZE`, a file name in `FROM` or `current_date`, and takes the macro instead.
- A view whose definition DuckDB does not give, because a client created it without SQL.
- A `PIVOT` without an `IN` list, which DuckDB turns into several statements.
- A `PRAGMA` that is not one of `collations`, `database_list`, `database_size`, `metadata_info`, `platform`, `show`, `show_databases`, `show_tables`, `show_tables_expanded`, `table_info`, `user_agent` and `version`.
- The parameters of `read_csv` for rejected lines, in a transaction the user opened.
- A text with a NUL character.

`db_describe` SHALL refuse the same statements as `query`, and those that DuckDB's `DESCRIBE` does not accept in parentheses, such as `EXPLAIN` and `PRAGMA`. It SHALL describe every table and view by its name, also one that is refused in a query, without planning it.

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

##### Example: a macro with the name of a built-in function

- **GIVEN** the database of the examples with a macro `||`, `approx_count_distinct`, `read_csv_auto`, `query_table`, `pragma_show`, `list_value`, `get_current_time` or `current_date` that calls `enable_logging`
- **WHEN** `db_query` gets a statement for which DuckDB calls the built-in function of that name
- **THEN** the call fails with a message about `enable_logging`, and logging is still off; `db_describe` with the name of a table, `db_list_tables` and `db_info` still work
