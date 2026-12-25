## Problem

`db_query` and `db_describe` are described as read-only, but both can drop tables and write files. `db_connect` with `read_only: true` does not prevent it.

## Root Cause

- `db_query` looks at the first word of the text only, and passes the text to an interface of DuckDB that runs every statement in it. When the text contains the word `limit`, nothing is added around it, so a second statement runs as written. Without that word, the text is put in parentheses, which one closing parenthesis undoes.
- `db_describe` puts its argument into a `DESCRIBE` text without any check.
- `read_only: true` is a flag that only `db_execute` reads. The file is opened for reading and writing.

## Proposed Solution

One check for both tools, based on what DuckDB itself parsed and planned, not on the text:

1. DuckDB's parser says how many statements the text has and whether it is a query (`SELECT` in DuckDB's classification, which includes `SHOW`, `DESCRIBE`, `SUMMARIZE`, `VALUES` and `FROM`). Nothing is prepared before that, because preparing an `EXPORT DATABASE` already creates its folder. Only one query, or an `EXPLAIN` of one, is accepted. A list of `PRAGMA`s that only report is run as the equivalent query.
2. The statement runs inside `BEGIN TRANSACTION READ ONLY`, in which DuckDB refuses changes to the data, also those inside a query such as `nextval`.
3. DuckDB's own plan of the statement names every table function in it, also behind a view, a macro or `query()`. The ones that change the engine or write files are refused.

`read_only: true` opens the file with `access_mode = READ_ONLY`. The row limit is applied around the statement after DuckDB confirmed that it is one query.

## Non-Goals

- `db_execute` keeps its behaviour: it changes data, and it refuses to run on a connection opened with `read_only: true`.
- This is not a sandbox. A query can still read every file and address the process can read, because reading CSV and Parquet files is a normal use.
- Functions of extensions the user loads with `db_execute` are not known to the check.
- The version number, the committed binaries and the marketplace stay as they are.

## Success Criteria

- The three calls of issue 3 are refused and leave the database and the folder unchanged, on a connection with and without `read_only: true`.
- Reads of CSV and Parquet files, `SHOW`, `DESCRIBE`, `SUMMARIZE`, `EXPLAIN` and the reporting `PRAGMA`s work.

## Impact

- Affected specs: read-only-queries (new)
- Affected code:
  - Modified: Package.swift, Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Sources/CheDuckDBMCP/DatabaseManager/ResultFormatter.swift, Sources/CheDuckDBMCP/Server.swift, README.md, README_zh-TW.md, CHANGELOG.md, CLAUDE.md, mcpb/manifest.json
  - New: Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Tests/CheDuckDBMCPTests
  - Removed: none
