## Problem

`db_query` loses the type of what it returns, in both steps from a value to the answer (issues 11 and 4).

- Values of many types are missing from the answer: `HUGEINT`, which every `sum()` of integers returns, lists, structs, maps, enums, blobs, bits and `TIMESTAMPTZ`. Dates and times are in the notation of Swift. A `VARIANT` column ends the server.
- The JSON output turns text into a number or a boolean when it looks like one. `'00123'` becomes `123`, and `'inf'` or `'nan'` end the server. A `NULL` is missing.

## Root Cause

`DatabaseManager.extractCellValue` converts the types it knows, one by one, and gives nothing for the others. The C interface of DuckDB does not know `VARIANT` and ends the process when it is asked for the type. `ResultFormatter.formatAsJSON` then guesses from the text what the type was.

## Proposed Solution

- `db_query` puts the query into one that casts every column to `VARCHAR` and gives the type of every column. DuckDB writes the values, and the types come from DuckDB.
- The JSON output uses the type: numbers and booleans are written as such, `NULL` as `null`, everything else as a string.
- A comment after the semicolon at the end of a query is left out, so that such a query fits into the other one too. DuckDB's parser says where the query ends.

## Non-Goals

- Lists and structs are not written as arrays and objects of JSON. They are texts, as issue 4 asks.
- The memory that a large result takes does not change here (issue 7).

## Success Criteria

- Every row of the tables in both issues has a test. The tests end the test process with the present code and pass after the change.

## Impact

- Affected specs: query-values (new), statement-depth
- Affected code:
  - New: Tests/CheDuckDBMCPTests/QueryValueTests.swift
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Sources/CheDuckDBMCP/DatabaseManager/QueryParser.swift, Sources/CheDuckDBMCP/DatabaseManager/ResultFormatter.swift, Sources/CheDuckDBMCP/Server.swift, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md
  - Removed: none
