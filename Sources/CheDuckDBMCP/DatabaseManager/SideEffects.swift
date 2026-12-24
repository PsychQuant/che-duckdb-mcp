import DuckDB
import Foundation

/// Keeps a query from calling functions with side effects.
///
/// DuckDB decides what a name means, not this code: while the query runs, a temporary macro has the name of each of these
/// functions. DuckDB looks for a name in the temporary schema first, so it finds the macro wherever the name comes from:
/// the query, a view, another macro, a generated column, a name put together while the query runs, or DuckDB itself.
/// The macro takes arguments that nobody passes, so DuckDB refuses the call while it plans, before any argument runs.
///
/// Two things pass by the macros. `findBypasses` finds them, and what uses them is refused:
/// - a function that is named with its schema, as in `system.main.nextval('s')`;
/// - a view whose definition DuckDB does not give, which could do that unseen.
struct SideEffects {
    /// Functions of the pinned engine that change data, the engine, the session or files. When duckdb-swift is upgraded, a
    /// test fails until the functions that are new in the engine have been reviewed.
    static let functions: Set<String> = [
        "enable_profiling", "disable_profiling", "enable_logging", "disable_logging", "truncate_duckdb_logs", "write_log",
        "checkpoint", "force_checkpoint", "setseed", "nextval",
    ]
    /// Functions that run or plan a statement they get as a text, in which a function can be named with its schema.
    static let functionsOfStatements: Set<String> = ["query", "json_execute_serialized_sql", "json_serialize_plan"]
    /// Functions that read or plan the table or view whose name they get as a text. They matter only when there is a bypass.
    static let functionsOfTableNames: Set<String> = ["query_table", "pragma_show", "pragma_table_info"]
    /// Parameters of `read_csv` that keep rejected lines in temporary tables. These go away with the transaction, unless it
    /// is the user's.
    static let parametersForRejectedLines: Set<String> = ["store_rejects", "rejects_table", "rejects_scan"]

    /// Those of all these functions that are not called in `FROM`. DuckDB keeps the two kinds apart, also for macros.
    static let scalarFunctions: Set<String> = ["write_log", "setseed", "nextval", "json_serialize_plan"]

    private let connection: Connection
    /// Whether the query runs in a transaction the user opened, which is not read-only.
    private let inUserTransaction: Bool
    /// The names of the views, macros and tables that lead past the macros, with the reason. A name counts in every schema.
    private let bypasses: [String: String]

    /// Reads the catalog, so it has to be made in the transaction in which it is used.
    init(connection: Connection, inUserTransaction: Bool) throws {
        self.connection = connection
        self.inUserTransaction = inUserTransaction
        bypasses = try Self.findBypasses(on: connection, inUserTransaction: inUserTransaction)
    }

    // MARK: - Macros in place of the functions

    /// The first argument of the macros, by which their error is recognized.
    private static let argument = "needs_db_execute"
    private static let macroArguments = ([argument] + (2...9).map { "argument\($0)" }).joined(separator: ", ")

    /// Runs `body` while the functions with side effects cannot be called.
    func block<Result>(_ body: () throws -> Result) throws -> Result {
        let names = Self.functions.union(Self.functionsOfStatements).union(bypasses.isEmpty ? [] : Self.functionsOfTableNames)
        var macros = names.sorted().map { (name: "\"\($0)\"", isScalar: Self.scalarFunctions.contains($0)) }
        if inUserTransaction {
            // A macro of the user with such a name already takes the place of the function.
            let own = Set(try connection.textRows("""
                SELECT function_name, function_type FROM system.main.duckdb_functions() WHERE database_name = 'temp'
                """).map { [QueryParser.folded($0[0] ?? ""), $0[1]] })
            macros.removeAll { own.contains([String($0.name.dropFirst().dropLast()), $0.isScalar ? "macro" : "table_macro"]) }
        }
        try connection.execute(macros.map {
            "CREATE OR REPLACE TEMP MACRO \($0.name)(\(Self.macroArguments)) AS \($0.isScalar ? "" : "TABLE SELECT ")NULL;"
        }.joined())
        defer {
            // The other transactions are rolled back. After an error that ended the transaction this fails, and the macros
            // go away with it.
            if inUserTransaction {
                try? connection.execute(macros.map { "DROP MACRO \($0.isScalar ? "" : "TABLE ")temp.main.\($0.name);" }.joined())
            }
        }
        return try body()
    }

    /// The refusal when `message` is DuckDB's error for a call of one of the macros.
    static func refusal(for message: String) -> DatabaseError? {
        guard message.contains("(\(argument), "), let start = message.range(of: "Macro ", options: .literal) else { return nil }
        let name = message[start.upperBound...].prefix { $0 != "(" }
        return .queryNotAllowed("The statement leads to \(name)(), by itself or through a view, a macro or a generated column. "
            + reason(for: String(name)))
    }

    private static func reason(for function: String) -> String {
        if functionsOfStatements.contains(function) {
            return "\(function)() gets its statement as a text, so it cannot be checked. Write the statement itself, or use db_execute."
        }
        if functionsOfTableNames.contains(function) {
            return "\(function)() gets the name of its table as a text, and this database has something that cannot be checked. Name the table in FROM, or use db_execute."
        }
        return "\(function)() changes data, the session, the engine or its files. Use db_execute."
    }

    // MARK: - What passes by the macros

    /// Throws when the query uses something that the macros cannot stop.
    func check(_ query: String) throws {
        let text = QueryParser.folded(query)
        let names = Self.functions.union(Self.functionsOfStatements).union(bypasses.isEmpty ? [] : Self.functionsOfTableNames)
        let parameters = inUserTransaction ? Self.parametersForRejectedLines : []
        // Only DuckDB's parser decides. A text without any of the words is not worth parsing. In `U&"…"` a name can be
        // written with escapes.
        guard !bypasses.isEmpty || names.union(parameters).union(["u&"]).contains(where: { text.contains($0) }) else { return }
        guard let parsed = try QueryParser.names(in: [query])[0] else {
            throw DatabaseError.queryNotAllowed("DuckDB's parser could not take the query apart. Use db_execute.")
        }
        if let function = parsed.functions.first(where: names.contains) {
            throw DatabaseError.queryNotAllowed(Self.reason(for: function))
        }
        if let parameter = parsed.parameters.first(where: parameters.contains) {
            throw DatabaseError.queryNotAllowed("\(parameter) keeps a table, and the open transaction is not rolled back after the query. Use db_execute.")
        }
        guard !bypasses.isEmpty else { return }
        if let name = parsed.tables.union(parsed.functions).first(where: { bypasses[$0] != nil }), let reason = bypasses[name] {
            throw DatabaseError.queryNotAllowed("\(reason) Use db_execute.")
        }
        let ownNames = try connection.textRows("""
            SELECT function_name FROM system.main.duckdb_functions() WHERE database_name = 'system'
            UNION SELECT view_name FROM system.main.duckdb_views() WHERE database_name = 'system'
            """).map { QueryParser.folded($0[0] ?? "") }
        if let name = ownNames.first(where: { bypasses[$0] != nil }), let reason = bypasses[name] {
            throw DatabaseError.queryNotAllowed("""
                DuckDB has a function or view of its own with the name \(name) and can use it in any statement, and it would \
                take the one in this database. \(reason) Use db_execute.
                """)
        }
    }

    private static func findBypasses(on connection: Connection, inUserTransaction: Bool) throws -> [String: String] {
        let functions = Self.functions.union(functionsOfStatements)
        let parameters = inUserTransaction ? parametersForRejectedLines : []
        // Most databases have no such definition, and then nothing is parsed.
        let withSchema = "\\.\\s*\"?(\(functions.sorted().joined(separator: "|")))"
        let pattern = ([withSchema] + parameters.sorted()).joined(separator: "|")
        guard try !definitions(on: connection, matching: pattern).isEmpty else { return [:] }

        var found: [String: String] = [:]
        func add(_ definition: Definition, _ reason: String) {
            found[definition.name] = reason
            // `ATTACH` can give a database a default table, which is read by the name of the database.
            if !definition.isMacro { found[definition.database] = reason }
        }
        let all = try definitions(on: connection, matching: nil)
        var open: [(definition: Definition, names: QueryParser.Names)] = []
        for (definition, names) in zip(all, try QueryParser.names(in: all.map { $0.query ?? "" })) {
            if let function = names?.functionsWithSchema.first(where: functions.contains) {
                add(definition, "The definition of \(definition.name) names \(function)() with its schema.")
            } else if let parameter = names?.parameters.first(where: parameters.contains) {
                add(definition, "\(definition.name) uses \(parameter), which keeps a table, and the open transaction is not rolled back after the query.")
            } else if let names {
                open.append((definition, names))
            } else {
                add(definition, "DuckDB does not give the definition of \(definition.name), so it cannot be checked.")
            }
        }
        guard !found.isEmpty else { return [:] }
        // What uses one of them leads there too, and so may what names one of these functions with its schema.
        func reason(_ names: QueryParser.Names) -> String? {
            if let function = names.functionsWithSchema.first(where: functionsOfTableNames.contains) {
                return "A definition names \(function)() with its schema, and this database has something that cannot be checked."
            }
            return names.tables.union(names.functions).lazy.compactMap { found[$0] }.first
        }
        while let index = open.firstIndex(where: { reason($0.names) != nil }) {
            let (definition, names) = open.remove(at: index)
            if let reason = reason(names) { add(definition, reason) }
        }
        return found
    }

    // MARK: - Definitions in the catalog

    private struct Definition {
        let kind: String
        /// The name, and the one of its database, with A-Z as a-z.
        let name: String
        let database: String
        /// The definition as DuckDB gives it.
        let sql: String

        var isMacro: Bool { kind != "view" && kind != "table" }

        /// The definition as a query, or nil when DuckDB does not give it.
        var query: String? {
            switch kind {
            case "view": SideEffects.queryOfView(sql)
            case "table": "SELECT \(SideEffects.generatedColumns(ofTable: sql))"
            case "macro": "SELECT \(sql)"
            default: sql
            }
        }
    }

    /// The views, macros and tables of the user that DuckDB does not give the SQL of or whose SQL matches `pattern`; all of
    /// them without a pattern, except tables that have no generated columns.
    private static func definitions(on connection: Connection, matching pattern: String?) throws -> [Definition] {
        let condition = pattern.map { "sql IS NULL OR sql = '' OR system.main.regexp_matches(sql, '\($0)', 'i')" } ?? "true"
        return try connection.textRows("""
            SELECT kind, name, database_name, sql FROM (
                SELECT 'view' AS kind, view_name AS name, database_name, sql
                    FROM system.main.duckdb_views()
                UNION ALL SELECT 'table', table_name, database_name, sql FROM system.main.duckdb_tables()
                    WHERE system.main.contains(sql, ' GENERATED ALWAYS AS(')
                UNION ALL SELECT function_type, function_name, database_name, macro_definition FROM system.main.duckdb_functions()
                    WHERE function_type = 'macro' OR function_type = 'table_macro')
            WHERE database_name <> 'system' AND (\(condition))
            """).map {
                Definition(kind: $0[0] ?? "", name: QueryParser.folded($0[1] ?? ""), database: QueryParser.folded($0[2] ?? ""), sql: $0[3] ?? "")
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

    /// The expressions of the generated columns in a `CREATE TABLE` as DuckDB writes it, separated by commas. Its other
    /// expressions, such as `DEFAULT nextval('…')`, do not run when the table is read.
    private static func generatedColumns(ofTable sql: String) -> String {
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
        return expressions.joined(separator: ", ")
    }
}
