import DuckDB
import Foundation

/// Finds the functions with side effects a query leads to, by their names in the parsed query and in the definitions of
/// the views, macros and generated columns of the database.
///
/// Names are used, not DuckDB's plan: a plan can differ from the one that runs later, by chance (`random()`), because a
/// function sees the text it runs in (`current_query()`), or because the optimizer dropped a branch. And planning is not
/// free of side effects: the arguments of table functions run then, so `range(nextval('s'))` moves the sequence before a
/// read-only transaction refuses it.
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
        guard let names = try parsedNames(in: [query])[0] else {
            throw DatabaseError.queryNotAllowed("DuckDB's parser could not take the query apart. Use db_execute.")
        }
        let refused = try refusedNames()
        if let cause = refused.cause(in: names) {
            throw DatabaseError.queryNotAllowed(cause.message)
        }
        // DuckDB itself calls built-in functions: for operators, SUMMARIZE, file names, current_date and more. It then takes
        // a macro of the user with that name.
        let macros = refused.functions.filter { $0.value.through != nil && !$0.value.isBuiltIn }
        guard !macros.isEmpty else { return }
        let builtIn = Set(try connection.textRows(
            "SELECT DISTINCT function_name FROM system.main.duckdb_functions() WHERE database_name = 'system'")
            .compactMap { $0[0].map(Self.folded) })
        if let (name, cause) = macros.first(where: { builtIn.contains($0.key) }) {
            throw DatabaseError.queryNotAllowed("""
                The database has a macro with the name of the built-in function \(name), which DuckDB can call in any query. \
                \(cause.message)
                """)
        }
    }

    // MARK: - Names that are refused

    private struct Cause {
        /// The function or parameter with side effects; nil when a definition cannot be read.
        let function: String?
        /// The view, macro or table that leads to it; nil when the query itself names it.
        var through: String?
        /// Whether a macro of DuckDB leads to it, not one of the user.
        var isBuiltIn = false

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
        var functions: [String: Cause]
        var tables: [String: Cause] = [:]

        /// Built-in definitions do not read the tables of the user, but can call their macros by accident of the name.
        func cause(in names: Names, withTables: Bool = true) -> Cause? {
            names.functions.lazy.compactMap { functions[$0] }.first
                ?? (withTables ? names.tables.lazy.compactMap { tables[$0] }.first : nil)
        }

        mutating func add(_ definition: Definition, _ cause: Cause) {
            let cause = Cause(function: cause.function, through: definition.name, isBuiltIn: definition.isBuiltIn)
            if definition.isMacro { functions[definition.name] = cause } else { tables[definition.name] = cause }
        }
    }

    private func refusedNames() throws -> RefusedNames {
        let direct = Self.functions.union(Self.functionsOfStatements)
            .union(inUserTransaction ? Self.parametersForRejectedLines : [])
        var refused = RefusedNames(functions: Dictionary(uniqueKeysWithValues: direct.map { ($0, Cause(function: $0)) }))
        var open = try definitions(builtIn: false)
        /// Moves the definitions that lead to a refused name to `refused`, and returns whether there were any.
        func move() throws -> Bool {
            // Only the parser decides. A definition that does not contain a name anywhere is not worth parsing.
            let functions = refused.functions.keys.map(Self.spelling), tables = refused.tables.keys.map(Self.spelling)
            let candidates = open.filter { definition in
                guard let text = definition.query.map({ Data(Self.folded($0).utf8) }) else { return true }
                return (functions + (definition.isBuiltIn ? [] : tables)).contains { text.range(of: $0) != nil }
            }
            let names = try parsedNames(in: candidates.map { $0.query ?? "" })
            var moved: Set<Int> = []
            for (definition, names) in zip(candidates, names) {
                let cause = names.map { refused.cause(in: $0, withTables: !definition.isBuiltIn) } ?? Cause(function: nil)
                guard let cause else { continue }
                refused.add(definition, cause)
                moved.insert(definition.id)
            }
            open.removeAll { moved.contains($0.id) }
            return !moved.isEmpty
        }
        // Most databases end here.
        guard try move() else { return refused }
        open += try definitions(builtIn: true)
        repeat {
            if !refused.tables.isEmpty {
                for function in Self.functionsOfTableNames { refused.functions[function] = Cause(function: function) }
            }
        } while try move()
        return refused
    }

    /// How a definition contains a name.
    private static func spelling(of name: String) -> Data {
        Data(name.replacingOccurrences(of: "\"", with: "\"\"", options: .literal).utf8)
    }

    // MARK: - Definitions in the catalog

    private struct Definition {
        let id: Int
        let name: String
        let isMacro: Bool
        let isBuiltIn: Bool
        /// The definition as a query, or nil when DuckDB does not give it.
        let query: String?
    }

    private func definitions(builtIn: Bool) throws -> [Definition] {
        try connection.textRows("""
            SELECT 'view', view_name, sql FROM system.main.duckdb_views() WHERE (database_name = 'system') = \(builtIn)
            UNION ALL
            SELECT 'table', table_name, sql FROM system.main.duckdb_tables() WHERE (database_name = 'system') = \(builtIn)
            UNION ALL
            SELECT function_type, function_name, macro_definition FROM system.main.duckdb_functions()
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
                    id: builtIn ? -1 - index : index, name: Self.folded(row[1] ?? ""), isMacro: row[0] != "view" && row[0] != "table", isBuiltIn: builtIn, query: query)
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

    // MARK: - Names in a parsed query

    /// Takes queries apart. A database of its own, because a macro in the user's database can stand in for every function
    /// and operator this uses.
    static let parser = Result {
        let configuration = Database.Configuration()
        try configuration.setValue("1", forKey: "threads")
        return try Database(store: .inMemory, configuration: configuration).connect()
    }

    private struct Names {
        var functions: Set<String> = []
        var tables: Set<String> = []
    }

    /// The names in each query, or nil for a text that DuckDB's parser cannot take apart.
    private func parsedNames(in queries: [String]) throws -> [Names?] {
        // The last column is the first argument of a function when it is written out as a text or a number.
        let texts = try Self.parser.get().textRows("""
            SELECT query.key, part.key::VARCHAR, part.atom::VARCHAR,
                json_extract_string(query.parsed, part.path || '.children[0].value.value')
            FROM (SELECT key::VARCHAR AS key, json_serialize_sql(json_extract_string(value, '$')) AS parsed
                    FROM json_each($1::VARCHAR)) AS query,
                json_tree(query.parsed) AS part
            WHERE part.type = 'VARCHAR' AND (part.key IN ('error_type', 'function_name', 'table_name', 'alias')
                OR ends_with(part.path, '.column_names'))
            """, text: String(decoding: JSONEncoder().encode(queries), as: UTF8.self))
        var names: [Names?] = queries.map { $0.isEmpty ? nil : Names() }
        for row in texts {
            guard let index = row[0].flatMap(Int.init), let json = row[2] else { continue }
            let text = Self.folded(try JSONDecoder().decode(String.self, from: Data(json.utf8)))
            switch row[1] {
            case "error_type": names[index] = nil
            case "function_name":
                if Self.functionsOfTableNames.contains(text), let table = row[3],
                    table.utf8.allSatisfy({ $0 < 128 && $0 != UInt8(ascii: "\"") }) {
                    names[index]?.tables.insert(Self.folded(table.split(separator: ".").last.map(String.init) ?? table))
                } else {
                    names[index]?.functions.insert(text)
                }
            case "table_name": names[index]?.tables.insert(text)
            default:
                // The parser has the name of a parameter as a column (`name = value`) or as an alias (`name := value`).
                if Self.parametersForRejectedLines.contains(text) { names[index]?.functions.insert(text) }
            }
        }
        return names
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
