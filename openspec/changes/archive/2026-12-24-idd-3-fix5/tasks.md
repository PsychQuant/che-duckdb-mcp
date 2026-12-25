## 1. Tests first

- [x] 1.1 Tests describe the names, errors and PRAGMAs of the third report; verification: the calls of the report behaved as it says on the reviewed commit, and the tests pass after the change.

## 2. Behaviour

- [x] 2.1 Requirements "Query tools run one statement that only reads" and "Reads that cannot be checked are refused"; verification: `NameLookupTests` and `RefusedStatementTests` pass.
- [x] 2.2 Requirement "Reads keep working"; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md, CHANGELOG.md and CLAUDE.md say what is refused; verification: content review against the tests and the list in the spec.
