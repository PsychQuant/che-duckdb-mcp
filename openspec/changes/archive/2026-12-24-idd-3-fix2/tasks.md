## 1. Tests first

- [x] 1.1 Tests describe tables for rejected lines, names that only look like functions, arguments that run while a statement is planned, functions with side effects behind generated columns and unusual names, refused reads, a view without SQL, and other errors on opening; verification: they failed on the reviewed commit and pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Query tools run one statement that only reads": definitions are parsed, and nothing is left behind; verification: `RefusedStatementTests` pass.
- [x] 2.2 Requirements "Reads keep working" and "Reads that cannot be checked are refused"; verification: `ReadStatementTests` and `RefusedStatementTests` pass.
- [x] 2.3 Requirements "The row limit does not depend on the text" and "read_only opens the file read-only"; verification: `RowLimitTests` and `ConnectTests` pass.

## 3. Texts

- [x] 3.1 The tool descriptions, README.md, README_zh-TW.md, CHANGELOG.md and CLAUDE.md say what is refused; verification: content review against the tests.
