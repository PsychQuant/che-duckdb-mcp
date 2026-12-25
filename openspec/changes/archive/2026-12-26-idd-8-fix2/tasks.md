## 1. Behaviour

- [x] 1.1 Requirement "Deep statements do not end the server": without a new thread the work is done on the thread at hand; verification: `DeepStatementTests` ask for a stack that no system gives.
- [x] 1.2 The spec names the threads of DuckDB and the depths at which they ended a release build; verification: inserts, queries and lists next to a `CHECK`, a `DEFAULT` and a generated column with 400, 600, 800 and 950 levels.

## 2. Texts

- [x] 2.1 CHANGELOG.md says that a table definition is not covered; verification: content review against the measurements.
