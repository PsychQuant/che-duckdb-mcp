# query-values Specification

## Purpose

How `db_query` writes the values of a result: their text, their type in the JSON output, and `NULL`.

## Requirements

### Requirement: Values are written as DuckDB writes them

`db_query` SHALL return a value for every column of every row, whatever the type of the column is. The text of a value SHALL be the one DuckDB gives when it casts the value to `VARCHAR`. No type SHALL end the server. The type of a column SHALL come from DuckDB, and a type made with `CREATE TYPE` counts as the type it stands for. A `TIMESTAMPTZ` is in the time zone of the connection.

#### Scenario: A value of any type

- **WHEN** a query returns a value of any type of DuckDB
- **THEN** the answer has this value in the notation of DuckDB

##### Example: one value of each type

- **GIVEN** a database in memory with `TimeZone` set to `UTC`
- **WHEN** `db_query` gets a query of one of these values, also after a row in which the value is `NULL`
- **THEN** the value in the JSON output is the one in the table

| Value | JSON |
|---|---|
| `sum(1::INTEGER)` | `1` |
| `1.50` | `1.50` |
| `0.05::DECIMAL(2,2)` | `0.05` |
| `1e20::DOUBLE` | `1e+20` |
| `'inf'::DOUBLE`, `'nan'::DOUBLE` | `"inf"`, `"nan"` |
| `[1, 2]` | `"[1, 2]"` |
| `{'a': 1}` | `"{'a': 1}"` |
| `MAP {'a': 1}` | `"{a=1}"` |
| `'5'::ENUM ('5')` | `"5"` |
| `'ab'::BLOB`, `'101'::BIT` | `"ab"`, `"101"` |
| `DATE '2026-01-02'` | `"2026-01-02"` |
| `TIMESTAMPTZ '2026-01-02 03:04:05+00'` | `"2026-01-02 03:04:05+00"` |
| `INTERVAL 1 DAY` | `"1 day"` |
| `1::VARIANT` | `"1"` |

##### Example: tables with a column of type VARIANT

- **GIVEN** a table with a column of type `VARIANT`
- **WHEN** `db_query` reads it, also with a comment after the semicolon, with `limit` 0 and with the largest `limit`, or reads `pragma_storage_info()` of a table
- **THEN** each call returns its rows

##### Example: CSV and markdown

- **GIVEN** a database in memory
- **WHEN** `db_query` returns a sum, a list, a date, a text with a line break, a NaN, the text `007` and a value of an enum as CSV and as markdown
- **THEN** both have the same texts for them as DuckDB, and in markdown only the columns with numbers are aligned to the right

##### Example: statements that are not a SELECT

- **GIVEN** a database in memory with a table
- **WHEN** `db_query` gets `SHOW TABLES`, `PRAGMA table_info('a')` or `EXPLAIN SELECT 1`
- **THEN** each returns its rows, with booleans and numbers as such

#### Scenario: A comment after the end of the query

- **WHEN** a query ends with a semicolon and comments follow it
- **THEN** its rows are returned as without them

##### Example: semicolons in texts and comments

- **GIVEN** a database in memory
- **WHEN** `db_query` gets a query with a semicolon in a text, in a comment before its end and in a comment after its end
- **THEN** each call returns the row of the query

---
### Requirement: The JSON output follows the type of the column

In the JSON output of `db_query` a value SHALL be:

- a number, with all digits that DuckDB writes, when the type of the column is `TINYINT`, `SMALLINT`, `INTEGER`, `BIGINT`, `HUGEINT`, `UTINYINT`, `USMALLINT`, `UINTEGER`, `UBIGINT`, `UHUGEINT`, `BIGNUM`, `FLOAT`, `DOUBLE` or `DECIMAL`, except that infinite numbers and NaN are strings, because JSON has none;
- `true` or `false` when the type is `BOOLEAN`;
- `null` when the value is `NULL`;
- a string for every other type, also for lists, structs and the type `JSON`.

A text SHALL NOT be changed, whatever it looks like. The output SHALL be valid JSON. It SHALL be an array with one object on one line for each row, with the columns in the order of the query, and `[]` when there are no rows. A program that reads the numbers of JSON as `DOUBLE` rounds integers above 2^53 itself.

#### Scenario: Text that looks like something else

- **WHEN** a column of type `VARCHAR` has a text that looks like a number, a boolean or `null`, or that has to be escaped
- **THEN** the JSON output has it as a string that is the same text when it is parsed

##### Example: text in a VARCHAR column

- **GIVEN** a database in memory
- **WHEN** `db_query` returns the texts `inf`, `nan`, `00123`, `1e5`, `True`, `null`, an empty text, and texts with quotation marks, backslashes, control characters, a NUL character and an emoji
- **THEN** the answer can be parsed as JSON, and each of them is the same text

#### Scenario: Rows and columns

- **WHEN** a query returns rows
- **THEN** each row is one line of the output and has all columns in the order of the query

##### Example: the example of the README

- **GIVEN** the rows (1, 'Alice') and (2, NULL) with the columns `id` and `name`
- **WHEN** `db_query` returns them as JSON
- **THEN** the lines are `{"id": 1, "name": "Alice"}` and `{"id": 2, "name": null}`

---
### Requirement: NULL differs from text

A `NULL` SHALL look different from every text in the JSON and the CSV output: `null` in JSON, and nothing in CSV, where an empty text is `""`. In the markdown output it SHALL be `*NULL*`. The markdown output is for reading: it does not escape a `|` or a line break in a text.

#### Scenario: NULL

- **WHEN** a row has a `NULL`
- **THEN** its column is in the answer and does not look like an empty text or the text `NULL`

##### Example: NULL next to an empty text and the text NULL

- **GIVEN** a query of `NULL`, an empty text, the text `NULL` and a `NULL` of type `INTEGER`
- **WHEN** `db_query` returns it in each format
- **THEN** JSON has `null`, `""`, `"NULL"` and `null`, the line in CSV is `,"",NULL,`, and the cells in markdown are `*NULL*`, nothing, `NULL` and `*NULL*`
