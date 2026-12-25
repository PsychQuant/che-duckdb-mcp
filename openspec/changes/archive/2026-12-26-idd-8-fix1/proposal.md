## Problem

A thread of its own for the database actor made each call leave the thread it was on. The tests then all had their databases open at the same time and took 2.8 GB instead of 450 MB.

The spec also said that the depth never ends the server. The threads that DuckDB starts itself have a stack of 512 KB, and one of them can use it up when it turns a table with a very deep `CHECK` into text.

## Root Cause

A custom executor is always reached by a switch of threads. A call of DuckDB before the change stayed on its thread until it had ended.

## Proposed Solution

- No executor: each method that uses DuckDB runs its work on a new thread with a stack of 512 MB and waits for it. For the callers nothing changes, and the memory of a deep stack is given back after the call.
- Opening and closing a database is done there too, because DuckDB reads and releases deep definitions by recursion.
- The spec names the one case that is left.

## Non-Goals

- The stack of the threads that DuckDB starts. That is issue 16.

## Success Criteria

- `DeepStatementTests` pass, and fail when any of the methods for queries, statements, opening or closing does not use the large stack. The tests as a whole take as much memory as before the change.

## Impact

- Affected specs: statement-depth (modified)
- Affected code:
  - New: Sources/CheDuckDBMCP/DatabaseManager/LargeStack.swift
  - Modified: Sources/CheDuckDBMCP/DatabaseManager/DatabaseManager.swift, Tests/CheDuckDBMCPTests/DeepStatementTests.swift, CLAUDE.md
  - Removed: Sources/CheDuckDBMCP/DatabaseManager/DatabaseThread.swift
