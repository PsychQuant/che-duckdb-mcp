import DuckDB
import Foundation

/// Finds the functions with side effects a query leads to, by names.
///
/// Every name DuckDB looks up while it plans or runs a query comes from one of three places, and each is covered:
/// 1. The query. Its names are taken from DuckDB's parser.
/// 2. The definitions of the views, macros and generated columns of the user that the query leads to. They are parsed too.
/// 3. DuckDB itself, for operators, `SHOW TABLES`, `SUMMARIZE`, file names or its own macros. Those are names of its own
///    functions and views, so the only danger is something of the user with the same name; then every query is refused.
///
/// DuckDB's plan is not used: it can differ from the one that runs later, by chance (`random()`), because a function sees
/// the text it runs in (`current_query()`), or because the optimizer dropped a branch. And planning is not free of side
/// effects: the arguments of table functions run then, so `range(nextval('s'))` moves the sequence before a read-only
/// transaction refuses it.
struct SideEffects {
    /// Functions of the pinned engine that change data, the engine, the session or files. When duckdb-swift is upgraded, a
    /// test fails until the functions that are new in the engine have been reviewed.
    static let functions: Set<String> = [
        "enable_profiling", "disable_profiling", "enable_logging", "disable_logging", "truncate_duckdb_logs", "write_log",
        "checkpoint", "force_checkpoint", "setseed", "nextval",
    ]
    /// Functions that run or plan a statement they get as a text, which can be put together while they run.
    static let functionsOfStatements: Set<String> = ["query", "json_execute_serialized_sql", "json_serialize_plan"]
    /// Functions that read or plan the table or view whose name they get as a text.
    static let functionsOfTableNames: Set<String> = ["query_table", "pragma_show", "pragma_table_info"]
    /// Parameters of `read_csv` that keep rejected lines in temporary tables. These go away with the transaction, unless it
    /// is the user's.
    static let parametersForRejectedLines: Set<String> = ["store_rejects", "rejects_table", "rejects_scan"]

    let connection: Connection
    /// Whether the query runs in a transaction the user opened, which is not read-only.
    let inUserTransaction: Bool

    /// Throws when the query leads to a function with side effects.
    func check(_ query: String) throws {
        guard let parsed = try QueryParser.parse([query])[0] else {
            throw DatabaseError.queryNotAllowed("DuckDB's parser could not take the query apart. Use db_execute.")
        }
        let refused = try refusedNames()
        if let cause = refused.cause(in: parsed) {
            throw DatabaseError.queryNotAllowed(cause.message)
        }
        guard !refused.objects.isEmpty else { return }
        let ownNames = Set(try connection.textRows("""
            SELECT function_name FROM system.main.duckdb_functions() WHERE database_name = 'system'
            UNION SELECT view_name FROM system.main.duckdb_views() WHERE database_name = 'system'
            """).map { QueryParser.folded($0[0] ?? "") })
        if let (name, objects) = refused.objects.first(where: { ownNames.contains($0.key) }) {
            throw DatabaseError.queryNotAllowed("""
                DuckDB has a function or view of its own with the name \(name) and can use it in any statement, and it would \
                take the one in this database. \(objects[0].cause.message)
                """)
        }
    }

    // MARK: - Names that are refused

    private struct Cause {
        /// The function or parameter with side effects; nil when a definition cannot be read.
        let function: String?
        /// The view, macro or table that leads to it; nil when the query itself names it.
        var through: String?

        var message: String {
            let lead = through.map { "\($0) can lead to \(function ?? "side effects"). " } ?? ""
            switch function {
            case let function? where functionsOfStatements.contains(function):
                return lead + "\(function)() gets its statement as a text, so it cannot be checked. Write the statement itself, or use db_execute."
            case let function? where functionsOfTableNames.contains(function):
                return lead + "\(function)() gets the name of its table while it runs, and this database has a table or view that is refused. Write the name as a plain text, or name the table in FROM."
            case let function?:
                return lead + "\(function) changes data, the session, the engine or its files. Use db_execute."
            case nil:
                return lead + "DuckDB does not give the definition of a view that was created without SQL, so it cannot be checked. Create the view with CREATE VIEW, or use db_execute."
            }
        }
    }

    private struct RefusedNames {
        let searchPath: SearchPath
        let parameters: Set<String>
        /// Functions and macros of DuckDB.
        var ownFunctions: [String: Cause]
        /// Views, macros and tables of the user, by name.
        var objects: [String: [(definition: Definition, cause: Cause)]] = [:]

        /// Why the query, or the query of a definition, is refused.
        func cause(in query: ParsedQuery, of definition: Definition? = nil) -> Cause? {
            if let parameter = query.parameters.first(where: parameters.contains) { return Cause(function: parameter) }
            if let own = query.functions.lazy.compactMap({ ownFunctions[$0.name] }).first { return own }
            if definition?.isBuiltIn == true { return nil }
            func find(_ names: Set<QueryName>, macros: Bool) -> Cause? {
                names.lazy.compactMap { name in
                    objects[name.name]?.first {
                        $0.definition.isMacro == macros && searchPath.canReach($0.definition.place, by: name, inDefinition: definition != nil)
                    }?.cause
                }.first
            }
            // DuckDB reads `a.f()` as `f(a)` when there is no `f` in a schema `a`.
            let functions = query.functions.union(query.functions.map { QueryName(name: $0.name) })
            return find(functions, macros: true) ?? find(query.tables, macros: false)
        }

        mutating func add(_ definition: Definition, _ cause: Cause) {
            let cause = Cause(function: cause.function, through: definition.name)
            if definition.isBuiltIn {
                ownFunctions[definition.name] = cause
            } else {
                objects[definition.name, default: []].append((definition, cause))
                if !definition.isMacro {
                    for function in functionsOfTableNames { ownFunctions[function] = Cause(function: function) }
                }
            }
        }
    }

    private func refusedNames() throws -> RefusedNames {
        var refused = RefusedNames(
            searchPath: try SearchPath(of: connection), parameters: inUserTransaction ? Self.parametersForRejectedLines : [],
            ownFunctions: Dictionary(uniqueKeysWithValues: Self.functions.union(Self.functionsOfStatements).map { ($0, Cause(function: $0)) }))
        var open = try definitions(builtIn: false)
        /// Moves the definitions that lead to a refused name to `refused`, and returns whether there were any.
        func move() throws -> Bool {
            // Only the parser decides. A definition that does not contain a name anywhere is not worth parsing.
            let names = (Array(refused.ownFunctions.keys) + refused.objects.keys + refused.parameters).map {
                Data($0.replacingOccurrences(of: "\"", with: "\"\"", options: .literal).utf8)
            }
            let candidates = open.filter { definition in
                guard let text = definition.query.map({ Data(QueryParser.folded($0).utf8) }) else { return true }
                return names.contains { text.range(of: $0) != nil }
            }
            let queries = try QueryParser.parse(candidates.map { $0.query ?? "" })
            var moved: Set<Int> = []
            for (definition, query) in zip(candidates, queries) {
                let cause = query.map { refused.cause(in: $0, of: definition) } ?? Cause(function: nil)
                guard let cause else { continue }
                refused.add(definition, cause)
                moved.insert(definition.id)
            }
            open.removeAll { moved.contains($0.id) }
            return !moved.isEmpty
        }
        // Most databases end here. DuckDB's own macros matter only when there is a table that its functions must not read.
        guard try move() else { return refused }
        open += try definitions(builtIn: true)
        while try move() {}
        return refused
    }

    // MARK: - Definitions in the catalog

    private struct Definition {
        let id: Int
        let place: Place
        let name: String
        let isMacro: Bool
        let isBuiltIn: Bool
        /// The definition as a query, or nil when DuckDB does not give it.
        let query: String?
    }

    private func definitions(builtIn: Bool) throws -> [Definition] {
        try connection.textRows("""
            SELECT 'view', view_name, sql, database_name, schema_name FROM system.main.duckdb_views()
            WHERE (database_name = 'system') = \(builtIn)
            UNION ALL
            SELECT 'table', table_name, sql, database_name, schema_name FROM system.main.duckdb_tables()
            WHERE (database_name = 'system') = \(builtIn)
            UNION ALL
            SELECT function_type, function_name, macro_definition, database_name, schema_name FROM system.main.duckdb_functions()
            WHERE function_type IN ('macro', 'table_macro') AND (database_name = 'system') = \(builtIn)
            """).enumerated().compactMap { index, row in
                let text = row[2] ?? ""
                let query: String?
                switch row[0] {
                case "view": query = Self.queryOfView(text)
                case "table":
                    guard let expressions = Self.generatedColumns(ofTable: text) else { return nil }
                    query = "SELECT \(expressions)"
                case "macro": query = "SELECT \(text)"
                default: query = text
                }
                return Definition(
                    id: builtIn ? -1 - index : index, place: Place(database: row[3], schema: row[4]), name: QueryParser.folded(row[1] ?? ""),
                    isMacro: row[0] != "view" && row[0] != "table", isBuiltIn: builtIn, query: query)
            }
    }

    /// The query in a `CREATE VIEW` as DuckDB writes it: `CREATE VIEW name (columns) AS query;`.
    private static func queryOfView(_ sql: String) -> String? {
        let text = Array(sql.utf8), end = Array(" AS ".utf8)
        var quoted = false
        for (index, byte) in text.enumerated() {
            if byte == UInt8(ascii: "\"") { quoted.toggle() }
            if !quoted, text[index...].starts(with: end) {
                return String(decoding: text[(index + end.count)...], as: UTF8.self)
            }
        }
        return nil
    }

    /// The expressions of the generated columns in a `CREATE TABLE` as DuckDB writes it, separated by commas, or nil when
    /// there are none. Its other expressions, such as `DEFAULT nextval('…')`, do not run when the table is read.
    private static func generatedColumns(ofTable sql: String) -> String? {
        let text = Array(sql.utf8), start = Array(" GENERATED ALWAYS AS(".utf8)
        var expressions: [String] = []
        var quote: UInt8?
        var depth = 0
        var opened: (index: Int, depth: Int)?
        for (index, byte) in text.enumerated() {
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "'") || byte == UInt8(ascii: "\"") {
                quote = byte
            } else if byte == UInt8(ascii: "(") {
                depth += 1
                if opened == nil, text[...index].reversed().starts(with: start.reversed()) { opened = (index + 1, depth) }
            } else if byte == UInt8(ascii: ")") {
                if let begin = opened, begin.depth == depth {
                    expressions.append("(" + String(decoding: text[begin.index..<index], as: UTF8.self) + ")")
                    opened = nil
                }
                depth -= 1
            }
        }
        return expressions.isEmpty ? nil : expressions.joined(separator: ", ")
    }
}

/// A schema of a database.
struct Place: Hashable {
    let database: String
    let schema: String

    init(database: String?, schema: String?) {
        self.database = QueryParser.folded(database ?? "")
        self.schema = QueryParser.folded(schema ?? "")
    }
}

/// Where DuckDB looks for a name without a schema.
struct SearchPath {
    let current: Place
    /// The setting as a text; the names in it are not taken apart, only looked for.
    private let setting: String

    init(of connection: Connection) throws {
        let row = try connection.textRows("""
            SELECT system.main.current_database()::VARCHAR, system.main.current_schema()::VARCHAR,
                (SELECT value::VARCHAR FROM system.main.duckdb_settings() WHERE name = 'search_path')
            """)[0]
        current = Place(database: row[0], schema: row[1])
        setting = QueryParser.folded(row[2] ?? "").replacingOccurrences(of: "\"\"", with: "\"", options: .literal)
    }

    /// Whether `name` can mean something in `place`. When it is not certain, the answer is yes, as for a name without a
    /// schema in a definition: DuckDB looks for it in the schema of the definition, or of the one that uses it.
    func canReach(_ place: Place, by name: QueryName, inDefinition: Bool = false) -> Bool {
        if !name.catalog.isEmpty { return name.catalog == place.database && name.schema == place.schema }
        if !name.schema.isEmpty { return name.schema == place.schema || name.schema == place.database }
        return inDefinition || ((["temp", current.database].contains(place.database) || isInSetting(place.database))
            && (["main", current.schema].contains(place.schema) || isInSetting(place.schema)))
    }

    /// How early DuckDB looks in a place that it can reach by a name without a schema.
    func rank(_ place: Place) -> Int {
        if place.database == "temp" { return 0 }
        if place == current { return 1 }
        return isInSetting(place.schema) ? 2 : 3
    }

    private func isInSetting(_ name: String) -> Bool { setting.range(of: name, options: .literal) != nil }
}
