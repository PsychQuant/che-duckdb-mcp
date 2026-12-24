## 1. Tests first

- [x] 1.1 Tests describe a macro with the name of a built-in function; verification: the calls switched logging on before the change, and `RefusedStatementTests` pass after it.

## 2. Behaviour

- [x] 2.1 Requirement "Reads that cannot be checked are refused": a macro with side effects and the name of a built-in function stops every query; verification: `RefusedStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md and CHANGELOG.md say so; verification: content review against the tests.
