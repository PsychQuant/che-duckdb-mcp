## 1. Behaviour

- [x] 1.1 Requirement "Deep statements do not end the server": each method that uses DuckDB runs on a thread with a large stack while the caller waits; verification: `DeepStatementTests` pass, and end the test process when `query`, `execute`, `describeTable`, `describeQuery`, `connect` or `disconnect` does not use it. The other tests take 455 MB at most.

## 2. Texts

- [x] 2.1 CLAUDE.md names the new file, and the spec the case that is left; verification: content review against the measurements in a release build.
