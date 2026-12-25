import DuckDB
import Foundation

/// Keeps a query from calling functions with side effects.
///
/// DuckDB decides what a name means, not this code: while the query runs, a temporary macro has the name of each of these
/// functions. DuckDB looks for a name in the temporary schema first, so it finds the macro wherever the name comes from:
/// the query, a view, another macro, a generated column, a name put together while the query runs, or DuckDB itself.
/// The macro takes arguments that nobody passes, so DuckDB refuses the call while it plans, before any argument runs.
///
/// Two things pass by the macros. `check` finds the first in the query and `findBypasses` both in the definitions of the
/// database, and what uses them is refused:
/// - a function that is named with its schema, as in `system.main.nextval('s')`;
/// - a view whose definition DuckDB does not give, which could do that unseen.
///
/// What leads to a definition is found by names in the parsed text. A name in a text, as in `query_table('v')`, is not seen
/// there, so where there is such a definition the functions that take one are blocked as well.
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

    /// Those of all these functions that are not called in `FROM`. DuckDB keeps the two kinds apart, also for macros.
    static let scalarFunctions: Set<String> = ["write_log", "setseed", "nextval", "json_serialize_plan"]

    private let connection: Connection
    /// Whether the query runs in a transaction the user opened, which is not read-only.
    private let inUserTransaction: Bool
    private let bypasses: Bypasses

    /// Reads the catalog, so it has to be made in the transaction in which it is used.
    init(connection: Connection, inUserTransaction: Bool) throws {
        self.connection = connection
        self.inUserTransaction = inUserTransaction
        bypasses = try Self.findBypasses(on: connection)
    }

    // MARK: - Macros in place of the functions

    /// The first argument of the macros, by which their error is recognized.
    private static let argument = "needs_db_execute"
    private static let macroArguments = ([argument] + (2...9).map { "argument\($0)" }).joined(separator: ", ")

    /// The functions that a query must not call.
    private var names: Set<String> {
        Self.functions.union(Self.functionsOfStatements).union(bypasses.isEmpty ? [] : Self.functionsOfTableNames)
    }

    /// Runs `body` while these functions cannot be called.
    func block<Result>(_ body: () throws -> Result) throws -> Result {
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
        let (reason, advice) = refusal(of: String(name))
        return .queryNotAllowed("The statement leads to \(name)(), by itself or through a view, a macro or a generated column. \(reason)", advice: advice)
    }

    /// Why a function is refused, and what to do instead in a query.
    private static func refusal(of function: String) -> (reason: String, advice: String) {
        if functionsOfStatements.contains(function) {
            return ("\(function)() gets its statement as a text, so it cannot be checked.", "Write the statement itself, or use db_execute.")
        }
        if functionsOfTableNames.contains(function) {
            return ("\(function)() gets the name of its table as a text, and this database has something that cannot be checked.",
                "Name the table in FROM, or use db_execute.")
        }
        return ("\(function)() changes data, the session, the engine or its files.", "Use db_execute.")
    }

    // MARK: - What passes by the macros

    /// What leads past the macros, by its name, with the reason. A name counts in every schema. DuckDB looks for functions
    /// apart from tables and views, so the two are kept apart here too.
    private struct Bypasses {
        var macros: [String: String] = [:]
        var tablesAndViews: [String: String] = [:]
        /// `ATTACH` can give a database a default table, which is read by the name of the database.
        var databases: [String: String] = [:]

        var isEmpty: Bool { macros.isEmpty && tablesAndViews.isEmpty }

        mutating func add(_ definition: Definition, _ reason: String) {
            if definition.isMacro {
                macros[definition.name] = reason
            } else {
                tablesAndViews[definition.name] = reason
                databases[definition.database] = reason
            }
        }

        /// The reason to refuse a query or a definition in which these names are.
        func reason(for names: QueryParser.Names) -> String? {
            names.functions.lazy.compactMap { macros[$0] }.first
                ?? names.tables.lazy.compactMap { tablesAndViews[$0] ?? databases[$0] }.first
        }
    }

    /// Throws when the query uses something that the macros cannot stop.
    func check(_ query: String) throws {
        let text = QueryParser.folded(query)
        // Only DuckDB's parser decides. A text without any of the words is not worth parsing. In `U&"…"` a name can be
        // written with escapes.
        guard !bypasses.isEmpty || names.union(["u&"]).contains(where: { text.contains($0) }) else { return }
        guard let parsed = try QueryParser.names(in: [query])[0] else {
            throw DatabaseError.queryNotAllowed("DuckDB's parser could not take the query apart.")
        }
        if let function = parsed.functionsWithSchema.first(where: names.contains) {
            let (reason, advice) = Self.refusal(of: function)
            throw DatabaseError.queryNotAllowed(reason, advice: advice)
        }
        guard !bypasses.isEmpty else { return }
        if let reason = bypasses.reason(for: parsed) {
            // Only for the message. A common table expression is not told apart from a table or view with its name.
            let table = parsed.tables.first { bypasses.tablesAndViews[$0] ?? bypasses.databases[$0] != nil }
            let advice = table.map { "If \($0) is a common table expression in the statement, give it another name. Otherwise use db_execute." }
            throw DatabaseError.queryNotAllowed(reason, advice: advice ?? "Use db_execute.")
        }
        let ownNames = try connection.textRows("""
            SELECT 'function', function_name FROM system.main.duckdb_functions() WHERE database_name = 'system'
            UNION SELECT 'view', view_name FROM system.main.duckdb_views() WHERE database_name = 'system'
            """)
        for row in ownNames {
            // DuckDB looks for the name of a database last, so that never stands in for a view of its own.
            let name = QueryParser.folded(row[1] ?? "")
            guard let reason = row[0] == "view" ? bypasses.tablesAndViews[name] : bypasses.macros[name] else { continue }
            throw DatabaseError.queryNotAllowed("""
                DuckDB has a \(row[0] ?? "") of its own with the name \(name) and can use it in any statement, and it would \
                take the one in this database. \(reason)
                """)
        }
    }

    private static func findBypasses(on connection: Connection) throws -> Bypasses {
        let functions = Self.functions.union(functionsOfStatements)
        var found = Bypasses()
        // Most databases have no such definition, and then nothing is parsed.
        let withSchema = "\\.\\s*\"?(\(functions.sorted().joined(separator: "|")))"
        guard try !definitions(on: connection, matching: withSchema).isEmpty else { return found }

        let all = try definitions(on: connection, matching: nil)
        var open: [(definition: Definition, names: QueryParser.Names)] = []
        for (definition, names) in zip(all, try QueryParser.names(in: all.map { $0.query ?? "" })) {
            if let function = names?.functionsWithSchema.first(where: functions.contains) {
                found.add(definition, "The definition of \(definition.name) names \(function)() with its schema.")
            } else if let names {
                open.append((definition, names))
            } else {
                found.add(definition, "DuckDB does not give the definition of \(definition.name), so it cannot be checked.")
            }
        }
        guard !found.isEmpty else { return found }
        // What uses one of them leads there too, and so may what names one of these functions with its schema.
        func reason(_ names: QueryParser.Names) -> String? {
            if let function = names.functionsWithSchema.first(where: functionsOfTableNames.contains) {
                return "A definition names \(function)() with its schema, and this database has something that cannot be checked."
            }
            return found.reason(for: names)
        }
        while let index = open.firstIndex(where: { reason($0.names) != nil }) {
            let (definition, names) = open.remove(at: index)
            if let reason = reason(names) { found.add(definition, reason) }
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
            case "table": SideEffects.generatedColumns(ofTable: sql).map { "SELECT \($0)" }
            case "macro": "SELECT \(sql)"
            default: sql
            }
        }
    }

    /// The views, macros and tables of the user that DuckDB does not give the SQL of or whose SQL matches `pattern`; all of
    /// them without a pattern, except tables whose SQL does not have the words for a generated column.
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

    /// The expressions of the generated columns in a `CREATE TABLE` as DuckDB writes it, separated by commas, or `NULL` when
    /// the words for one are only in a text. Its other expressions, such as `DEFAULT nextval('…')`, do not run when the
    /// table is read. Nil when a quotation mark or a parenthesis is not closed.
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
        guard quote == nil, opened == nil else { return nil }
        return expressions.isEmpty ? "NULL" : expressions.joined(separator: ", ")
    }
}
