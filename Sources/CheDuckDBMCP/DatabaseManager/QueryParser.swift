import DuckDB
import Foundation

/// The name of a table, view, function or macro as a query writes it, with A-Z as a-z.
struct QueryName: Hashable {
    let name: String
    /// Can also be the name of a database: DuckDB reads `x.t` both ways. Empty when the query does not say.
    var schema = ""
    var catalog = ""
}

/// What DuckDB's parser finds in a query.
struct ParsedQuery {
    var functions: Set<QueryName> = []
    /// Tables and views, without the names that a common table expression of the query stands for.
    var tables: Set<QueryName> = []
    /// Named arguments of table functions.
    var parameters: Set<String> = []
}

/// DuckDB's parser, which writes a query as JSON.
///
/// It runs in a database of its own, because a macro in the user's database can stand in for every function and operator
/// that is used here.
enum QueryParser {
    private static let connection = Result {
        let configuration = Database.Configuration()
        try configuration.setValue("1", forKey: "threads")
        return try Database(store: .inMemory, configuration: configuration).connect()
    }

    /// Nothing may be left out without a word: a name that is not seen is not checked.
    private static let unknownForm = DatabaseError.queryNotAllowed("DuckDB's parser gave an answer of an unknown form. Use db_execute.")

    /// Whether the text is exactly one query. The parser refuses every other type of statement, and a query that changes
    /// data in a common table expression. Throws the parser's message when the text is not SQL.
    static func isOneQuery(_ sql: String) throws -> Bool {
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
        if answer[0] == "0" { throw DatabaseError.queryFailed("No statement in the text") }
        return answer[0] == "1"
    }

    /// The names in each query, or nil for a text that DuckDB's parser cannot take apart.
    static func parse(_ queries: [String]) throws -> [ParsedQuery?] {
        let rows = try connection.get().textRows("""
            SELECT query.key, part.id::VARCHAR, part.parent::VARCHAR, part.key::VARCHAR, json_extract_string(part.atom, '$')
            FROM (SELECT key::VARCHAR AS key, json_serialize_sql(json_extract_string(value, '$')) AS parsed
                    FROM json_each($1::VARCHAR)) AS query,
                json_tree(query.parsed) AS part
            WHERE part.type IN ('OBJECT', 'ARRAY') OR (part.type = 'VARCHAR' AND part.atom <> '""' AND part.key IN (
                'function_name', 'schema', 'catalog', 'table_name', 'schema_name', 'catalog_name', 'alias', 'cte_name', 'key',
                'value', '0'))
            """, text: String(decoding: JSONEncoder().encode(queries), as: UTF8.self))
        // The id of a part is its place in the JSON, so a part comes after the one it is in.
        let parts = try rows.map { row in
            guard let query = row[0].flatMap(Int.init), let id = row[1].flatMap(Int.init) else { throw Self.unknownForm }
            return (query, id, parent: row[2].flatMap(Int.init), key: row[3] ?? "",
                text: row[4].map(folded))
        }.sorted { $0.1 < $1.1 }
        var trees = queries.map { _ in ParseTree() }
        for (query, id, parent, key, text) in parts {
            guard trees[query].add(id: id, parent: parent, key: key, text: text) else { throw Self.unknownForm }
        }
        return zip(queries, trees).map { $0.isEmpty || !$1.isQuery ? nil : $1.query }
    }

    /// DuckDB compares names with A-Z as a-z and leaves other letters as they are.
    static func folded(_ text: String) -> String {
        String(decoding: text.utf8.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }
}

/// A query as the tree of objects, lists and texts that the parser writes.
private struct ParseTree {
    /// Empty texts are left out.
    private struct Node {
        let parent: Int?
        let key: String
        var texts: [String: String] = [:]
        var children: [String: Int] = [:]
    }

    private var nodes: [Int: Node] = [:]
    private var root: Int?

    var isQuery: Bool { child(child(root, "statements"), "0") != nil }

    /// Adds an object or list, or a text. False when the part it is in is not known.
    mutating func add(id: Int, parent: Int?, key: String, text: String?) -> Bool {
        if let parent, nodes[parent] == nil { return false }
        if let text {
            guard let parent else { return false }
            nodes[parent]?.texts[key] = text
        } else {
            nodes[id] = Node(parent: parent, key: key)
            if let parent { nodes[parent]?.children[key] = id } else { root = id }
        }
        return true
    }

    var query: ParsedQuery {
        var query = ParsedQuery()
        for (id, node) in nodes {
            if let name = node.texts["function_name"] {
                if SideEffects.functionsOfTableNames.contains(name), let table = tableNamed(byArgumentOf: node) {
                    query.tables.insert(table)
                } else {
                    query.functions.insert(QueryName(name: name, schema: node.texts["schema"] ?? "", catalog: node.texts["catalog"] ?? ""))
                }
            }
            if let name = node.texts["table_name"], !name.isEmpty {
                let table = QueryName(name: name, schema: node.texts["schema_name"] ?? "", catalog: node.texts["catalog_name"] ?? "")
                if !(table.schema.isEmpty && isCommonTableExpression(name, at: id)) { query.tables.insert(table) }
            }
            if let name = parameter(at: id) { query.parameters.insert(name) }
        }
        return query
    }

    private func child(_ id: Int?, _ key: String) -> Int? { id.flatMap { nodes[$0]?.children[key] } }

    /// The table a function gets as its first argument, or nil when that is not written out as a plain text.
    private func tableNamed(byArgumentOf node: Node) -> QueryName? {
        guard let value = child(child(node.children["children"], "0"), "value"), let text = nodes[value]?.texts["value"],
            text.utf8.allSatisfy({ $0 < 128 && $0 != UInt8(ascii: "\"") }) else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1: return QueryName(name: parts[0])
        case 2: return QueryName(name: parts[1], schema: parts[0])
        case 3: return QueryName(name: parts[2], schema: parts[1], catalog: parts[0])
        default: return nil
        }
    }

    /// The parser has a named argument as a column (`name = value`) or as an alias (`name := value`).
    private func parameter(at id: Int) -> String? {
        guard let node = nodes[id] else { return nil }
        func isArgument(_ id: Int?) -> Bool {
            guard let list = id.flatMap({ nodes[$0]?.parent }), nodes[list]?.key == "children",
                let function = nodes[list]?.parent else { return false }
            return nodes[function]?.key == "function"
        }
        if let alias = node.texts["alias"], !alias.isEmpty, isArgument(id) { return alias }
        if node.key == "left", isArgument(node.parent) { return child(id, "column_names").flatMap { nodes[$0]?.texts["0"] } }
        return nil
    }

    /// Whether an unqualified name at this place is the one of a common table expression. Such an expression is known in
    /// the query it belongs to and in the expressions after it, but not in itself, unless it is recursive.
    private func isCommonTableExpression(_ name: String, at id: Int) -> Bool {
        var place = id
        /// The number of the expression this place is in, once a list of them has been passed.
        var expression: Int?
        while let parent = nodes[place]?.parent, let node = nodes[parent] {
            let key = nodes[place]?.key ?? ""
            if node.key == "map", nodes[node.parent ?? -1]?.key == "cte_map" { expression = Int(key) }
            if node.texts["cte_name"] == name, key == "right" { return true }
            if let list = child(node.children["cte_map"], "map") {
                let end = key == "cte_map" ? expression ?? 0 : Int.max
                if (nodes[list]?.children ?? [:]).contains(where: { nodes[$0.value]?.texts["key"] == name && (Int($0.key) ?? .max) < end }) {
                    return true
                }
            }
            place = parent
        }
        return false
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
