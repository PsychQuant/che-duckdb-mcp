## 1. Behaviour

- [x] 1.1 Requirement "Dual documentation source loading": a text without a heading is taken as it is, and `refresh_docs` fails only when neither document could be downloaded; verification: `DocsLoadingTests` pass, and fail when a downloaded `llms.txt` without a heading counts as a failure.
- [x] 1.2 Requirement "Conditional HTTP caching with ETag and Last-Modified": a cached file is used after HTTP 304 without a look at its headings; verification: `DocsLoadingTests` pass.

## 2. Tests

- [x] 2.1 The refresh while the documents load, and the network that does not answer; verification: the first fails when the refresh keeps the old `duckdb-docs.md`, and the second fails in less than a minute when `db_query` waits for the documentation.
