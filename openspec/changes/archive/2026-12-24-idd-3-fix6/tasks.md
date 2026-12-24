## 1. Tests first

- [x] 1.1 Tests describe `query_table`, `pragma_show` and `pragma_table_info` named with their schema, in a query, a view and a macro; verification: the calls switched logging on before the change, and `NameLookupTests` pass after it.

## 2. Behaviour

- [x] 2.1 Requirements "Query tools run one statement that only reads" and "Reads that cannot be checked are refused"; verification: `NameLookupTests` pass.
- [x] 2.2 Requirement "Reads keep working": errors show the text of the user or no line; verification: `ReadStatementTests` pass.

## 3. Texts

- [x] 3.1 README.md and README_zh-TW.md say what is refused; verification: content review against the list in the spec.
