## 1. Tests first

- [x] 1.1 Tests describe a function chosen while the query runs, an apostrophe with a combining character, and functions with side effects behind views and macros; verification: they failed before the change and pass after it (`RefusedStatementTests`).

## 2. Behaviour

- [x] 2.1 Requirement "Query tools run one statement that only reads": the names in the parsed query decide, and the same text gets the same answer each time; verification: `RefusedStatementTests` and `IssueThreeTests` pass.
- [x] 2.2 Harmless views, `query_table()` and databases with sequences can be read; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md, CHANGELOG.md and CLAUDE.md say what is refused; verification: content review against the tests.
