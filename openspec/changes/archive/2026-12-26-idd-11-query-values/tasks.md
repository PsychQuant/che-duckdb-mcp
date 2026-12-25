## 1. Tests first

- [x] 1.1 Tests query one value of each type, texts that look like numbers, `NULL` in the three formats, `VARIANT` columns, and queries with a comment after the semicolon; verification: `QueryValueTests` ended the test process with the present code and pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Values are written as DuckDB writes them": `db_query` reads every value as a text from an outer query, and no path reads the type of a column through the C interface; verification: `QueryValueTests`, `ReadStatementTests`, `RefusedStatementTests`, `NameLookupTests` and `RowLimitTests` pass.
- [x] 2.2 Requirement "The JSON output follows the type of the column": numbers keep all digits, texts stay texts, `NULL` is `null`; verification: `QueryValueTests` pass.
- [x] 2.3 Requirement "NULL differs from text": CSV and markdown too; verification: `QueryValueTests` pass.
- [x] 2.4 Requirement "Deep statements do not end the server": the outer query counts as one level; verification: a release build ran 497 nested subqueries and refused 498, `DeepStatementTests` pass.

## 3. Texts

- [x] 3.1 CHANGELOG.md, both READMEs, CLAUDE.md and the description of the parameter `format` say so; verification: content review against the spec.
