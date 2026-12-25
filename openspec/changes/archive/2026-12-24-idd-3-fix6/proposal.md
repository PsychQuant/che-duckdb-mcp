## Problem

The automated security review of idd-3-fix5 found that `system.main.query_table('v')` still read a view `v` that names a function with side effects with its schema. The macros do not stand in for a function that is named with its schema, and `query_table` was checked only without it. Logging could be switched on that way.

An error in something a query leads to could show the text that the tool puts around the query.

## Root Cause

The check covered the functions with side effects and those that take a statement as a text when they are named with their schema, but not those that take the name of a table as a text.

## Proposed Solution

- When a database has something the macros cannot stop, `query_table`, `pragma_show` and `pragma_table_info` are refused also when the query or a definition names them with their schema.
- An error whose line is not in the text of the user is reported without the line.

## Non-Goals

- Nothing changes in a database without such a definition.

## Success Criteria

- `NameLookupTests` cover the three functions named with their schema, in the query, in a view and in a macro.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/SideEffects.swift, Sources/CheDuckDBMCP/DatabaseManager/ReadOnlyGuard.swift, Tests/CheDuckDBMCPTests, README.md, README_zh-TW.md
  - New: none
  - Removed: none
