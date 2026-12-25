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
        ("EXPLAIN ANALYSE SELECT * FROM t", 1), ("EXPLAIN (ANALYSE, FORMAT 'json') SELECT * FROM t", 1), ("EXPLAIN (SELECT * FROM t)", 1), ("EXPLAIN /* c */ ANALYZE -- c\nSELECT 1", 1), ("EXPLAIN (/* c */ ANALYZE, FORMAT /* c */ json) SELECT 1", 1),
        ("/* a /* b */ c */ EXPLAIN /* a /* b */ */ SELECT 1", 1), ("/* a /* b */ c */ PRAGMA version", 1), ("PRAGMA -- c\ntable_info(main.\"t\")", 2), ("EXPLAIN (SELECT 1) UNION (SELECT 2)", 1),
        ("PRAGMA table_info('t')", 2), ("PRAGMA table_info(t);", 2), ("PRAGMA table_info('t'); -- (why)", 2), ("PRAGMA /* c */ version /* c */", 1), ("PRAGMA show_tables", 1), ("PRAGMA database_size", 1),
        ("PRAGMA version", 1), ("PRAGMA database_list", 1), ("PRAGMA show('t')", 2),
        ("PRAGMA show_databases", 1), ("PRAGMA show_tables_expanded", 1), ("PRAGMA platform", 1), ("PRAGMA user_agent", 1),
        ("PRAGMA metadata_info", 1), ("PRAGMA collations", 1),
        (";EXPLAIN SELECT 1", 1), (" ; -- c\n; PRAGMA version", 1), ("PRAGMA table_info($$t$$)", 2), ("PRAGMA table_info($q$t$q$); -- c", 2), ("PRAGMA table_info(E'\\x74')", 2),
        ("PRAGMA \"version\"", 1), ("PRAGMA \"Version\";", 1), ("PRAGMA table_info='t'", 2), ("PRAGMA table_info = t; -- c", 2), ("PRAGMA \"table_info\"=main.\"t\"", 2),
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
        let error = await #expect(throws: DatabaseError.self) { _ = try await manager.query("SELECT nothing") }
        #expect("\(try #require(error))".contains("LINE 1: SELECT nothing"))
        #expect(try await manager.rowsInT() == "3")
        #expect(try await manager.execute("INSERT INTO t VALUES (4, 'w')") >= 0)
    }

    /// The tools put text around the query. An error must not name it, and must not hide behind the one that follows it.
    // spectra-scenario: read-only-queries / Statements that read / errors in the words of DuckDB
    @Test(arguments: [
        ("SELECT * FROM '@/missing.csv'", "No files found"), ("FROM read_parquet('@/rows.csv')", "No magic bytes"), ("FROM read_json('@/rows.csv')", "Malformed JSON"), ("SELECT * FROM read_csv('@/rows.csv', columns = {'a': 'INTEGER'})", "CSV Error"),
        ("SELECT CAST(b AS INTEGER) FROM t", "LINE 1: SELECT CAST(b AS INTEGER) FROM t"), ("SELECT\n  CAST(b AS INTEGER) FROM t", "LINE 2:   CAST(b AS INTEGER) FROM t"),
        ("SELECT a,\n nothing FROM t", "LINE 2:  nothing FROM t"),
        ("FROM query_table('nothing')", "nothing does not exist"), ("SELECT * FROM t\nWHERE a = (SELECT nothing)", "LINE 2: WHERE a = (SELECT nothing)"),
        ("PRAGMA version('x')", "does not take an argument"), ("PRAGMA database_size(x)", "does not take an argument"), ("PRAGMA table_info", "pragma_table_info"),
        ("PRAGMA version='x'", "does not take an argument"), ("PRAGMA table_info('nothing')", "nothing does not exist"), ("PRAGMA table_info='nothing'", "nothing does not exist"), ("PRAGMA show('nothing')", "nothing does not exist"),
        ("EXPLAIN SELECT nothing", "\"nothing\" was not found"), ("EXPLAIN ANALYZE\nSELECT CAST(b AS INTEGER) FROM t", "Could not convert string 'x'"),
    ])
    func `An error names what the user wrote`(sql: String, words: String) async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        for _ in 0..<2 {
            let error = await #expect(throws: DatabaseError.self) { _ = try await manager.query(sql.replacingOccurrences(of: "@", with: db.folder.path)) }
            guard case .queryFailed(let reason) = try #require(error) else {
                Issue.record("expected queryFailed, got \(String(describing: error))")
                return
            }
            #expect(reason.contains(words))
            #expect(!reason.contains("aborted") && !reason.contains("SELECT * FROM ("))
            // For a PRAGMA and an EXPLAIN the tools put the statement together, so its lines are not those of the user.
            if sql.hasPrefix("PRAGMA") || sql.hasPrefix("EXPLAIN") { #expect(!reason.contains("LINE ")) }
        }
        #expect(try await manager.rowsInT() == "3")
    }

    /// The names in the text are looked up only once, not once for each part of it.
    @Test func `A long statement is read`() async throws {
        let manager = DatabaseManager()
        try await manager.connect()
        let rows = (0..<10_000).map { "(\($0), 'query')" }.joined(separator: ", ")
        let start = ContinuousClock.now
        #expect(try await manager.scalar("SELECT count(*) FROM (VALUES \(rows))") == "10000")
        // It takes less than a second in a release build. Before, it took 17 seconds there.
        #expect(ContinuousClock.now - start < .seconds(120))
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
        for name in ["test.main.numbered", "Test.main.Numbered", "test.main.\"numbered\"; -- c"] {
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

    // spectra-scenario: read-only-queries / Statements that read / names that something refused has too
    @Test func `Something refused does not stand in the way of others with its name`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE SCHEMA arch", "CREATE VIEW arch.t AS SELECT nextval('s') AS n", "CREATE VIEW ids AS SELECT nextval('s') AS n",
            "CREATE TABLE arch.ids AS SELECT 7 AS n", "CREATE MACRO total(x) AS x + 1", "CREATE MACRO arch.total(x) AS x + nextval('s')",
            "CREATE TABLE marks AS SELECT 1 AS store_rejects, 2 AS rejects_table",
        ])
        let manager = try await db.connect()
        let queries = [
            "SELECT a FROM t", "SELECT a FROM main.t", "SELECT a FROM test.main.t", "SUMMARIZE t", "SELECT n FROM arch.ids", "SELECT total(1)", "SELECT main.total(1)",
            "WITH ids AS (SELECT 1 AS n) SELECT * FROM ids", "WITH ids AS MATERIALIZED (SELECT 1 AS n), x AS (FROM ids) SELECT * FROM x, (FROM ids)",
            "WITH RECURSIVE ids AS (SELECT 1 AS n UNION ALL SELECT n + 1 FROM ids WHERE n < 3) FROM ids", "FROM query_table('main.t')",
            "SELECT store_rejects, rejects_table AS rejects_scan FROM marks",
        ]
        for sql in queries { #expect(try await manager.query(sql).rowCount >= 1) }
        #expect(try await manager.describeQuery("SELECT a FROM t").map(\.name) == ["a"])
        _ = try await manager.execute("BEGIN")
        for sql in queries { #expect(try await manager.query(sql).rowCount >= 1) }
    }

    // spectra-scenario: read-only-queries / Statements that read / a refused view with a short name
    /// Which table or view a short name means depends on the search path, the attached databases and the views of DuckDB. It is
    /// not guessed: the answer is the same each time, and it never shows the columns of something else.
    @Test func `A refused view is described by its whole name only`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE SCHEMA p", "CREATE VIEW drawn AS SELECT nextval('s') AS n", "CREATE VIEW p.drawn AS SELECT nextval('s') AS in_p",
            "CREATE VIEW p.other AS SELECT system.main.nextval('s') AS from_other", "CREATE VIEW logs AS SELECT 1 AS n FROM system.main.enable_logging()",
            "CREATE VIEW p.\"a.b\" AS FROM p.other", "CREATE VIEW p.\"c\"\"d\" AS FROM p.other", "CREATE TABLE g (a INTEGER, n BIGINT GENERATED ALWAYS AS (system.main.nextval('s')))",
        ])
        let manager = try await db.connect()
        // DuckDB takes `other` for the table `other.main.x`.
        _ = try await manager.execute("ATTACH ':memory:' AS other (DEFAULT_TABLE 'x')")
        _ = try await manager.execute("CREATE TABLE other.main.x AS SELECT 1 AS from_default")
        let columns = [
            "test.main.drawn": ["n"], "TEST.P.Drawn": ["in_p"], "test.p.other": ["from_other"], "\"test\".\"main\".\"logs\"": ["n"],
            "test.p.\"a.b\"": ["from_other"], "test.p.\"c\"\"d\"": ["from_other"], "test.main.g": ["a", "n"],
        ]
        let short = ["drawn", "main.drawn", "test.drawn", "p.drawn", "other", "p.other", "test.other", "logs", "main.logs", "p.\"a.b\"", "\"c\"\"d\"", "p.\"c\"\"d\"", "g", "main.g"]
        // DuckDB plans what uses `nextval` without its schema, so it looks for the name first, and on this search path it does not
        // find these. All others are refused.
        let missing: Set = ["drawn", "main.drawn", "p.drawn"]
        for change in ["USE main", "USE test.p", "SET search_path = 'system.information_schema'", "BEGIN"] {
            _ = try await manager.execute(change)
            for (name, expected) in columns {
                #expect(try await manager.describeTable(name).map(\.name) == expected, "\(change); \(name)")
            }
            for name in short {
                let error = await #expect(throws: DatabaseError.self, "\(change); \(name)") { _ = try await manager.describeTable(name) }
                let words = try #require(error?.errorDescription)
                let isMissing = !change.hasPrefix("USE") && missing.contains(name)
                #expect(words.contains("does not exist") == isMissing, "\(change); \(name): \(words)")
                #expect(words.contains("database.schema.name") != isMissing, "\(change); \(name): \(words)")
                #expect(isMissing || words.contains(name.contains("logs") ? "enable_logging()" : "nextval()"), "\(change); \(name): \(words)")
                #expect(isMissing || words.contains("If \(name) is the name of a table or view"), "\(change); \(name): \(words)")
                #expect(!words.contains("common table expression") && !words.contains("db_execute"), "\(change); \(name): \(words)")
            }
        }
        let error = await #expect(throws: DatabaseError.self) { _ = try await manager.describeTable("test.main.logs_") }
        #expect(!"\(try #require(error))".contains("database.schema.name"))
        // No table or view has this name, but its last part is the name of something refused.
        let nowhere = await #expect(throws: DatabaseError.self) { _ = try await manager.describeTable("test.nosuch.logs") }
        let words = try #require(nowhere?.errorDescription)
        #expect(words.contains("enable_logging()") && words.hasSuffix(" There is no table or view test.nosuch.logs."), "\(words)")
        #expect(try await manager.describeTable("test.main.t").map(\.name) == ["a", "b"])
        #expect(try await manager.scalar("SELECT last_value FROM duckdb_sequences() WHERE database_name = 'test'") == nil)
        #expect(try await manager.loggingIsOff())
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / a short name or a file when every statement is refused
    /// A definition with a name of DuckDB makes every statement be refused, and then every short name.
    @Test func `A view with a name of DuckDB is described by its whole name only`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s", "CREATE SCHEMA p", "CREATE VIEW p.columns AS SELECT system.main.nextval('s') AS mine"])
        let manager = try await db.connect()
        for change in ["USE main", "SET search_path = 'system.information_schema'"] {
            _ = try await manager.execute(change)
            // The message has the reason too: a file has no such name, and neither has what does not exist.
            for name in ["columns", "p.columns", "t", "TABLES", "'\(db.file("rows.csv"))'", "nothing", "test.main.nothing"] {
                let error = await #expect(throws: DatabaseError.self) { _ = try await manager.describeTable(name) }
                let words = try #require(error?.errorDescription)
                #expect(words.contains("The definition of columns names nextval() with its schema."), "\(change); \(name): \(words)")
                let isWhole = name == "test.main.nothing"
                #expect(words.contains("If \(name) is the name of a table or view") != isWhole, "\(change); \(name): \(words)")
                #expect(words.contains("database.schema.name") != isWhole, "\(change); \(name): \(words)")
                #expect(words.contains("There is no table or view test.main.nothing.") == isWhole, "\(change); \(name): \(words)")
                #expect(!words.contains("common table expression") && !words.contains("db_execute"), "\(change); \(name): \(words)")
            }
            #expect(try await manager.describeTable("test.p.columns").map(\.name) == ["mine"])
            #expect(try await manager.describeTable("test.main.t").map(\.name) == ["a", "b"])
        }
    }

    /// Next to refused ones, a short name of a table or view that is not refused is enough.
    @Test func `Short names of other tables and views are described`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s", "CREATE SCHEMA p", "CREATE VIEW p.numbered AS SELECT system.main.nextval('s') AS n", "CREATE VIEW fine AS SELECT a FROM t"])
        let manager = try await db.connect()
        for (name, columns) in [("t", ["a", "b"]), ("main.t", ["a", "b"]), ("test.t", ["a", "b"]), ("fine", ["a"]), ("test.main.fine", ["a"])] {
            #expect(try await manager.describeTable(name).map(\.name) == columns, "\(name)")
        }
    }

    @Test func `An error of db_describe does not show the statement of the tool`() async throws {
        let db = try await TemporaryDatabase()
        let manager = try await db.connect()
        let error = await #expect(throws: DatabaseError.self) { _ = try await manager.describeTable("nothing") }
        let words = "\(try #require(error))"
        #expect(words.contains("nothing does not exist") && !words.contains("DESCRIBE"))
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
        // A transaction of the user is not rolled back, but nothing is left in it either.
        let left = "SELECT 1 FROM duckdb_tables() WHERE temporary UNION ALL SELECT 1 FROM duckdb_types() WHERE type_name = 'CSV_ERROR_TYPE'"
        for begin in ["BEGIN", "BEGIN TRANSACTION READ ONLY"] {
            _ = try await manager.execute(begin)
            for sql in ["SELECT * FROM \(call)", "SELECT * FROM errors", "FROM query_table('errors')"] {
                #expect(try await manager.query(sql).rowCount == 2)
                #expect(try await manager.execute(left) == 0)
                #expect(try await manager.rowsInT() == "3")
            }
            // Nor when the query fails after DuckDB has made the tables, with an error that leaves the transaction open.
            let other = "FROM read_csv('\(db.file("bad.csv"))', columns = {'a': 'INTEGER'}, header = true, store_rejects = true, rejects_table = 'other')"
            await #expect(throws: DatabaseError.self) { _ = try await manager.query("FROM errors UNION ALL \(other)") }
            #expect(try await manager.execute(left) == 0)
            #expect(try await manager.rowsInT() == "3")
            // This error ends the transaction, and the `ROLLBACK` takes everything back.
            await #expect(throws: DatabaseError.self) { _ = try await manager.query("SELECT error(a::VARCHAR) FROM errors") }
            await #expect(throws: DatabaseError.self) { _ = try await manager.execute(left) }
            _ = try await manager.execute("ROLLBACK")
            #expect(try await manager.execute(left) == 0)
        }
        _ = try await manager.execute("SELECT * FROM \(call.replacingOccurrences(of: "'t'", with: "'rejected'"))")
        #expect(try await manager.scalar("SELECT count(*) FROM rejected") == "1")
    }

    // spectra-scenario: read-only-queries / A transaction the user opened / tables of an earlier call for rejected lines
    @Test func `Rejected lines the user kept stay as they are`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SCHEMA arch", "CREATE TABLE arch.errors AS SELECT 7 AS n"])
        try "a\n1\nbad\n3\n".write(toFile: db.file("bad.csv"), atomically: true, encoding: .utf8)
        let manager = try await db.connect()
        _ = try await manager.execute("CREATE VIEW errors AS SELECT * FROM read_csv('\(db.file("bad.csv"))', columns = {'a': 'INTEGER'}, header = true, store_rejects = true)")
        for (begin, end) in [("SELECT 1", "SELECT 1"), ("BEGIN", "COMMIT")] {
            _ = try await manager.execute(begin)
            _ = try await manager.execute("FROM errors")
            let before = try await manager.query("SELECT scan_id, line FROM reject_errors ORDER BY rowid").rows
            #expect(try await manager.query("FROM errors").rowCount == 2)
            #expect(try await manager.query("SELECT scan_id, line FROM reject_errors ORDER BY rowid").rows == before)
            #expect(try await manager.scalar("SELECT count(*) FROM reject_scans") == "\(before.count)")
            _ = try await manager.execute(end)
            #expect(try await manager.query("SELECT scan_id, line FROM reject_errors ORDER BY rowid").rows == before)
        }
        // A view that keeps rejected lines is no reason to refuse others.
        _ = try await manager.execute("BEGIN")
        for sql in ["FROM arch.errors", "FROM query_table('t')", "PRAGMA table_info('t')", "FROM histogram('t', a)"] {
            #expect(try await manager.query(sql).rowCount >= 1, "\(sql)")
        }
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
        #expect(try await manager.describeTable("test.main.v").map(\.name) == ["n"])
        #expect(try await manager.rowsInT() == "3")
        _ = try await manager.execute("COMMIT")
        #expect(try await manager.scalar("SELECT last_value FROM duckdb_sequences()") == before)
    }
}
