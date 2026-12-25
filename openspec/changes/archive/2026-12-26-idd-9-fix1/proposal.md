## Problem

The review of the wording of `db_describe` found that the spec is narrower than the program. The spec says that a whole name that does not exist gets the reason and "there is no such table or view" when every statement is refused. The program also says it when only the last part of the name is the name of something refused in another schema.

## Root Cause

The spec named one case and not the rule.

## Proposed Solution

- The spec says when the message is given: the whole name is refused, and no table or view has it. A test has the second case.

## Non-Goals

- The program does not change.

## Success Criteria

- `ReadStatementTests` pass with the new case.

## Impact

- Affected specs: read-only-queries (modified)
- Affected code:
  - Modified: Tests/CheDuckDBMCPTests/ReadStatementTests.swift
  - New: none
  - Removed: none
