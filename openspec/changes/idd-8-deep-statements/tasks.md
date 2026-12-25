## 1. Tests first

- [x] 1.1 Tests run deep sums, calls and chains within and over the limit with all three tools; verification: without the new thread each shape within the limit ended the test process, and so did a sum and nested calls over the limit; `DeepStatementTests` pass with it.

## 2. Behaviour

- [x] 2.1 Requirement "Deep statements do not end the server": the database actor runs on a thread with a large stack; verification: `DeepStatementTests` pass, and the release build ran every shape of statement that was measured up to 990 levels, apart from those that need more than 2 GB of memory.

## 3. Texts

- [x] 3.1 CHANGELOG.md and CLAUDE.md say so; verification: content review against the tests.
