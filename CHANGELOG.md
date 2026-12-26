# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- The server starts without a network and without a cache (PsychQuant/che-duckdb-mcp#5). Before, it ended at the start, so that the database tools could not be used either. The documentation is now loaded in the background; a documentation tool waits for it, says when it could not be downloaded, and tries again at the next call.
- `refresh_docs` says when neither document could be downloaded (PsychQuant/che-duckdb-mcp#5), and what was loaded before is still used. Before, it reported success when the cache was used. A document that cannot be written to the cache is used all the same.

## [2.5.0] - 2026-12-26

**Please update.** In 2.3.0 and before, a connection opened with `read_only: true` could still lose tables: `db_query` ran a second statement such as `DROP TABLE` after the query.

What can stop working:

- With `read_only: true` the database file must already exist.
- `db_query` runs one statement in a call, and only one that reads. Others, such as `ATTACH`, `SET` and `COPY … TO`, need `db_execute`, which works only on a connection that was not opened with `read_only: true`.
- Every query takes about 20 to 50 milliseconds longer, for the check.

Known problems:

- There is no memory limit: a query with large intermediate results can use all the memory of the computer (PsychQuant/che-duckdb-mcp#7). `SET memory_limit` through `db_execute` helps with some queries, not with all, and not on a connection opened with `read_only: true`.
- The values of some column types are missing from the results of `db_query`, such as `HUGEINT` (the result of `sum()` on integers), lists, structs and `TIMESTAMPTZ`. Dates and times are written as descriptions, such as `Date(days: 20455)`. A `VARIANT` column ends the server (PsychQuant/che-duckdb-mcp#4).
- The JSON output, which is the default, changes text that looks like a number or like `true` or `false`: `'00123'` becomes 123, and a very large number is rounded. It leaves out a column that is `NULL`, and `inf` or `nan` ends the server (PsychQuant/che-duckdb-mcp#11).
- Until these two are fixed, cast such columns to `VARCHAR` and use `format: "csv"` when the values must be exact.
- A table whose definition has a very deep expression, of about 600 levels or more, can end the server (PsychQuant/che-duckdb-mcp#16).

There is no release 2.3.1 or 2.4.0 of the server; the plugin had these numbers.

### Security

- **`db_query` and `db_describe` only read** (PsychQuant/che-duckdb-mcp#3). Both could drop tables and write files, for example with `SELECT 1 LIMIT 1; DROP TABLE a`. They now run one statement, and only if DuckDB's parser finds that it is a query. It runs in a read-only transaction that is rolled back, unless a transaction opened with `db_execute` has not ended, and functions with side effects are refused while it runs, also when a view, a macro or a generated column calls them. This does not depend on `read_only`.
- **`db_connect` with `read_only: true` opens the file in DuckDB's read-only mode**. Before, only `db_execute` looked at the flag. The file must now exist; before, a missing file was created.

### Changed

- `db_query` returns at most `limit` rows whatever the text contains. Before, the word `limit` anywhere in the text switched the limit off in DuckDB, and the rows were cut off only after all of them had been produced. A negative `limit` is an error; before, it ended the server.
- `EXPLAIN` and the PRAGMAs that only report now work in `db_query` without the word `limit` in the text. Other PRAGMAs are refused.
- `db_list_tables` and `db_info` read DuckDB's catalog and no longer a view of the database that is named `duckdb_views`.
- `db_query` refuses statements it cannot check, such as `query('…')`, a `PIVOT` without an `IN` list, and views that another client created without SQL. The README has the list. It also refuses `nextval` and `setseed`; use `db_execute`.
- `db_describe` still gives the columns of a view or table that `db_query` refuses, but only for its whole name, `database.schema.name`. For a shorter name the message says why it is refused and asks for the whole one.
- When a query has two columns of the same name, DuckDB can add a suffix to the second (`a`, `a_1`).
- Tables that `read_csv(…, store_rejects = true)` fills are gone after the call. To keep them, run the statement with `db_execute`.
- The markdown output of a result that was cut off says that there are more rows, not how many.

### Fixed

- A deep statement, such as a sum of 600 terms or a chain of 200 common table expressions, no longer ends the server (PsychQuant/che-duckdb-mcp#8). It runs up to DuckDB's limit, `max_expression_depth` (1000 levels as DuckDB counts them), and over that it is an error. This is not so for the definition of a table (PsychQuant/che-duckdb-mcp#16): a generated column with 600 levels ended the server at an insert, and a generated column, `DEFAULT` or `CHECK` with 950 levels at a query or a list.
- `db_connect`, `get_function_docs` and `get_sql_syntax` escape the path or name in their JSON answers (PsychQuant/che-duckdb-mcp#6). Before, a quotation mark, a backslash or a control character in it could make the answer invalid or change the text.
- `db_connect` reports a storage version mismatch only when DuckDB does. Before, every I/O error, such as a missing folder or a locked file, was reported as one.
- The released binary no longer holds paths of the computer that built it.
- **Manifest `display_name` — removed literal `&`** (`"DuckDB Documentation & Database"` → `"DuckDB Documentation and Database"`). A literal `&` (ampersand) in `mcpb/manifest.json` `display_name` makes Claude Desktop 1.18286.0's tool-injection layer silently drop the **entire** server from every conversation — handshake + `tools/list` complete but no tool is injected, and nothing surfaces in any log. Root-caused and confirmed by single-variable intervention in the sibling che-ical-mcp (PsychQuant/che-ical-mcp#166); this server carried the same landmine (found via a cross-che-mcps sweep) but is not currently Desktop-installed, so it was pre-emptively fixed before it could impact users.

## [2.3.0] - 2026-05-29

### Changed
- Bump embedded DuckDB engine from `v1.5.0-dev8547` (revision `d90cf8d`) to **`v1.6.0-dev3343`** (revision `4d9fb7c`) so the MCP can read `.duckdb` files written by the R `duckdb` package v1.5.2 (the `ai_martech` pipeline writer). DuckDB storage is forward-incompatible; the embedded engine must track the writer. Fixes PsychQuant/che-duckdb-mcp#2.
- Updated `swiftBindingRevision` constant (reported by `db_info`) to `4d9fb7c`.

### Notes
- duckdb-swift has no stable `v1.5.2` tag (tags jump `v1.5.0-dev*` → `v1.6.0-dev*`). The originally-targeted `v1.6.0-dev6343` does **not** compile with the current toolchain (Apple clang 21 / macOS 26 SDK): that tag amalgamates the vendored ICU extension into unity-build files where `utmscale.cpp`'s `#define milliseconds/seconds/...` (no `#undef`) leak into `timezone.h`/`simpletz.h` parameter names. `v1.6.0-dev3343` is the same v1.6.0-dev engine line (newer than 1.5.2), compiles ICU per-file, and builds + verifies cleanly.
- Forward-compat reminder: the embedded engine must track whatever writer produces the DBs it reads (DuckDB storage is forward-incompatible).

## [2.2.0] - 2026-04-14

### Added
- First GitHub release of the 2.x line (includes all 2.0.0 changes that only existed as local builds).

### Fixed
- `db_query` / `db_execute` / `db_connect` / `db_list_tables` / `db_describe` now surface DuckDB's actual error messages (Binder Error, Catalog Error, Parser Error, etc.) instead of opaque `DuckDB.DatabaseError error N` strings. Root cause: `error.localizedDescription` bridged enum errors via NSError and dropped the `reason` associated value. New `DatabaseManager.extractMessage(from:)` helper pattern-matches `DuckDB.DatabaseError` cases to surface the reason. Fixes PsychQuant/che-duckdb-mcp#1.

### Changed
- `mcpb/manifest.json` version synced from stale `1.1.0` to `2.2.0`.

## [2.0.0] - 2026-04-12

### Added
- TF-IDF inverted index search engine with cosine similarity scoring
- Fuzzy matching for function names (Levenshtein distance ≤ 2, case/underscore-insensitive)
- Multi-source documentation: `llms.txt` (3KB LLM reference) + `duckdb-docs.md` (5MB full docs)
- llms.txt results receive 1.5x score bonus and search results include `source` field
- Conditional HTTP caching with ETag/Last-Modified (cache-meta.json persistence)
- Storage format version detection for `.duckdb` files (header offset 0x30)
- Graceful `storageVersionMismatch` error with upgrade suggestions
- `swiftBindingRevision` field in `db_info` response

### Changed
- `duckdb-swift` dependency pinned to revision `d90cf8d` (no longer tracking `branch: main`)
- MCP Swift SDK upgraded from 0.11.0 to 0.12.0 (fixes Swift 6 concurrency errors)
- `DocInfo` response changed from single source to `sources` array with per-source details
- `SearchResult` now includes `source` field indicating origin (`llms.txt` or `duckdb-docs.md`)
- Cache strategy changed from fixed 24-hour expiration to conditional HTTP requests

### Removed
- Retired `CheDuckDBDocsMCP` (docs-only v1.0.0 binary) — all functionality consolidated here

## [1.1.0] - 2026-03-07

### Changed
- Upgrade DuckDB engine from v1.1.3 to v1.5.0-dev (supports storage format v1.0 ~ v1.5)
- Upgrade MCP Swift SDK from 0.10.2 to 0.11.0
- Switch `duckdb-swift` dependency to `branch: "main"` for latest engine

### Fixed
- Fix `DuckDB.DatabaseError error 5` when opening databases created with DuckDB v1.2+

## [1.0.0] - 2025-01-19

### Added
- Initial release combining documentation search and database operations
- **Documentation Tools (8 tools)**:
  - `search_docs` - Search DuckDB documentation by keyword
  - `list_sections` - List all documentation sections
  - `get_section` - Get content of a specific documentation section
  - `get_function_docs` - Get documentation for a specific DuckDB function
  - `list_functions` - List all documented DuckDB functions
  - `get_sql_syntax` - Get SQL syntax documentation for a statement type
  - `refresh_docs` - Force re-download the DuckDB documentation
  - `get_doc_info` - Get information about the loaded documentation
- **Database Tools (6 tools)**:
  - `db_connect` - Connect to a DuckDB database file or in-memory database
  - `db_query` - Execute SELECT queries with JSON/Markdown/CSV output
  - `db_execute` - Execute DDL/DML statements
  - `db_list_tables` - List all tables and views
  - `db_describe` - Describe table structure or query result schema
  - `db_info` - Get information about the current database connection
- Support for JSON, Markdown, and CSV output formats
- Automatic documentation caching in temporary directory
