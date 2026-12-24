## 1. Tests first

- [x] 1.1 Tests describe views and tables with a name of DuckDB, names in other schemas and in common table expressions, comments in `EXPLAIN` and `PRAGMA`, and the text in errors; verification: the calls of the review report behaved as it says on the reviewed commit, and the tests pass after the change.

## 2. Behaviour

- [x] 2.1 Requirements "Query tools run one statement that only reads" and "Reads that cannot be checked are refused"; verification: `RefusedStatementTests` pass.
- [x] 2.2 Requirement "Reads keep working"; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md, CHANGELOG.md and CLAUDE.md say what is refused; verification: content review against the tests and the list in the spec.
