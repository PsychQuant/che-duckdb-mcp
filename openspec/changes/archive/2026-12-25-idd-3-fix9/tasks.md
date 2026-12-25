## 1. Tests first

- [x] 1.1 Tests describe short and whole names of refused views, and a query that fails after the tables for rejected lines were made; verification: they failed on the reviewed code, the second with the clean-up taken out, and `ReadStatementTests` pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Reads that cannot be checked are refused": `db_describe` gives the columns of something refused only for its whole name; verification: `ReadStatementTests` pass.
- [x] 2.2 Requirement "Reads keep working": short names of other tables and views are described; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md, CHANGELOG.md and the description of `db_describe` say so; verification: content review against the spec.
