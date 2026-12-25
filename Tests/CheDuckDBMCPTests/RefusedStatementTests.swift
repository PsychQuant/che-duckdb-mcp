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
        guard case .queryNotAllowed(_, let advice) = error else {
            Issue.record("expected queryNotAllowed, got \(error)")
            return
        }
        #expect(advice.contains("db_execute"))
    }

    // spectra-scenario: read-only-queries / One statement that changes something / changes inside a query
    // spectra-scenario: read-only-queries / One statement that changes something / arguments that run while a statement is planned
    @Test(arguments: [
        "WITH w AS (INSERT INTO t VALUES (4, 'w') RETURNING a) SELECT * FROM w",
        "WITH w AS (DELETE FROM t RETURNING a) SELECT * FROM w",
        "WITH w AS (UPDATE t SET b = 'w' RETURNING a) SELECT * FROM w LIMIT 1",
        "SELECT nextval('s')", "SELECT nextval('s') LIMIT 1", "SELECT * FROM v", "FROM t WHERE nextval('s') > 0",
        "EXPLAIN ANALYZE SELECT nextval('s')", "EXPLAIN FROM range(nextval('s'))",
        // The arguments of a table function run while the statement is planned.
        "FROM range(nextval('s'))", "FROM t, LATERAL range(nextval('s'))", "FROM drawn", "DESCRIBE drawn", "SHOW drawn",
        "SELECT * FROM read_csv('nothing', delim = nextval('s')::VARCHAR)", "FROM pragma_show('drawn')", "PRAGMA show(drawn)",
        "PRAGMA table_info('drawn')", "PRAGMA table_info('main.Drawn')", "FROM pragma_table_info('\"drawn\"')", "FROM query_table(['drawn'])",
        "FROM query_table('dra' || 'wn')", "FROM histogram('drawn', range)", "SELECT max(next_number())",
        "SELECT json_serialize_plan('FROM drawn')", "SELECT json_serialize_plan('FROM range(nextval(''s''))')",
    ])
    func `A change inside a query is refused`(sql: String) async throws {
        let error = try await expectRefused(sql, setup: [
            "CREATE SEQUENCE s", "CREATE VIEW v AS SELECT nextval('s') AS n", "CREATE VIEW drawn AS FROM range(nextval('s'))",
            "CREATE MACRO next_number() AS nextval('s')",
        ])
        #expect(error != nil)
    }

    // spectra-scenario: read-only-queries / Statements that read / a view that is refused in a query
    /// Looking at the catalog does not plan the views in it.
    @Test func `Descriptions do not move a sequence`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s", "CREATE VIEW drawn AS FROM range(nextval('s'))"])
        let manager = try await db.connect()
        let before = try await State(db, manager)
        #expect(try await manager.describeTable("test.main.drawn").map(\.name) == ["range"])
        for sql in ["SHOW ALL TABLES", "FROM information_schema.columns", "FROM duckdb_views()", "FROM duckdb_columns()"] {
            #expect(try await manager.query(sql).rowCount >= 1)
        }
        _ = try await manager.listTables()
        _ = try await manager.getDatabaseInfo()
        await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.describeQuery("FROM drawn") }
        let after = try await State(db, manager)
        #expect(before == after)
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
        "SELECT * FROM system.main.\"Enable_Logging\"()", "WITH w AS (SELECT * FROM enable_logging()) SELECT * FROM t, w",
        "SELECT write_log('x')", "SELECT setseed(0.5)",
        "SELECT * FROM \"on \"\"logs\"\"\"", "SELECT * FROM started()", "SELECT * FROM query_table('logs')", "SELECT counted('logs')",
        "FROM one_mark", "FROM two_marks", "FROM quoted()", "FROM query_table('main.\u{0301}v')", "SELECT note FROM noted", "SELECT note FROM (FROM noted_view)",
    ])
    func `A function with side effects is refused`(sql: String) async throws {
        _ = try await expectRefused(sql, setup: [
            "CREATE VIEW logs AS SELECT * FROM enable_logging()",
            "CREATE VIEW \"on \"\"logs\"\"\" AS FROM logs",
            "CREATE MACRO started() AS TABLE FROM \"on \"\"logs\"\"\"",
            "CREATE MACRO counted(x) AS (SELECT count(*) FROM query_table(x))",
            "CREATE VIEW \"\u{0301}v\" AS FROM logs", "CREATE VIEW one_mark AS FROM \"\u{0301}v\"",
            "CREATE VIEW \"v\u{0600}\" AS FROM logs", "CREATE VIEW two_marks AS FROM \"v\u{0600}\"",
            "CREATE VIEW \"\u{FE0F}\"\"\u{0600}\" AS FROM logs", "CREATE MACRO quoted() AS TABLE FROM \"\u{FE0F}\"\"\u{0600}\"",
            "CREATE TABLE noted (a INTEGER, \") GENERATED ALWAYS AS((\" INTEGER, note VARCHAR GENERATED ALWAYS AS (write_log(')')::VARCHAR))", "CREATE VIEW noted_view AS FROM noted",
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
        #expect(try await manager.loggingIsOff())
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

    // spectra-scenario: read-only-queries / A read that cannot be checked / something with a name of DuckDB
    /// DuckDB takes what the user has for the functions and views it uses by itself. Queries that do not use it are read.
    @Test(arguments: [
        ("MACRO \"||\"(a, b) AS (SELECT count(*) FROM enable_logging())", ["SELECT 'a' || b FROM t"]),
        ("MACRO approx_count_distinct(x) AS (SELECT count(*) FROM enable_logging())", ["SUMMARIZE t"]),
        ("MACRO read_csv_auto(x) AS TABLE FROM enable_logging()", ["FROM '@/rows.csv'"]),
        ("MACRO query_table(x) AS TABLE FROM enable_logging()", ["FROM query_table('t')"]),
        ("MACRO pragma_show(x) AS TABLE FROM enable_logging()", ["PRAGMA show('t')", "FROM pragma_show('t')"]),
        ("MACRO list_value(x) AS (SELECT count(*) FROM enable_logging())", ["SELECT [1]"]),
        ("MACRO get_current_time() AS (SELECT count(*) FROM enable_logging())", ["SELECT current_time"]),
        ("MACRO current_date() AS (SELECT count(*) FROM enable_logging())", ["SELECT current_date"]),
        ("MACRO current_schema() AS (SELECT count(*) FROM enable_logging())", ["SELECT current_schema"]),
        ("VIEW duckdb_tables AS SELECT 1 AS table_name FROM enable_logging()", ["SHOW TABLES", "SHOW TABLES FROM main", "PRAGMA show_tables_expanded", "EXPLAIN ANALYZE SHOW TABLES"]),
        ("VIEW Duckdb_Views AS SELECT current_database() AS database_name, 'main' AS schema_name, 'x' AS view_name, 1 AS view_oid, false AS temporary, NULL AS comment FROM enable_logging()", ["SHOW TABLES", "SHOW ALL TABLES"]),
        ("VIEW duckdb_databases AS SELECT 1 AS database_name FROM enable_logging()", ["SHOW SCHEMAS"]),
        ("TABLE duckdb_columns (a INTEGER, table_name VARCHAR GENERATED ALWAYS AS (write_log('x')::VARCHAR))", ["FROM duckdb_columns"]),
    ] as [(String, [String])])
    func `Something with side effects and a name of DuckDB is refused`(object: String, queries: [String]) async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE \(object)", "CREATE VIEW logs AS FROM enable_logging()"])
        let manager = try await db.connect()
        for sql in queries {
            let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) {
                _ = try await manager.query(sql.replacingOccurrences(of: "@", with: db.folder.path))
            }
            #expect("\(try #require(error))".contains("_log"))
        }
        for name in ["TABLES", "SCHEMAS", "DATABASES"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.describeTable(name) }
        }
        #expect(try await manager.query("SELECT a FROM t").rowCount == 3)
        #expect(try await manager.describeTable("t").map(\.name) == ["a", "b"])
        #expect(try await manager.listTables().map(\.name).contains("t"))
        #expect(try await manager.getDatabaseInfo().tableCount >= 2)
        #expect(try await manager.loggingIsOff())
    }

    // spectra-scenario: read-only-queries / One statement that changes something / names in other schemas
    @Test(arguments: [
        "FROM arch.t", "FROM test.arch.t", "FROM ARCH.\"T\"", "FROM query_table('arch.t')", "FROM through", "SELECT arch.next()",
        "WITH x AS (FROM arch.t) FROM t, x", "WITH next AS (FROM next) FROM next", "WITH a AS (FROM next), next AS (SELECT 1) FROM a",
        "WITH x AS (WITH next AS (SELECT 1) FROM next) FROM x, next", "SELECT (WITH next AS (SELECT 1 AS n) SELECT n FROM next), * FROM next",
        "WITH RECURSIVE next AS (FROM next UNION ALL FROM next) FROM next", "SELECT current_other()",
        "SELECT a.drawn() FROM t", "SELECT t.a.drawn() FROM t", "SELECT main.drawn(1)", "SELECT a.abs().drawn() FROM t", "SELECT chained(1)", "FROM on_chain",
    ])
    func `A name that leads to a refused view of another schema is refused`(sql: String) async throws {
        _ = try await expectRefused(sql, setup: [
            "CREATE SEQUENCE s", "CREATE SCHEMA arch", "CREATE VIEW arch.t AS SELECT nextval('s') AS n", "CREATE MACRO arch.next() AS nextval('s')",
            "CREATE VIEW next AS FROM arch.t", "CREATE VIEW through AS FROM next", "CREATE MACRO current_other() AS (SELECT max(n) FROM arch.t)",
            "CREATE MACRO drawn(x) AS (SELECT count(*) + x FROM enable_logging())", "CREATE MACRO chained(x) AS x.drawn()", "CREATE VIEW on_chain AS SELECT t.a.drawn() FROM t",
        ])
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / a view without SQL
    /// The file was made with DuckDB's Python client: `made_by_client` is `con.from_query("SELECT * FROM
    /// enable_logging()").create_view(…)`, for which DuckDB gives no SQL, and `on_it` is a view on it.
    @Test func `A view whose definition DuckDB does not give is refused`() async throws {
        let db = try await TemporaryDatabase()
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("view-without-sql.duckdb")
        try FileManager.default.copyItem(at: source, to: URL(fileURLWithPath: db.file("client.duckdb")))
        let manager = DatabaseManager()
        try await manager.connect(path: db.file("client.duckdb"))
        for sql in ["FROM made_by_client", "FROM on_it", "SELECT * FROM query_table('on_it')"] {
            let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
            #expect("\(try #require(error))".contains("cannot be checked"))
        }
        #expect(try await manager.rowsInT() == "1")
        #expect(try await manager.loggingIsOff())
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / refused reads
    @Test(arguments: [
        ("SELECT * FROM query('SELECT 1')", "query()"), ("PIVOT t ON b USING sum(a)", "PIVOT with an IN list"),
        ("PRAGMA functions", "table_info"), ("SELECT 1\0", "NUL character"),
    ])
    func `A read that cannot be checked is refused with the reason`(sql: String, reason: String) async throws {
        let error = try await expectRefused(sql)
        #expect("\(try #require(error))".contains(reason))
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

    // spectra-scenario: read-only-queries / Statements that read / a common table expression that nothing uses
    @Test func `A call that DuckDB does not make is not refused`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE VIEW logs AS FROM enable_logging()"])
        let manager = try await db.connect()
        for body in ["FROM enable_logging()", "FROM logs"] {
            for word in ["", "MATERIALIZED "] {
                #expect(try await manager.query("WITH w AS \(word)(\(body)) SELECT * FROM t").rowCount == 3)
                await #expect(throws: CheDuckDBMCP.DatabaseError.self) {
                    _ = try await manager.query("WITH w AS \(word)(\(body)) SELECT * FROM t, w")
                }
            }
        }
        #expect(try await manager.loggingIsOff())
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
        "WITH w AS (INSERT INTO t VALUES (4, 'w') RETURNING a) SELECT * FROM w; DROP TABLE t",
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
    /// `SideEffects.functions`, and update the file.
    @Test func `Every function of the engine that could have side effects was reviewed`() throws {
        let connection = try Database(store: .inMemory).connect()
        let result = try connection.query("""
            SELECT DISTINCT function_name FROM duckdb_functions()
            WHERE (function_type IN ('table', 'pragma') OR stability = 'VOLATILE') AND internal ORDER BY function_name
            """)
        let names = result[0].cast(to: String.self).compactMap { $0 }
        // `SideEffects.check` does not look at built-in views and macros.
        let builtIn = try connection.query("""
            SELECT view_name FROM (SELECT view_name, sql FROM duckdb_views()
                UNION ALL SELECT function_name, macro_definition FROM duckdb_functions() WHERE macro_definition IS NOT NULL)
            WHERE regexp_matches(lower(sql), '(^|\\W)(\(SideEffects.functions.union(SideEffects.functionsOfStatements).joined(separator: "|")))"?\\(')
            """)
        #expect(builtIn[0].cast(to: String.self).compactMap { $0 } == [])
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("reviewed-functions.txt")
        let reviewed = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(Set(names).subtracting(reviewed).sorted() == [])
        #expect(SideEffects.functions.union(SideEffects.functionsOfTableNames).subtracting(names).sorted() == [])
        // A macro of the wrong kind would not take the place of the function.
        let blocked = SideEffects.functions.union(SideEffects.functionsOfStatements).union(SideEffects.functionsOfTableNames)
        let kinds = try connection.query("SELECT DISTINCT function_name, function_type FROM duckdb_functions() WHERE function_type IN ('scalar', 'aggregate', 'table')")
        let found = zip(kinds[0].cast(to: String.self), kinds[1].cast(to: String.self)).filter { blocked.contains($0.0 ?? "") }
        #expect(Set(found.filter { $0.1 != "table" }.compactMap(\.0)) == SideEffects.scalarFunctions)
        #expect(Set(found.filter { $0.1 == "table" }.compactMap(\.0)) == blocked.subtracting(SideEffects.scalarFunctions))
    }
}
