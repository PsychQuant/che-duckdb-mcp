## 1. Tests first

- [x] 1.1 Tests describe the findings of the fifth review; verification: the new tests failed before the change, and `NameLookupTests` and `ReadStatementTests` pass after it.

## 2. Behaviour

- [x] 2.1 Requirement "Reads that cannot be checked are refused": the message says that another name for a common table expression solves it, and nothing more or less is refused; verification: `NameLookupTests` pass.
- [x] 2.2 Requirement "Reads keep working": `db_describe` describes a refused view only by a name with which DuckDB finds it; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md and CHANGELOG.md say so; verification: content review against the list in the spec.
