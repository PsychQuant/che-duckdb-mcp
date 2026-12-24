import Foundation
import Testing
@testable import CheDuckDBMCP

/// Reads that must keep working. `@` in the texts stands for the temporary folder of the test.
struct ReadStatementTests {
    // spectra-scenario: read-only-queries / Statements that read / files
    @Test(arguments: [
        "SELECT * FROM '@/rows.csv'", "SELECT * FROM read_csv('@/rows.csv') ORDER BY a LIMIT 3",
        "SELECT * FROM read_csv('@/*.csv', union_by_name = true)", "FROM '@/rows.parquet'",
        "SELECT * FROM read_parquet(['@/rows.parquet'])",
        "SELECT t.* FROM t JOIN '@/rows.parquet' p USING (a)",
    ], [false, true])
    func `Files are read`(sql: String, readOnly: Bool) async throws {
        let db = try await TemporaryDatabase()
        let setup = try await db.connect()
        _ = try await setup.execute("COPY t TO '\(db.file("rows.parquet"))' (FORMAT parquet)")
        await setup.disconnect()
        let manager = try await db.connect(readOnly: readOnly)
        let result = try await manager.query(sql.replacingOccurrences(of: "@", with: db.folder.path))
        #expect(result.columns == ["a", "b"])
        #expect(result.rows.sorted { $0[0]! < $1[0]! } == [["1", "x"], ["2", "y"], ["3", "z"]])
    }

    // spectra-scenario: read-only-queries / Statements that read / other statements that read
    @Test(arguments: [
        ("WITH w AS (SELECT * FROM t) SELECT * FROM w", 3), ("WITH w AS MATERIALIZED (FROM t) FROM w", 3),
        ("FROM t", 3), ("TABLE t", 3), ("(SELECT * FROM t)", 3), ("VALUES (1), (2)", 2), ("SELECT 1 UNION SELECT 2", 2),
        ("SHOW TABLES", 1), ("SHOW ALL TABLES", 1), ("DESCRIBE t", 2), ("DESCRIBE SELECT * FROM t", 2), ("SUMMARIZE t", 2),
        ("PIVOT t ON b IN ('x', 'y') USING sum(a)", 1),
        ("EXPLAIN SELECT * FROM t", 1), ("EXPLAIN ANALYZE SELECT * FROM t", 1), ("explain (format json) FROM t;", 1),
        ("EXPLAIN (ANALYZE, FORMAT JSON) SELECT * FROM t", 1), ("-- why\nEXPLAIN /* and */ SELECT * FROM t", 1),
        ("EXPLAIN ANALYSE SELECT * FROM t", 1), ("EXPLAIN (ANALYSE, FORMAT 'json') SELECT * FROM t", 1), ("EXPLAIN (SELECT * FROM t)", 1), ("EXPLAIN (SELECT 1) UNION (SELECT 2)", 1),
        ("PRAGMA table_info('t')", 2), ("PRAGMA table_info(t);", 2), ("PRAGMA table_info('t'); -- (why)", 2), ("PRAGMA /* c */ version /* c */", 1), ("PRAGMA show_tables", 1), ("PRAGMA database_size", 1),
        ("PRAGMA version", 1), ("PRAGMA database_list", 1), ("PRAGMA show('t')", 2),
        ("PRAGMA show_databases", 1), ("PRAGMA show_tables_expanded", 1), ("PRAGMA platform", 1), ("PRAGMA user_agent", 1),
        ("PRAGMA metadata_info", 1), ("PRAGMA collations", 1),
        ("SELECT * FROM t;", 3), ("SELECT * FROM t; -- limit", 3), ("SELECT * FROM t -- limit", 3), ("/* a */ SELECT * FROM t ; ", 3),
        ("SELECT * FROM query_table('t')", 3), ("SELECT * FROM range(3)", 3), ("SELECT * FROM t, LATERAL (SELECT a + 1)", 3),
        ("SELECT 'DROP TABLE t; COPY t TO x' AS text", 1), ("SELECT 'enable_logging()' AS text", 1),
        ("SELECT a AS query, a AS checkpoint FROM t", 3), ("SELECT \(Array(repeating: "a", count: 100).joined(separator: " + ")) FROM t", 3),
        ("\(Array(repeating: "SELECT 1", count: 100).joined(separator: " UNION ALL "))", 100),
    ] as [(String, Int)])
    func `Statements that read return rows`(sql: String, atLeast: Int) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        let result = try await manager.query(sql)
        #expect(result.rowCount >= atLeast)
        #expect(!result.columns.isEmpty)
    }

    // spectra-scenario: read-only-queries / Statements that read / what db_describe describes
    @Test func `db_describe describes tables, files and queries`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        for table in ["t", "main.t", "\"t\"", "test.main.t", "t;", "t -- c"] {
            #expect(try await manager.describeTable(table).map { "\($0.name) \($0.type)" } == ["a INTEGER", "b VARCHAR"])
        }
        #expect(try await manager.describeTable("'\(db.file("rows.csv"))'").map { "\($0.name) \($0.type)" } == ["a BIGINT", "b VARCHAR"])
        for query in ["SELECT * FROM t", "SELECT * FROM t;", "SELECT * FROM t -- c", "SELECT * FROM t; -- c", "FROM t; /* c */", "FROM t", "WITH w AS (FROM t) FROM w"] {
            #expect(try await manager.describeQuery(query).map { "\($0.name) \($0.type)" } == ["a INTEGER", "b VARCHAR"])
        }
    }

    @Test func `An error in the SQL is reported as DuckDB words it`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        for (sql, words) in [("SELECT * FROM nothing", "nothing does not exist"), ("SELEC 1", "syntax error"), ("", "No statement"), ("-- nothing", "No statement"), ("SELECT error('boom')", "boom")] {
            let error = await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql) }
            guard case .queryFailed(let reason) = try #require(error) else {
                Issue.record("expected queryFailed for \(sql), got \(String(describing: error))")
                continue
            }
            #expect(reason.contains(words))
        }
        #expect(try await manager.rowsInT() == "3")
        #expect(try await manager.execute("INSERT INTO t VALUES (4, 'w')") >= 0)
    }

    // spectra-scenario: read-only-queries / Statements that read / names that only look like functions
    @Test func `A name or a text that only looks like a function with side effects is read`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE MACRO b() AS (SELECT count(*) FROM enable_logging())",
            "CREATE VIEW help AS SELECT 'call checkpoint() weekly, or run query(1)' AS b, 'b' AS checkpoint",
            "CREATE VIEW numbered AS SELECT nextval('s') AS id, a FROM t",
        ])
        let manager = try await db.connect()
        for sql in ["SELECT b FROM t", "SELECT a AS b FROM t WHERE b <> 'b'", "FROM help", "SELECT 'b' AS query", "SHOW help"] {
            #expect(try await manager.query(sql).rowCount >= 1)
        }
        for name in ["numbered", "main.Numbered", "test.numbered", "test.main.\"numbered\"; -- c"] {
            #expect(try await manager.describeTable(name).map { "\($0.name) \($0.type)" } == ["id BIGINT", "a INTEGER"])
        }
        await #expect(throws: DatabaseError.self) { _ = try await manager.query("SELECT b()") }
        await #expect(throws: DatabaseError.self) { _ = try await manager.query("SELECT * FROM numbered") }
    }

    @Test func `One view with side effects does not keep the others from being read`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE VIEW v AS SELECT nextval('s') AS n", "CREATE VIEW \"query log\" AS SELECT a AS query, b AS nextval FROM t",
        ])
        let manager = try await db.connect()
        for sql in ["SELECT query, nextval FROM \"query log\"", "SELECT v.a FROM t AS v", "SELECT * FROM query_table('main.T')", "PRAGMA table_info('t')", "PRAGMA show(t)", "SELECT * FROM pragma_table_info('query log')", "SELECT * FROM information_schema.tables", "SELECT * FROM duckdb_columns", "SHOW TABLES"] {
            #expect(try await manager.query(sql).rowCount >= 1)
        }
        #expect(try await manager.describeTable("\"query log\"").map(\.name) == ["query", "nextval"])
    }

    @Test func `Temporary tables and settings of the session are visible`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        _ = try await manager.execute("CREATE TEMP TABLE scratch AS SELECT 7 AS n")
        _ = try await manager.execute("SET VARIABLE n = 8")
        #expect(try await manager.scalar("SELECT n FROM scratch") == "7")
        #expect(try await manager.scalar("SELECT getvariable('n')") == "8")
    }

    // spectra-scenario: read-only-queries / One statement that changes something / tables for rejected lines
    /// `store_rejects` keeps the rejected lines in temporary tables, which would hide a table of the same name.
    @Test func `Tables for rejected CSV lines are not kept`() async throws {
        let db = try await TemporaryDatabase()
        try "a\n1\nbad\n3\n".write(toFile: db.file("bad.csv"), atomically: true, encoding: .utf8)
        let manager = try await db.connect()
        let call = "read_csv('\(db.file("bad.csv"))', columns = {'a': 'INTEGER'}, header = true, store_rejects = true, rejects_table = 't')"
        _ = try await manager.execute("CREATE VIEW errors AS SELECT * FROM \(call)")
        for sql in ["SELECT * FROM \(call)", "SELECT * FROM errors"] {
            #expect(try await manager.query(sql).rowCount == 2)
            #expect(try await manager.rowsInT() == "3")
        }
        // A transaction of the user is not rolled back, so the call is refused there.
        _ = try await manager.execute("BEGIN")
        for sql in ["SELECT * FROM \(call)", "SELECT * FROM \(call.replacingOccurrences(of: " = true", with: " := true"))", "SELECT * FROM errors"] {
            await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(try await manager.rowsInT() == "3")
        _ = try await manager.execute("ROLLBACK")
        _ = try await manager.execute("SELECT * FROM \(call.replacingOccurrences(of: "'t'", with: "'rejected'"))")
        #expect(try await manager.scalar("SELECT count(*) FROM rejected") == "1")
    }

    // spectra-scenario: read-only-queries / A transaction the user opened / reading before the commit
    @Test func `An open transaction is read, not changed, and stays open`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        _ = try await manager.execute("BEGIN")
        _ = try await manager.execute("INSERT INTO t VALUES (4, 'w')")
        #expect(try await manager.rowsInT() == "4")
        for sql in [
            "WITH w AS (INSERT INTO t VALUES (5, 'v') RETURNING a) SELECT * FROM w",
            "WITH w AS (DELETE FROM t RETURNING a) SELECT * FROM w",
            "WITH w AS (UPDATE t SET a = 0 RETURNING a) SELECT * FROM w",
            "SELECT * FROM enable_logging()", "COPY t TO '\(db.file("leak.csv"))'",
        ] {
            await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(!db.exists("leak.csv"))
        #expect(try await manager.describeTable("t").count == 2)
        #expect(try await manager.rowsInT() == "4")
        _ = try await manager.execute("ROLLBACK")
        #expect(try await manager.rowsInT() == "3")
    }

    @Test func `In an open transaction a sequence is not moved`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE VIEW v AS SELECT nextval('s') AS n",
            "CREATE TABLE g (a INTEGER, n BIGINT GENERATED ALWAYS AS (nextval('s')))", "INSERT INTO g VALUES (1)",
            "CREATE TABLE d (a INTEGER DEFAULT nextval('s'), b INTEGER GENERATED ALWAYS AS (a + 1), c INTEGER DEFAULT nextval('s'))",
        ])
        let manager = try await db.connect()
        let before = try await manager.scalar("SELECT last_value FROM duckdb_sequences()")
        _ = try await manager.execute("BEGIN")
        for sql in ["SELECT nextval('s')", "SELECT * FROM v", "SELECT * FROM g", "SELECT a.n FROM (FROM v) a"] {
            await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(try await manager.query("SELECT * FROM d").columns == ["a", "b", "c"])
        #expect(try await manager.describeTable("v").map(\.name) == ["n"])
        #expect(try await manager.rowsInT() == "3")
        _ = try await manager.execute("COMMIT")
        #expect(try await manager.scalar("SELECT last_value FROM duckdb_sequences()") == before)
    }
}
