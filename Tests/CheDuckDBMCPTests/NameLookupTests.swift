import Foundation
import Testing
@testable import CheDuckDBMCP

/// DuckDB, not this server, decides what a name in a query means. These are names that are easy to get wrong.
struct NameLookupTests {
    /// Objects with side effects next to harmless ones with the same names.
    private static let setup = [
        "CREATE SEQUENCE s", "CREATE SCHEMA p", "CREATE SCHEMA arch",
        "CREATE VIEW v AS SELECT count(*) AS n FROM enable_logging()", "CREATE VIEW p.v AS SELECT nextval('s') AS n",
        "CREATE TABLE arch.v AS SELECT 7 AS n", "CREATE VIEW arch.t AS SELECT nextval('s') AS a",
        "CREATE VIEW \"資料\" AS FROM t", "CREATE VIEW \"紀錄\" AS FROM v",
        "CREATE TABLE g (a INTEGER, n BIGINT GENERATED ALWAYS AS (nextval('s')))", "INSERT INTO g VALUES (1)",
        "CREATE MACRO count_rows(x) AS (SELECT count(*) FROM query_table(x))",
    ]

    private func sequence(_ manager: DatabaseManager) async throws -> String? {
        try await manager.scalar("SELECT last_value FROM duckdb_sequences()")
    }

    // spectra-scenario: read-only-queries / One statement that changes something / names that DuckDB looks up while the query runs
    @Test(arguments: [
        "FROM query_table('v')", "FROM query_table('v.')", "FROM query_table('test..v')", "FROM query_table('.v')", "FROM query_table(' v ')", "FROM query_table('紀錄')",
        "FROM query_table('p.v')", "FROM query_table(['t', 'v'])", "FROM pragma_show('v')", "FROM pragma_show('v.')", "FROM pragma_table_info('test..v')",
        "SELECT count_rows('v.')", "SELECT count_rows('v')", "SELECT v.n FROM v", "SELECT v.n FROM test.v", "FROM histogram(v, n)", "FROM histogram('v', n)",
    ], [false, true])
    func `A name in a text leads to the same refusal as the name itself`(sql: String, readOnly: Bool) async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.setup)
        let manager = try await db.connect(readOnly: readOnly)
        let before = try await sequence(manager)
        await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        #expect(try await manager.scalar("SELECT value::VARCHAR FROM duckdb_settings() WHERE name = 'enable_logging'") == "0")
        #expect(try await sequence(manager) == before)
    }

    // spectra-scenario: read-only-queries / Statements that read / names that something refused has too
    @Test func `Harmless objects are read next to refused ones of the same name`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.setup)
        let manager = try await db.connect()
        let queries = [
            "FROM test.t", "FROM t", "FROM arch.v", "FROM test.arch.v", "FROM query_table('arch.v')", "FROM query_table('資料')", "FROM \"資料\"",
            "PRAGMA table_info('資料')", "FROM pragma_show('資料')", "FROM histogram('t', a)", "FROM histogram(t, a)", "SELECT count_rows('t')", "SELECT count_rows('資料')", "SELECT a FROM g",
        ]
        for sql in queries { #expect(try await manager.query(sql).rowCount >= 1, "\(sql)") }
        _ = try await manager.execute("BEGIN")
        for sql in queries { #expect(try await manager.query(sql).rowCount >= 1, "\(sql)") }
    }

    // spectra-scenario: read-only-queries / One statement that changes something / another search path
    @Test func `A changed search path does not lead past the refusal`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.setup + ["CREATE SCHEMA main2", "CREATE VIEW p.harmless AS SELECT 1 AS n"])
        let manager = try await db.connect()
        let before = try await sequence(manager)
        _ = try await manager.execute("ATTACH ':memory:' AS other")
        // Only `arch.v` has no side effects.
        for (change, readsV) in [("USE p", false), ("USE test.p", false), ("SET schema = 'arch'", true), ("SET search_path = 'p,arch'", false), ("SET search_path = 'arch,p'", true), ("USE other", false)] {
            _ = try await manager.execute(change)
            for sql in ["FROM query_table('test.main.v')", "FROM query_table('test.p.v')", "FROM test.p.v", "FROM test.main.v", "FROM p.v", "SELECT nextval('test.main.s')", "FROM enable_logging()"] {
                await #expect(throws: CheDuckDBMCP.DatabaseError.self, "\(change); \(sql)") { _ = try await manager.query(sql) }
            }
            // `query_table` takes `main.v` as `v`.
            for sql in ["FROM query_table('main.v')", "FROM query_table('v')", "FROM v"] {
                if readsV {
                    #expect(try await manager.scalar(sql) == "7", "\(change); \(sql)")
                } else {
                    await #expect(throws: CheDuckDBMCP.DatabaseError.self, "\(change); \(sql)") { _ = try await manager.query(sql) }
                }
            }
            #expect(try await manager.loggingIsOff())
        }
        _ = try await manager.execute("USE test")
        #expect(try await sequence(manager) == before)
    }

    // spectra-scenario: read-only-queries / One statement that changes something / the default table of a database
    @Test func `The name of a database can stand for a view`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.setup)
        let manager = DatabaseManager()
        try await manager.connect()
        _ = try await manager.execute("ATTACH '\(db.path)' AS other (DEFAULT_TABLE 'v')")
        for sql in ["FROM other", "FROM query_table('other')", "SUMMARIZE other"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        }
        #expect(try await manager.query("FROM other.t").rowCount == 3)
        #expect(try await manager.loggingIsOff())
    }

    // MARK: - What the macros cannot stop

    /// `system.main.nextval` in a definition names the function itself.
    private static let withSchema = [
        "CREATE SEQUENCE s", "CREATE VIEW direct AS SELECT system.main.nextval('s') AS n", "CREATE VIEW on_it AS FROM direct", "CREATE VIEW on_that AS FROM on_it",
        "CREATE MACRO number() AS \"system\".main.\"nextval\"('s')", "CREATE MACRO logs() AS TABLE FROM system.main.enable_logging()", "CREATE VIEW on_macro AS SELECT number() AS n",
        "CREATE VIEW in_text AS FROM query('FROM system.main.enable_logging()')", "CREATE TABLE g (a INTEGER, n BIGINT GENERATED ALWAYS AS (system.main.nextval('s')))",
        "CREATE VIEW \"資料\" AS FROM t", "CREATE VIEW by_name AS FROM system.main.query_table('on_' || 'it')", "CREATE MACRO read(x) AS TABLE FROM main.query_table(x)", "CREATE VIEW on_read AS FROM read('on_it')",
    ]

    // spectra-scenario: read-only-queries / One statement that changes something / a function named with its schema
    @Test(arguments: [
        "SELECT system.main.nextval('s')", "SELECT main.nextval('s')", "FROM system.main.enable_logging()", "FROM direct", "FROM on_it", "FROM on_that", "FROM main.On_That", "FROM test.on_that",
        "SELECT number()", "FROM logs()", "FROM on_macro", "FROM in_text", "FROM g", "SELECT a FROM g", "FROM query_table('on_' || 'that')", "FROM query('FROM ' || 'on_it')", "EXPLAIN FROM on_it", "DESCRIBE on_it", "SUMMARIZE on_it",
        "FROM system.main.query_table('on_it')", "FROM main.query_table('on_it')", "FROM system.main.pragma_show('on_it')", "FROM system.main.pragma_table_info('on_it')", "FROM by_name", "FROM read('on_it')", "FROM on_read", "FROM system.main.histogram('on_it', n)",
        "FROM pragma_show('on_it')", "PRAGMA table_info(on_it)", "WITH w AS (FROM on_that) FROM t, w",
    ], [false, true])
    func `A function named with its schema is refused`(sql: String, inTransaction: Bool) async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.withSchema)
        let manager = try await db.connect()
        let before = try await sequence(manager)
        if inTransaction { _ = try await manager.execute("BEGIN") }
        let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        guard case .queryNotAllowed = try #require(error) else {
            Issue.record("expected queryNotAllowed, got \(String(describing: error))")
            return
        }
        #expect(try await manager.loggingIsOff())
        #expect(try await sequence(manager) == before)
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / next to a function named with its schema
    @Test func `Next to such a definition the others are read`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.withSchema)
        let manager = try await db.connect()
        for sql in ["FROM t", "FROM \"資料\"", "SELECT a FROM test.main.t", "SHOW TABLES", "SHOW ALL TABLES", "SUMMARIZE t", "SELECT 'nextval' AS query", "FROM duckdb_views()", "FROM '\(db.file("rows.csv"))'"] {
            #expect(try await manager.query(sql).rowCount >= 1, "\(sql)")
        }
        #expect(try await manager.describeTable("test.main.on_that").map(\.name) == ["n"])
        // These get a name as a text. What it leads to is not known before the query runs.
        for sql in ["FROM query_table('t')", "PRAGMA table_info('t')", "PRAGMA show(t)", "FROM histogram('t', a)"] {
            let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
            #expect("\(try #require(error))".contains("cannot be checked"))
        }
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / a common table expression with the name of a refused view
    /// Which of the two a name means is not worked out here, so such a query is refused. The message says how to go on.
    @Test func `A common table expression with a refused name has to get another name`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.withSchema)
        let manager = try await db.connect()
        for (sql, name) in [("WITH direct AS (SELECT 1 AS a) SELECT * FROM direct", "direct"), ("WITH test AS (SELECT 1 AS a) FROM test", "test"), ("WITH on_that AS (SELECT 1 AS a) SELECT * FROM t, on_that", "on_that")] {
            let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self, "\(sql)") { _ = try await manager.query(sql) }
            #expect("\(try #require(error))".contains("If \(name) is a common table expression in the statement, give it another name."))
        }
        for sql in ["WITH mine AS (SELECT 1 AS a) SELECT * FROM mine", "WITH direct AS (SELECT 1 AS a) SELECT * FROM t"] {
            #expect(try await manager.query(sql).rowCount >= 1, "\(sql)")
        }
        // A macro is not looked for among the tables, so there the advice would not help.
        let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query("SELECT number()") }
        #expect(!"\(try #require(error))".contains("common table expression"))
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / a function named with its schema under a name of DuckDB
    @Test func `Such a definition with a name of DuckDB is not used by DuckDB`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE VIEW duckdb_tables AS SELECT 'x' AS table_name FROM system.main.enable_logging()"])
        let manager = try await db.connect()
        for sql in ["SHOW TABLES", "FROM t", "SELECT 1"] {
            let error = await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
            #expect("\(try #require(error))".contains("duckdb_tables"))
        }
        #expect(try await manager.listTables().map(\.name).contains("t"))
        #expect(try await manager.loggingIsOff())
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / next to a function named with its schema, with names of the other kind
    /// DuckDB looks for functions apart from tables and views, and for the name of a database last.
    @Test func `A name is compared only with names of its kind`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s", "CREATE TABLE same AS SELECT 3 AS a", "CREATE MACRO same() AS system.main.nextval('s')", "CREATE VIEW ln AS SELECT system.main.nextval('s') AS n"])
        let file = db.file("log.duckdb")
        try FileManager.default.copyItem(atPath: db.path, toPath: file)
        let manager = DatabaseManager()
        try await manager.connect(path: file)
        for sql in ["SELECT 1", "FROM t", "SHOW TABLES", "SELECT log(10)", "SELECT ln(1)", "FROM same", "FROM log.main.t"] {
            #expect(try await manager.query(sql).rowCount >= 1, "\(sql)")
        }
        for sql in ["FROM ln", "SELECT same()", "FROM log"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self, "\(sql)") { _ = try await manager.query(sql) }
        }
    }

    // spectra-scenario: read-only-queries / A read that cannot be checked / the words for a generated column in a text
    @Test func `The words for a generated column in a text are only a text`() async throws {
        let db = try await TemporaryDatabase(extraSetup: [
            "CREATE SEQUENCE s", "CREATE VIEW direct AS SELECT system.main.nextval('s') AS n",
            "CREATE TABLE words (a INTEGER, b VARCHAR DEFAULT ' GENERATED ALWAYS AS(system.main.nextval(1)')", "INSERT INTO words (a) VALUES (1)",
            "CREATE TABLE mixed (a INTEGER, b VARCHAR DEFAULT ' GENERATED ALWAYS AS(', n BIGINT GENERATED ALWAYS AS (system.main.nextval('s')))", "INSERT INTO mixed (a) VALUES (1)",
        ])
        let manager = try await db.connect()
        #expect(try await manager.scalar("SELECT a FROM words") == "1")
        await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query("SELECT a FROM mixed") }
    }

    /// DuckDB has the two but does not take a function with side effects there. If that changes, the check has to change.
    @Test func `Escaped names and defaults of macros do not name a function`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s"])
        let manager = try await db.connect()
        for sql in ["FROM system.main.U&\"enable\\005flogging\"()", "FROM system.main.U&\"enable!005flogging\"() UESCAPE '!'"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(sql) }
        }
        for value in ["system.main.nextval('s')", "(SELECT count(*) FROM system.main.enable_logging())"] {
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.execute("CREATE MACRO m(x := \(value)) AS x") }
            await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.execute("CREATE MACRO m(x := \(value)) AS TABLE FROM range(x)") }
        }
        #expect(try await manager.loggingIsOff())
    }

    @Test func `Naming query_table with its schema is no reason by itself`() async throws {
        let db = try await TemporaryDatabase(extraSetup: Self.setup + ["CREATE VIEW copy AS FROM system.main.query_table('t')", "CREATE VIEW note AS SELECT 'system.main.nextval(1)' AS a"])
        let manager = try await db.connect()
        for sql in ["FROM copy", "FROM note", "FROM system.main.query_table('t')", "FROM query_table('copy')", "PRAGMA table_info(copy)"] {
            #expect(try await manager.query(sql).rowCount >= 1, "\(sql)")
        }
        await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query("FROM system.main.query_table('v')") }
        #expect(try await manager.loggingIsOff())
    }

    // MARK: - The macros themselves

    // spectra-scenario: read-only-queries / A transaction the user opened / nothing is left behind
    @Test func `The macros do not stay and do not replace macros of the user`() async throws {
        let db = try await TemporaryDatabase(extraSetup: ["CREATE SEQUENCE s", "CREATE VIEW logs AS FROM enable_logging()", "CREATE VIEW seeded AS SELECT setseed(1) AS n"])
        let manager = try await db.connect()
        let count = "SELECT 1 FROM duckdb_functions() WHERE database_name = 'temp'"
        _ = try await manager.query("FROM t")
        #expect(try await manager.execute(count) == 0)
        // DuckDB keeps macros and table macros apart: the first does not take the place of the table function.
        _ = try await manager.execute("CREATE TEMP MACRO enable_logging() AS 7")
        _ = try await manager.execute("CREATE TEMP MACRO setseed(x) AS x + 1")
        for sql in ["SELECT 1", "BEGIN"] {
            _ = try await manager.execute(sql)
            #expect(try await manager.query("FROM t").rowCount == 3)
            for refused in ["FROM logs", "SELECT nextval('s')", "FROM nothing"] {
                await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query(refused) }
            }
            #expect(try await manager.execute(count) == 2)
            if sql == "SELECT 1" {
                await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query("SELECT setseed(1)") }
            } else {
                #expect(try await manager.scalar("SELECT setseed(1)") == "2")
                #expect(try await manager.scalar("FROM seeded") == "2")
                await #expect(throws: CheDuckDBMCP.DatabaseError.self) { _ = try await manager.query("SELECT system.main.setseed(1)") }
            }
            #expect(try await manager.loggingIsOff())
        }
        _ = try await manager.execute("COMMIT")
        #expect(try await manager.execute("SELECT 1 WHERE setseed(1) = 2 AND enable_logging() = 7") == 1)
    }
}
