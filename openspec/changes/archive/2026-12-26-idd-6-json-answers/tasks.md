## 1. Tests first

- [x] 1.1 Tests give paths and names with quotation marks, backslashes and control characters, and parse the answers; verification: they failed with the string templates, and `ToolResponseTests` pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "JSON answers escape the text they are given": all answers that were templates go through the encoder; verification: `ToolResponseTests` pass, and `Server.swift` has no JSON template left.

## 3. Texts

- [x] 3.1 CHANGELOG.md and CLAUDE.md say so; verification: content review against the spec.
