## Problem

A deep expression or a long chain of common table expressions ends the server. A sum of 600 terms and a chain of 200 expressions are enough in a release build. The client only sees that the connection is gone.

## Root Cause

DuckDB walks through a statement by recursion. It counts the levels and refuses a statement over `max_expression_depth`, 1000 by default. The tools ran it on the threads of Swift concurrency, which have a stack of 512 KB, and the stack was used up before the limit was reached.

## Proposed Solution

- The database actor runs its work on a thread of its own with a stack of 512 MB, of which only what is used takes memory.
- DuckDB's limit stays as it is. Over the limit DuckDB returns an error, and the server goes on.

## Non-Goals

- The threads that DuckDB starts itself keep their stack. They only compute expressions, and up to the limit that fits.
- A user who raises `max_expression_depth` can still reach a depth for which no stack is enough.
- Memory: DuckDB needs about 8 GB for a list nested 1000 levels deep, and `memory_limit` does not cover it. That belongs to issue 7.

## Success Criteria

- Sums, calls and chains within the limit run in `db_query`, `db_describe` and `db_execute`; over the limit each tool returns DuckDB's error, and the next statement runs. The same tests end the process without the change.

## Impact

- Affected specs: statement-depth (new)
- Affected code:
  - New: Sources/CheDuckDBMCP/DatabaseManager/DatabaseThread.swift, Tests/CheDuckDBMCPTests/DeepStatementTests.swift
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, CHANGELOG.md, CLAUDE.md
  - Removed: none
