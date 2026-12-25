## 1. Tests first

- [x] 1.1 Tests describe each finding of the fourth review; verification: the calls failed or answered wrongly before the change, and `NameLookupTests` and `ReadStatementTests` pass after it.

## 2. Behaviour

- [x] 2.1 Requirement "Query tools run one statement that only reads": a query in a transaction of the user leaves no temporary table, row or type; verification: `ReadStatementTests` pass.
- [x] 2.2 Requirement "Reads keep working": `db_describe` does not choose between names, errors show the text of the user or no line, and all forms of a reporting PRAGMA are read; verification: `ReadStatementTests` pass.
- [x] 2.3 Requirement "Reads that cannot be checked are refused": names are compared by kind; verification: `NameLookupTests` pass.

## 3. Texts

- [x] 3.1 README.md and README_zh-TW.md say what is refused; verification: content review against the list in the spec.
