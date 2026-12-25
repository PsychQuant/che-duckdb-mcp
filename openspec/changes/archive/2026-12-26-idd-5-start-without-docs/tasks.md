## 1. Tests first

- [x] 1.1 Tests start the server without a network and a cache, with a network that comes back, with one that does not answer, and with only a cache; verification: the server of `main` ends at the start in the first case, and `DocsLoadingTests` pass after the change.

## 2. Behaviour

- [x] 2.1 Requirement "Dual documentation source loading": the server starts without the documentation, and the documentation tools try again; verification: `DocsLoadingTests` pass, and the built server answers `db_connect` and `db_query` with an empty home and no network.
- [x] 2.2 Requirement "Cache metadata persistence": metadata that cannot be read is ignored; verification: `DocsLoadingTests` pass.

## 3. Texts

- [x] 3.1 README.md, README_zh-TW.md, the help text and CHANGELOG.md say so; verification: content review against the tests.
