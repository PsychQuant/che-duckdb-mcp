import Foundation
import Testing
@testable import CheDuckDBMCP

struct QueryValueTests {
    /// What `db_query` answers for a query on a database in memory.
    private func answer(_ sql: String, as format: ResultFormatter.Format = .json, limit: Int = 1000, setup: [String] = []) async throws -> String {
        let manager = DatabaseManager()
        try await manager.connect()
        for statement in ["SET TimeZone = 'UTC'"] + setup { _ = try await manager.execute(statement) }
        return ResultFormatter().format(try await manager.query(sql, limit: limit), as: format)
    }

    // spectra-scenario: query-values / A value of any type / one value of each type
    @Test(arguments: [
        ("sum(1::INTEGER)", "1"),
        ("170141183460469231731687303715884105727::HUGEINT", "170141183460469231731687303715884105727"),
        ("340282366920938463463374607431768211455::UHUGEINT", "340282366920938463463374607431768211455"),
        ("18446744073709551615::UBIGINT", "18446744073709551615"),
        ("(-5)::TINYINT", "-5"),
        ("'12345678901234567890123456789012345678901234567890'::BIGNUM", "12345678901234567890123456789012345678901234567890"),
        ("1.50", "1.50"),
        ("0.05::DECIMAL(2,2)", "0.05"),
        ("(-0.05)::DECIMAL(2,2)", "-0.05"),
        ("0.1::FLOAT", "0.1"),
        ("3::DOUBLE", "3.0"),
        ("1e20::DOUBLE", "1e+20"),
        ("'inf'::DOUBLE", "\"inf\""),
        ("'-inf'::FLOAT", "\"-inf\""),
        ("'nan'::DOUBLE", "\"nan\""),
        ("true", "true"),
        ("false", "false"),
        ("NULL", "null"),
        ("NULL::VARCHAR", "null"),
        ("NULL::INTEGER[]", "null"),
        ("[1, 2]", "\"[1, 2]\""),
        ("[NULL, 'a']", "\"[NULL, a]\""),
        ("[1, 2]::INTEGER[2]", "\"[1, 2]\""),
        ("{'a': 1}", "\"{'a': 1}\""),
        ("MAP {'a': 1}", "\"{a=1}\""),
        ("union_value(k := 2)", "\"2\""),
        ("'x'::ENUM ('x')", "\"x\""),
        ("'5'::ENUM ('5')", "\"5\""),
        ("'ab'::BLOB", "\"ab\""),
        ("'\\x00'::BLOB", "\"\\\\x00\""),
        ("'101'::BIT", "\"101\""),
        ("DATE '2026-01-02'", "\"2026-01-02\""),
        ("'infinity'::DATE", "\"infinity\""),
        ("TIMESTAMP '2026-01-02 03:04:05'", "\"2026-01-02 03:04:05\""),
        ("TIMESTAMP_NS '2026-01-02 03:04:05.123456789'", "\"2026-01-02 03:04:05.123456789\""),
        ("TIMESTAMPTZ '2026-01-02 03:04:05+00'", "\"2026-01-02 03:04:05+00\""),
        ("TIME '01:02:03'", "\"01:02:03\""),
        ("INTERVAL 1 DAY", "\"1 day\""),
        ("'65b3de54-74f0-4916-a422-f292927e49cd'::UUID", "\"65b3de54-74f0-4916-a422-f292927e49cd\""),
        ("1::VARIANT", "\"1\""),
        ("[1::VARIANT]", "\"[1]\""),
        ("'{\"a\": 1}'::JSON", "\"{\\\"a\\\": 1}\""),
        ("'5'::JSON", "\"5\""),
        // The type of a column is what counts, also when it has another name.
        ("5::whole", "5"),
        ("'x'::point", "\"x\""),
    ])
    func `Every type has a value`(expression: String, json: String) async throws {
        let setup = ["CREATE TYPE whole AS INTEGER", "CREATE TYPE point AS ENUM ('x')"]
        #expect(try await answer("SELECT \(expression) AS v", setup: setup) == "[\n  {\"v\": \(json)}\n]")
        // The type is also known when the first value is NULL.
        let twice = "SELECT v FROM (SELECT \(expression) AS v, 1 AS i UNION ALL SELECT NULL, 0) ORDER BY i"
        #expect(try await answer(twice, setup: setup) == "[\n  {\"v\": null},\n  {\"v\": \(json)}\n]")
    }

    // spectra-scenario: query-values / A value of any type / tables with a column of type VARIANT
    @Test func `A VARIANT does not end the server`() async throws {
        let setup = ["CREATE TABLE a AS SELECT 1 AS x", "CREATE TABLE v AS SELECT 'q'::VARIANT AS x"]
        #expect(try await answer("SELECT * FROM v", setup: setup) == "[\n  {\"x\": \"q\"}\n]")
        #expect(try await answer("SELECT * FROM v; -- all", setup: setup) == "[\n  {\"x\": \"q\"}\n]")
        #expect(try await answer("FROM v", limit: .max, setup: setup) == "[\n  {\"x\": \"q\"}\n]")
        #expect(try await answer("FROM v", limit: 0, setup: setup) == "[]")
        #expect(try await answer("FROM pragma_storage_info('a')", setup: setup).contains("\"segment_type\": \"INTEGER\""))
    }

    // spectra-scenario: query-values / Text that looks like something else / text in a VARCHAR column
    @Test func `Text stays text`() async throws {
        let texts = ["inf", "nan", "Infinity", "-inf", "00123", "123", "1.0", "1e5", "True", "false", "null", "NULL", "", " 1 ", "a\"b\\c/d", "a\nb\r\n\tc\u{0}d\u{1}\u{1F}\u{7F}", "é\u{301}\u{2028}😀"]
        let sql = "SELECT " + texts.enumerated().map { index, text in
            let literal = text.replacingOccurrences(of: "'", with: "''").replacingOccurrences(of: "\u{0}", with: "' || chr(0) || '", options: .literal)
            return "'\(literal)' AS c\(index)"
        }.joined(separator: ", ")
        let rows = try JSONSerialization.jsonObject(with: Data(try await answer(sql).utf8)) as? [[String: Any]]
        let row = try #require(rows?.first)
        #expect(row.count == texts.count)
        for (index, text) in texts.enumerated() {
            #expect((row["c\(index)"] as? String).map { Array($0.unicodeScalars) } == Array(text.unicodeScalars), "\(text.debugDescription)")
        }
    }

    // spectra-scenario: query-values / Rows and columns / the example of the README
    @Test func `The columns keep their order`() async throws {
        let people = "SELECT * FROM (VALUES (1, 'Alice'), (2, NULL)) AS people(id, name)"
        #expect(try await answer(people) == "[\n  {\"id\": 1, \"name\": \"Alice\"},\n  {\"id\": 2, \"name\": null}\n]")
        #expect(try await answer("SELECT 1 AS b, 2 AS a, 3 AS \"q\"\"\\\"") == "[\n  {\"b\": 1, \"a\": 2, \"q\\\"\\\\\": 3}\n]")
        #expect(try await answer("SELECT 1 AS a WHERE false") == "[]")
    }

    // spectra-scenario: query-values / NULL / NULL next to an empty text and the text NULL
    @Test func `NULL is not a text`() async throws {
        let sql = "SELECT NULL AS a, '' AS b, 'NULL' AS c, NULL::INTEGER AS d"
        #expect(try await answer(sql) == "[\n  {\"a\": null, \"b\": \"\", \"c\": \"NULL\", \"d\": null}\n]")
        #expect(try await answer(sql, as: .csv) == "a,b,c,d\n,\"\",NULL,")
        #expect(try await answer(sql, as: .markdown).hasSuffix("\n| *NULL* |   | NULL | *NULL* |"))
    }

    @Test func `Markdown does not cut an emoji`() async throws {
        #expect(try await answer("SELECT '👩‍👩‍👧x' AS a", as: .markdown) == "| a  |\n|----|\n| 👩‍👩‍👧x |")
    }

    // spectra-scenario: query-values / A value of any type / CSV and markdown
    @Test func `CSV and markdown have the same text`() async throws {
        let sql = "SELECT sum(1::INTEGER) AS s, [1, 2] AS l, DATE '2026-01-02' AS d, 'a\r\nb' AS t, 'nan'::DOUBLE AS n, '007' AS z, 'point'::ENUM ('point') AS e"
        #expect(try await answer(sql, as: .csv) == "s,l,d,t,n,z,e\n1,\"[1, 2]\",2026-01-02,\"a\r\nb\",nan,007,point")
        let markdown = try await answer(sql.replacingOccurrences(of: "\r\n", with: " "), as: .markdown)
        #expect(markdown.contains("| 1 | [1, 2] | 2026-01-02 | a b | nan | 007 | point |"))
        // Numbers are aligned to the right, and only they.
        #expect(markdown.split(separator: "\n")[1] == "|--:|--------|------------|-----|----:|-----|-------|")
    }

    // spectra-scenario: query-values / A comment after the end of the query / semicolons in texts and comments
    @Test(arguments: [
        "SELECT 'a;b' AS v; -- c;d",
        "SELECT 'a;b' AS v /* ; */ ; /* c;d */ ; -- e",
        "SELECT 'a;b' AS v -- ;\n ; -- c",
        "SELECT 'a;b' AS v; ;; /* ' */",
        "SELECT 'a;b' AS v;\u{A0}-- c",
        "SELECT $$a;b$$ AS v; -- $$",
        "-- ;\nSELECT 'a;b' AS v -- c",
        ";SELECT 'a;b' AS v; -- c",
    ])
    func `A comment after the semicolon`(sql: String) async throws {
        #expect(try await answer(sql) == "[\n  {\"v\": \"a;b\"}\n]")
    }

    // spectra-scenario: query-values / A value of any type / statements that are not a SELECT
    @Test func `Other statements that read`() async throws {
        let setup = ["CREATE TABLE a (x INTEGER)"]
        #expect(try await answer("SHOW TABLES", setup: setup) == "[\n  {\"name\": \"a\"}\n]")
        #expect(try await answer("PRAGMA table_info('a')", setup: setup).contains("{\"cid\": 0, \"name\": \"x\", \"type\": \"INTEGER\", \"notnull\": false, \"dflt_value\": null, \"pk\": false}"))
        #expect(try await answer("EXPLAIN SELECT 1").contains("\"explain_key\": \"physical_plan\""))
    }
}
