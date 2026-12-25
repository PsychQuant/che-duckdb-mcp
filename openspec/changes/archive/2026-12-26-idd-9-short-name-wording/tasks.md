## 1. Tests first

- [x] 1.1 Tests expect the given name in the message, no advice for queries, and for a whole name that does not exist that there is none; verification: they failed with the old message, and `ReadStatementTests` pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Reads that cannot be checked are refused": the message of `db_describe` for a name has the reason and no advice for queries; verification: `ReadStatementTests` pass, and `RefusedStatementTests` and `NameLookupTests` still find the advice in the messages of `db_query`.

## 3. Texts

- [x] 3.1 The entry in CHANGELOG.md for the unreleased message is still correct; verification: content review against the spec.
