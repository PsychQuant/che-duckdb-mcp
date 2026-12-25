## 1. Behaviour

- [x] 1.1 Requirement "Dual documentation source loading": a text without a heading is a failed download and is not cached; verification: `DocsLoadingTests` pass, and fail when any text is taken.
- [x] 1.2 Requirement "Conditional HTTP caching with ETag and Last-Modified": a damaged cached file is downloaded again after HTTP 304; verification: `DocsLoadingTests` pass, and fail without that download.

## 2. Tests

- [x] 2.1 The tests of `refresh_docs` look at the version of both documents, also in the search; verification: they fail when a refresh does not use the new `duckdb-docs.md` or does not renew the search.
