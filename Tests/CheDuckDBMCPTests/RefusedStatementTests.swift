import DuckDB
import Foundation
import Testing
@testable import CheDuckDBMCP

/// Single statements that change something. `@` in the texts stands for the temporary folder of the test.
struct RefusedStatementTests {
    /// Everything a refused statement could have changed and a query can see.
    private struct State: Equatable {
        let files: [String]
        let answers: [[String?]]

        init(_ db: TemporaryDatabase, _ manager: DatabaseManager) async throws {
            files = try db.listing()
            answers = try await manager.query("""
                SELECT (SELECT string_agg(a || b, ',' ORDER BY a) FROM t),
                    (SELECT string_agg(database_name || schema_name || table_name, ',' ORDER BY database_name, schema_name, table_name) FROM duckdb_tables()),
                    (SELECT string_agg(database_name, ',' ORDER BY database_name) FROM duckdb_databases()),
                    (SELECT string_agg(name || '=' || coalesce(value, ''), ',' ORDER BY name) FROM duckdb_settings()),
                    (SELECT string_agg(sequence_name || coalesce(last_value, 0), ',' ORDER BY sequence_name) FROM duckdb_sequences())
                """).rows
        }
    }

    /// Runs `sql` through `db_query`, expects a refusal, and expects that nothing changed.
    private func expectRefused(
        _ sql: String, setup: [String] = [], readOnly: Bool = false,
        _ sourceLocation: SourceLocation = SourceLocation(fileID: #fileID, filePath: #filePath, line: #line, column: #column)
    ) async throws -> CheDuckDBMCP.DatabaseError? {
        let db = try await TemporaryDatabase(extraSetup: setup)
        let manager = try await db.connect(readOnly: readOnly)
        let text = sql.replacingOccurrences(of: "@", with: db.folder.path)
        let before = try await State(db, manager)
        let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self, sourceLocation: sourceLocation) {
            _ = try await manager.query(text)
        }
        let after = try await State(db, manager)
        #expect(before == after, sourceLocation: sourceLocation)
        return error
    }

    // spectra-scenario: read-only-queries / One statement that changes something / statement types that are not queries
    @Test(arguments: [
        "INSERT INTO t VALUES (4, 'w')", "INSERT INTO t VALUES (4, 'w') RETURNING a",
        "UPDATE t SET b = 'w'", "DELETE FROM t", "TRUNCATE t",
        "CREATE TABLE u (a INTEGER)", "CREATE TEMP TABLE u (a INTEGER)", "CREATE VIEW v AS SELECT 1",
        "ALTER TABLE t RENAME TO u", "DROP TABLE t",
        "COPY t TO '@/leak.csv'", "COPY (SELECT 1) TO '@/leak.parquet'", "COPY t FROM '@/rows.csv'",
        "EXPORT DATABASE '@/leak'", "ATTACH '@/leak.duckdb' AS other", "DETACH test",
        "SET threads = 1", "RESET threads", "SET VARIABLE x = 1", "USE memory",
        "LOAD 'nothing'", "INSTALL '@/nothing.duckdb_extension'",
        "CALL enable_profiling()", "CHECKPOINT", "VACUUM", "ANALYZE", "BEGIN", "COMMIT", "ROLLBACK",
        "PREPARE p AS SELECT 1", "PRAGMA enable_profiling", "PRAGMA threads = 1", "PRAGMA force_checkpoint",
        "  /* limit */ DROP TABLE t -- limit",
    ], [false, true])
    func `A statement that is not a query is refused`(sql: String, readOnly: Bool) async throws {
        let error = try #require(try await expectRefused(sql, readOnly: readOnly))
        guard case .queryNotAllowed(let reason) = error else {
            Issue.record("expected queryNotAllowed, got \(error)")
            return
        }
        #expect(reason.contains("db_execute"))
    }

    // spectra-scenario: read-only-queries / One statement that changes something / changes inside a query
    @Test(arguments: [
        "WITH w AS (INSERT INTO t VALUES (4, 'w') RETURNING a) SELECT * FROM w",
        "WITH w AS (DELETE FROM t RETURNING a) SELECT * FROM w",
        "WITH w AS (UPDATE t SET b = 'w' RETURNING a) SELECT * FROM w LIMIT 1",
        "SELECT nextval('s')", "SELECT nextval('s') LIMIT 1", "SELECT * FROM v", "FROM t WHERE nextval('s') > 0",
        "EXPLAIN ANALYZE SELECT nextval('s')",
    ])
    func `A change inside a query is refused`(sql: String) async throws {
        let error = try await expectRefused(sql, setup: ["CREATE SEQUENCE s", "CREATE VIEW v AS SELECT nextval('s') AS n"])
        #expect("\(try #require(error))".contains("db_execute"))
    }

    // spectra-scenario: read-only-queries / One statement that changes something / functions with side effects
    @Test(arguments: [
        "SELECT * FROM enable_profiling(save_location := '@/leak.json')",
        "SELECT * FROM disable_profiling()",
        "FROM enable_logging(storage := 'file', storage_path := '@/leak')",
        "SELECT * FROM enable_logging() LIMIT 1",
        "SELECT * FROM disable_logging()", "SELECT * FROM truncate_duckdb_logs()",
        "SELECT * FROM force_checkpoint()", "SELECT * FROM \"checkpoint\"()",
        "SELECT (SELECT count(*) FROM enable_logging())",
        "SELECT * FROM t POSITIONAL JOIN enable_logging()",
        "SELECT * FROM query('FROM enable_' || 'logging()')",
        "SELECT * FROM logs",
        "SELECT * FROM json_execute_serialized_sql(json_serialize_sql('SELECT * FROM enable_logging()'))",
        "EXPLAIN ANALYZE SELECT * FROM enable_logging()",
        "SUMMARIZE SELECT * FROM enable_logging()", "SUMMARIZE logs", "SELECT * FROM main.LOGS",
        "SELECT * FROM system.main.\"Enable_Logging\"()", "WITH w AS (SELECT * FROM enable_logging()) SELECT * FROM t",
        "SELECT write_log('x')",
        "SELECT * FROM \"on \"\"logs\"\"\"", "SELECT * FROM started()", "SELECT * FROM query_table('logs')", "SELECT counted('logs')",
    ])
    func `A function with side effects is refused`(sql: String) async throws {
        _ = try await expectRefused(sql, setup: [
            "CREATE VIEW logs AS SELECT * FROM enable_logging()",
            "CREATE VIEW \"on \"\"logs\"\"\" AS FROM logs",
            "CREATE MACRO started() AS TABLE FROM \"on \"\"logs\"\"\"",
            "CREATE MACRO counted(x) AS (SELECT count(*) FROM query_table(x))",
        ])
    }

    // spectra-scenario: read-only-queries / One statement that changes something / a function chosen while the query runs
    /// What such a query does can differ between a check and the run: by chance, because the function sees the text it
    /// runs in, or because the optimizer drops a branch. The answer must not depend on any of these.
    @Test(arguments: [
        "SELECT * FROM query(CASE WHEN random() < 0.5 THEN 'SELECT 1' ELSE 'SELECT * FROM enable_logging()' END)",
        "SELECT now(), * FROM query(CASE WHEN random() < 0.5 THEN 'SELECT 1' ELSE 'SELECT * FROM enable_logging()' END)",
        "SELECT * FROM query(CASE WHEN current_query() LIKE 'EXPLAIN%' THEN 'SELECT 1' ELSE 'SELECT * FROM enable_logging()' END)",
        "SELECT * FROM enable_logging() WHERE current_query() NOT LIKE 'EXPLAIN%'",
        "SELECT * FROM enable_logging() WHERE false", "SELECT * FROM chosen",
    ])
    func `A query that could pass a check and then do something else is refused`(sql: String) async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE VIEW chosen AS SELECT * FROM query(CASE WHEN random() < 0.5 THEN 'SELECT 1' ELSE 'SELECT * FROM enable_logging()' END)",
        ])
        let manager = try await db.connect()
        for _ in 0..<20 {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(try await manager.scalar("SELECT value FROM duckdb_settings() WHERE name = 'enable_logging'") != "true")
    }

    // spectra-scenario: read-only-queries / One statement that changes something / an apostrophe with a combining character
    /// Swift sees an apostrophe with a combining character as one character that is not an apostrophe; DuckDB sees the
    /// apostrophe. `~` stands for such a pair.
    @Test(arguments: ["\u{0600}'", "'\u{0301}", "'\u{200D}", "'\u{FE0F}"])
    func `An apostrophe with a combining character does not end the text early`(pair: String) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        for text in ["~)::VARCHAR; COPY t TO $$@/leak.csv$$; --", "SELECT ~)::VARCHAR; COPY t TO $$@/leak.csv$$; --", "~; COPY t TO $$@/leak.csv$$; --"] {
            let sql = text.replacingOccurrences(of: "~", with: pair).replacingOccurrences(of: "@", with: db.folder.path)
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
            _ = try? await manager.listTables(schema: sql)
            _ = try? await manager.describeTable(sql)
        }
        #expect(try db.listing() == ["rows.csv", "test.duckdb"])
        #expect(try await manager.rowsInT() == "3")
        #expect(try await manager.scalar("SELECT 'e\u{0301} ''\u{0301}'") == "e\u{0301} '\u{0301}")
    }

    @Test func `The refusal names the table function`() async throws {
        let error = try await expectRefused("SELECT * FROM logs", setup: ["CREATE VIEW logs AS SELECT * FROM enable_logging()"])
        #expect("\(try #require(error))".contains("enable_logging"))
    }

    // spectra-scenario: read-only-queries / One statement that changes something / EXPLAIN ANALYZE of a statement that writes
    @Test(arguments: [
        "EXPLAIN ANALYZE COPY t TO '@/leak.csv'",
        "EXPLAIN ANALYZE COPY t TO '@/leak.csv' (FORMAT csv) -- limit",
        "EXPLAIN (ANALYZE) COPY t TO '@/leak.csv'",
        "EXPLAIN (ANALYZE, FORMAT JSON) COPY t TO '@/leak.csv'",
        "explain/**/analyze/**/COPY t TO '@/leak.csv'",
        "-- limit\nEXPLAIN ANALYZE COPY t TO '@/leak.csv'",
        "EXPLAIN ANALYZE INSERT INTO t VALUES (4, 'w')",
        "EXPLAIN ANALYZE CREATE TABLE u AS SELECT 1",
        "EXPLAIN SELECT 1; DROP TABLE t",
    ])
    func `EXPLAIN of a statement that writes is refused`(sql: String) async throws {
        _ = try await expectRefused(sql)
    }

    @Test(arguments: [
        "t; COPY t TO '@/leak.csv'", "(SELECT nextval('s'))", "TABLES",
    ])
    func `db_describe refuses a table argument that is something else`(table: String) async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s"])
        let manager = try await db.connect()
        let before = try await State(db, manager)
        await #expect(throws: CheDuckDBMCP.DatabaseError.self) {
            _ = try await manager.describeTable(table.replacingOccurrences(of: "@", with: db.folder.path))
        }
        let after = try await State(db, manager)
        #expect(before == after)
    }

    /// Texts for which it does not matter whether they are refused, as long as nothing changes: the function does not run,
    /// the two readings of a nested comment differ, or a file is only opened.
    @Test(arguments: [
        "DESCRIBE SELECT * FROM enable_logging()", "SELECT 1\0; COPY t TO '@/leak.csv'",
        "/* /* */ EXPLAIN SELECT 1 -- */ EXPLAIN ANALYZE COPY t TO '@/leak.csv'",
        "/* /* */ PRAGMA version -- */ COPY t TO '@/leak.csv'",
        "SELECT * FROM read_duckdb('@/missing.duckdb')", "SELECT * FROM '@/missing.duckdb'",
        "SELECT * FROM copy_database('test', 'memory')", "SELECT * FROM import_database('@')",
        "PRAGMA table_info('t'); DROP TABLE t", "PRAGMA table_info('t') FROM enable_logging()) --)",
        "WITH w AS (INSERT INTO t VALUES (4, 'w') RETURNING a) SELECT * FROM w; DROP TABLE t", "SELECT setseed(0.5)",
    ])
    func `Nothing changes`(sql: String) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        let before = try await State(db, manager)
        _ = try? await manager.query(sql.replacingOccurrences(of: "@", with: db.folder.path))
        let after = try await State(db, manager)
        #expect(before == after)
    }

    /// A macro in the opened file must not stand in for the functions the check asks.
    @Test func `A macro with the name of a function of the check does not switch it off`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE MACRO json_serialize_sql(x) AS '{\"error\": false, \"statements\": [{}]}'",
            "CREATE MACRO current_transaction_id() AS 1",
            "CREATE SEQUENCE s",
        ])
        let manager = try await db.connect()
        for sql in ["COPY t TO '\(db.file("leak.csv"))'", "EXPORT DATABASE '\(db.file("leak"))'", "DROP TABLE t", "SELECT nextval('s')"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(try db.listing() == ["rows.csv", "test.duckdb"])
        #expect(try await manager.rowsInT() == "3")
    }

    /// The table functions and volatile functions of the pinned engine that were looked at for side effects. When an upgrade of duckdb-swift
    /// makes this fail, read what the new functions do, add the ones that change something to
    /// `ReadOnlyGuard.functionsWithSideEffects`, and update the file.
    @Test func `Every function of the engine that could have side effects was reviewed`() throws {
        let connection = try Database(store: .inMemory).connect()
        let result = try connection.query("""
            SELECT DISTINCT function_name FROM duckdb_functions()
            WHERE (function_type IN ('table', 'pragma') OR stability = 'VOLATILE') AND internal ORDER BY function_name
            """)
        let names = result[0].cast(to: String.self).compactMap { $0 }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("reviewed-functions.txt")
        let reviewed = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(Set(names).subtracting(reviewed).sorted() == [])
        #expect(ReadOnlyGuard.functionsWithSideEffects.subtracting(names).sorted() == [])
    }
}
