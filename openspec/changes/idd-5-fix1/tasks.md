## 1. Behaviour

- [x] 1.1 Requirement "Dual documentation source loading": one loading at a time, which changes what is loaded only at its end; a refresh that fails says that what was loaded is still used; verification: `DocsLoadingTests` pass, and fail when the refresh does not wait, when it uses the cache, or when a failure drops a document.
- [x] 1.2 Requirement "Cache metadata persistence": a warning whenever metadata is there and cannot be read, and documents that cannot be cached are used; verification: `DocsLoadingTests` pass, and fail without the warning, without the conditional headers, or when the metadata is changed before the document is written.

## 2. Texts

- [x] 2.1 The help text and CHANGELOG.md say so; verification: content review against the tests.
