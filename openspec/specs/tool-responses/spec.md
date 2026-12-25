# tool-responses Specification

## Purpose

TBD - created by archiving change 'idd-6-json-answers'. Update Purpose after archive.

## Requirements

### Requirement: JSON answers escape the text they are given

The answers that a tool gives as JSON SHALL be valid JSON whatever text of the user is in them, and SHALL have that text unchanged when they are parsed. This covers the path in the answer of `db_connect`, and the name in the answers of `get_function_docs` and `get_sql_syntax` when nothing was found. A `/` SHALL be written without a backslash in these answers.

#### Scenario: Text of the user in an answer

- **WHEN** a tool gives an answer that has a path or a name of the user in it
- **THEN** the answer can be parsed as JSON, and the path or name is the one that was given

##### Example: the path of a database

- **GIVEN** a folder with the name `a"b`
- **WHEN** `db_connect` gets `a"b/c"d.duckdb`, `a"b\c.duckdb`, or a path with a line break
- **THEN** `path` in the parsed answer is the text that was given; DuckDB takes the `\` for a separator, so the second file is in the folder

##### Example: documentation that was not found

- **GIVEN** no function and no statement with the name `no"such\fn`
- **WHEN** `get_function_docs` or `get_sql_syntax` gets this name
- **THEN** the parsed answer has the error and the name that was given
