## 1. Behaviour

- [x] 1.1 Requirement "Dual documentation source loading": the first loading fails when it has no section, and `refresh_docs` fails only when neither document could be downloaded; verification: `DocsLoadingTests` pass, and fail without the difference between the two.

## 2. Tests

- [x] 2.1 The metadata after HTTP 304 and the new `llms.txt` after a refresh; verification: the tests fail when the metadata is cleared, and when the new text is not used.
