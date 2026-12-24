## 1. Tests first

- [x] 1.1 The calls of issue 3 are tests that fail on `main`: a second statement after the word limit, and a second statement in the arguments of db_describe; verification: `IssueThreeTests` failed before the change and pass after it.
- [x] 1.2 Tests describe the other refusals: statement types that are not queries, changes inside a query, table functions with side effects, EXPLAIN ANALYZE of a statement that writes; verification: `RefusedStatementTests`.
- [x] 1.3 Tests describe the reads that must work: files, other statements that read, what db_describe describes, reading before the commit; verification: `ReadStatementTests`.
- [x] 1.4 Tests describe the row limit (limit in names, comments and clauses; limits at the edges) and opening with read_only (a file, a file that does not exist, memory, a file of a newer storage version); verification: `RowLimitTests` and `ConnectTests`.

## 2. Behaviour

- [x] 2.1 Requirement "Query tools run one statement that only reads": `db_query` and `db_describe` refuse everything else and leave the database, the settings and the folder unchanged; verification: `IssueThreeTests` and `RefusedStatementTests` pass.
- [x] 2.2 Requirement "Reads keep working": files, `SHOW`, `DESCRIBE`, `SUMMARIZE`, `PIVOT`, `EXPLAIN`, the reporting `PRAGMA`s and reads inside an open transaction return rows; verification: `ReadStatementTests` pass.
- [x] 2.3 Requirement "The row limit does not depend on the text": at most `limit` rows are returned, and the markdown output says when there are more; verification: `RowLimitTests` pass.
- [x] 2.4 Requirement "read_only opens the file read-only": DuckDB reports the file as read-only, a missing file is not created, and only a version mismatch is reported as one; verification: `ConnectTests` pass.
- [x] 2.5 A table function that is new in an upgraded engine is noticed before a release; verification: the test `Every table function of the engine was reviewed` compares the engine with the reviewed list.

## 3. Texts

- [x] 3.1 The tool descriptions, README.md, README_zh-TW.md, the manifest, the help text, CHANGELOG.md and CLAUDE.md say what the tools accept and what `read_only` means; verification: content review against the tests.
