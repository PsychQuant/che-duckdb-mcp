import Foundation
import MCP

/// The JSON answers that the server puts together itself. All of it goes through the encoder, so that text of the user, such
/// as a path with a quotation mark, is escaped.
enum ToolResponse {
    static func json(_ fields: [String: Value]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(fields), as: UTF8.self)
    }

    static func connected(_ info: ConnectionInfo) throws -> String {
        try json([
            "success": true,
            "message": "Connected successfully",
            "path": info.path.map(Value.string) ?? .null,
            "is_in_memory": .bool(info.isInMemory),
            "is_read_only": .bool(info.isReadOnly),
        ])
    }

    static func functionNotFound(_ name: String) throws -> String {
        try json(["error": "Function not found", "function_name": .string(name), "suggestion": searchDocs])
    }

    static func syntaxNotFound(_ statement: String) throws -> String {
        try json(["error": "SQL syntax not found", "statement": .string(statement), "suggestion": searchDocs])
    }

    private static let searchDocs: Value = "Try searching with search_docs for related documentation"
}
