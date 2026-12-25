## Problem

`db_connect` puts the path of the database into its JSON answer without escaping it. With a quotation mark or a backslash in the path the answer is not valid JSON. The answers of `get_function_docs` and `get_sql_syntax` for something that was not found have the same defect.

## Root Cause

Seven answers of the server are string templates. Three of them take text of the user.

## Proposed Solution

- One function gives the fields of an answer to `JSONEncoder`, and all seven answers use it.

## Non-Goals

- The fields of the answers do not change. Their order does: they are sorted by name, as in the answers of the other tools.
- The JSON of query results has a defect of its own (issue 11) and does not change here.

## Success Criteria

- With a quotation mark, a backslash or a control character in the path or the name, the answer can be parsed and has the same text in it. The tests fail with the templates and pass after the change.

## Impact

- Affected specs: tool-responses (new)
- Affected code:
  - New: Sources/CheDuckDBMCP/ToolResponse.swift, Tests/CheDuckDBMCPTests/ToolResponseTests.swift
  - Modified: Sources/CheDuckDBMCP/Server.swift, CHANGELOG.md, CLAUDE.md
  - Removed: none
