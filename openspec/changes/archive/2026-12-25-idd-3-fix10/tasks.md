## 1. Tests first

- [x] 1.1 Tests state which error each short name gets, and describe a file and a name that does not exist when every statement is refused; verification: they failed with the old message, and `ReadStatementTests` pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Reads that cannot be checked are refused": the message for a short name says why the call is refused; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 CHANGELOG.md says so; verification: content review against the spec.
