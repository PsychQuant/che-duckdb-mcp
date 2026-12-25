import DuckDB
import Foundation

/// DuckDB's parser, which writes a query as JSON.
///
/// It runs in a database of its own, because a macro in the user's database can stand in for every function and operator
/// that is used here.
enum QueryParser {
    /// Names in a query, with A-Z as a-z.
    struct Names {
        /// Functions and macros, without their schema.
        var functions: Set<String> = []
        /// Those of the functions that are written with something in front of the name, as in `main.f()` or `a.f()`.
        var functionsWithSchema: Set<String> = []
        /// Tables, views and common table expressions, without their schema.
        var tables: Set<String> = []
    }

    private static let connection = Result {
        let configuration = Database.Configuration()
        try configuration.setValue("1", forKey: "threads")
        return try Database(store: .inMemory, configuration: configuration).connect()
    }

    /// Whether the text is exactly one query. The parser refuses every other type of statement, and a query that changes
    /// data in a common table expression. Throws the parser's message when the text is not SQL.
    static func isOneQuery(_ sql: String) throws -> Bool {
        guard let count = try numberOfQueries(in: sql) else { return false }
        if count == 0 { throw DatabaseError.queryFailed("No statement in the text") }
        return count == 1
    }

    /// The number of queries in the text, or nil when something in it is not a query.
    private static func numberOfQueries(in sql: String) throws -> Int? {
        // DuckDB reads a statement only up to this character.
        guard !sql.utf8.contains(0) else { throw DatabaseError.queryFailed("The text contains a NUL character") }
        let answer = try connection.get().textRows("""
            SELECT json_array_length(answer, '$.statements')::VARCHAR,
                   json_extract_string(answer, '$.error_type'), json_extract_string(answer, '$.error_message')
            FROM (SELECT json_serialize_sql($1::VARCHAR) AS answer)
            """, text: sql)[0]
        if let type = answer[1], ["parser", "syntax"].contains(type) {
            throw DatabaseError.queryFailed("Parser Error: \(answer[2] ?? "")")
        }
        return answer[0].flatMap(Int.init)
    }

    /// The query in a text that `isOneQuery`, without the semicolons before and after it and without what follows, so that
    /// it can stand in parentheses. Its lines stay where they are. Nil when there is nothing to leave out.
    static func withoutSemicolons(_ sql: String) -> String? {
        func numberOfQueries(_ text: ArraySlice<UInt8>) -> Int? {
            (try? self.numberOfQueries(in: String(decoding: text, as: UTF8.self))) ?? nil
        }
        var text = Array(sql.utf8)
        var changed = false
        // A semicolon in a text or in a comment between `/*` and `*/` leaves something before it that is not SQL. After `--`
        // it does no harm to cut there, because only what is outside of the query can follow.
        for index in text.indices where text[index] == UInt8(ascii: ";") {
            switch numberOfQueries(text[..<index]) {
            case 0:
                text[index] = UInt8(ascii: " ")
                changed = true
            case 1 where numberOfQueries(text[(index + 1)...]) == 0: return String(decoding: text[..<index], as: UTF8.self)
            default: continue
            }
        }
        return changed ? String(decoding: text, as: UTF8.self) : nil
    }

    /// The names in each query, or nil for a text that DuckDB's parser cannot take apart.
    static func names(in queries: [String]) throws -> [Names?] {
        let rows = try connection.get().textRows("""
            WITH query AS MATERIALIZED (
                SELECT key::VARCHAR AS id, json_serialize_sql(json_extract_string(value, '$')) AS parsed FROM json_each($1::VARCHAR)
            ), part AS MATERIALIZED (
                SELECT query.id, part.parent, part.key::VARCHAR AS key, json_extract_string(part.atom, '$') AS text
                FROM query, json_tree(query.parsed) AS part
                WHERE part.type = 'VARCHAR' AND part.atom <> '""' AND part.key IN ('function_name', 'schema', 'table_name')
            )
            SELECT id, 'query', NULL FROM query WHERE json_type(parsed, '$.statements[0].node') = 'OBJECT'
            UNION SELECT id, key, text FROM part WHERE key IN ('function_name', 'table_name')
            UNION SELECT id, 'with schema', max(text) FILTER (key = 'function_name') FROM part
                WHERE key IN ('function_name', 'schema') GROUP BY id, parent HAVING count(DISTINCT key) = 2
            """, text: String(decoding: JSONEncoder().encode(queries), as: UTF8.self))
        var names: [Names?] = queries.map { _ in nil }
        for row in rows where row[1] == "query" { row[0].flatMap(Int.init).map { names[$0] = Names() } }
        for row in rows {
            guard let index = row[0].flatMap(Int.init), let text = row[2].map(folded) else { continue }
            switch row[1] {
            case "function_name": names[index]?.functions.insert(text)
            case "with schema": names[index]?.functionsWithSchema.insert(text)
            default: names[index]?.tables.insert(text)
            }
        }
        return names
    }

    /// The name of a table or view with A-Z as a-z. What is not written is empty.
    struct TableName {
        let catalog, schema, name: String
        /// Only such a name means the same table or view whatever the search path and the attached databases are.
        var isWhole: Bool { !catalog.isEmpty && !schema.isEmpty }
    }

    /// The parts of the name of a table or view, or nil when the text is something else.
    static func tableName(_ text: String) throws -> TableName? {
        guard (try? isOneQuery("TABLE \(text)")) == true else { return nil }
        let row = try connection.get().textRows("""
            SELECT json_extract_string(source, '$.catalog_name'), json_extract_string(source, '$.schema_name'),
                json_extract_string(source, '$.table_name'), json_extract_string(source, '$.type')
            FROM (SELECT json_extract(json_serialize_sql($1::VARCHAR), '$.statements[0].node.from_table') AS source)
            """, text: "TABLE \(text)")[0]
        guard row[3] == "BASE_TABLE", let name = row[2] else { return nil }
        return TableName(catalog: folded(row[0] ?? ""), schema: folded(row[1] ?? ""), name: folded(name))
    }

    /// DuckDB compares names with A-Z as a-z and leaves other letters as they are.
    static func folded(_ text: String) -> String {
        String(decoding: text.utf8.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }
}

extension Connection {
    /// The rows of a query of this server; every column has to be text. `text` is bound to `$1`. On the user's connection it
    /// must not use operators other than comparisons, and functions only as `system.main.…`: a macro could stand in for them.
    func textRows(_ sql: String, text: String? = nil) throws -> [[String?]] {
        let statement = try PreparedStatement(connection: self, query: sql)
        if let text { try statement.bind(text, at: 1) }
        let result = try statement.execute()
        let columns = (0..<result.columnCount).map { result[$0].cast(to: String.self) }
        return (0..<result.rowCount).map { row in columns.map { $0[row] } }
    }
}
