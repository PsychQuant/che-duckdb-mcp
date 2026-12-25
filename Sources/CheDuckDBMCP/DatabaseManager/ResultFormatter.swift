import Foundation

/// Formats query results in various output formats
public struct ResultFormatter {

    /// Output format options
    public enum Format: String, Codable, Sendable {
        case json
        case markdown
        case csv
    }

    public init() {}

    /// Format a query result set
    /// - Parameters:
    ///   - result: Query result set
    ///   - format: Output format
    /// - Returns: Formatted string
    public func format(_ result: QueryResultSet, as format: Format) -> String {
        switch format {
        case .json:
            return formatAsJSON(result)
        case .markdown:
            return formatAsMarkdown(result)
        case .csv:
            return formatAsCSV(result)
        }
    }

    // MARK: - Types

    private static let integerTypes: Set<String> = [
        "TINYINT", "SMALLINT", "INTEGER", "BIGINT", "HUGEINT", "UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT", "UHUGEINT", "BIGNUM",
    ]

    private static func isNumber(_ type: String) -> Bool {
        integerTypes.contains(type) || type == "FLOAT" || type == "DOUBLE" || type.hasPrefix("DECIMAL(")
    }

    // MARK: - JSON Format

    /// One line for each row. Written here and not by `JSONSerialization`, which rounds long numbers and ends the process at
    /// an infinite one.
    private func formatAsJSON(_ result: QueryResultSet) -> String {
        guard !result.rows.isEmpty else { return "[]" }
        let names = result.columns.map(Self.jsonText)
        let lines = result.rows.map { row in
            "  {" + zip(names, zip(row, result.types)).map { "\($0): \(Self.jsonValue($1.0, type: $1.1))" }.joined(separator: ", ") + "}"
        }
        return "[\n" + lines.joined(separator: ",\n") + "\n]"
    }

    private static func jsonValue(_ text: String?, type: String) -> String {
        guard let text else { return "null" }
        if type == "BOOLEAN" { return text }
        // JSON has no infinite numbers and no NaN, and those are the ones that do not end with a digit.
        guard isNumber(type), text.utf8.last.map((UInt8(ascii: "0")...UInt8(ascii: "9")).contains) == true else { return jsonText(text) }
        // DuckDB writes a decimal without digits before the point as `.05`.
        if text.hasPrefix(".") { return "0" + text }
        return text.hasPrefix("-.") ? "-0" + text.dropFirst() : text
    }

    private static func jsonText(_ text: String) -> String {
        var json = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": json += "\\\""
            case "\\": json += "\\\\"
            case "\n": json += "\\n"
            case "\r": json += "\\r"
            case "\t": json += "\\t"
            case "\u{0}"..."\u{1F}": json += String(format: "\\u%04x", scalar.value)
            default: json.unicodeScalars.append(scalar)
            }
        }
        return json + "\""
    }

    // MARK: - Markdown Format

    private func formatAsMarkdown(_ result: QueryResultSet) -> String {
        guard !result.columns.isEmpty else {
            return "_No columns_"
        }

        guard !result.rows.isEmpty else {
            return formatMarkdownHeader(result.columns) + (result.hasMoreRows ? "\n_Showing no rows; there are some_" : "\n_No rows_")
        }

        var lines: [String] = []

        // Calculate column widths
        var widths: [Int] = result.columns.map { $0.count }
        for row in result.rows {
            for (idx, cell) in row.enumerated() {
                let len = (cell ?? Self.markdownNull).count
                widths[idx] = max(widths[idx], len)
            }
        }

        // Header row
        let header = "| " + result.columns.enumerated().map { idx, col in
            Self.padded(col, to: widths[idx])
        }.joined(separator: " | ") + " |"
        lines.append(header)

        // Separator row with alignment hints
        let separator = "|" + widths.enumerated().map { idx, width in
            if Self.isNumber(result.types[idx]) {
                return String(repeating: "-", count: width + 1) + ":"
            } else {
                return String(repeating: "-", count: width + 2)
            }
        }.joined(separator: "|") + "|"
        lines.append(separator)

        // Data rows
        for row in result.rows {
            let dataRow = "| " + row.enumerated().map { idx, cell in
                Self.padded(cell ?? Self.markdownNull, to: widths[idx])
            }.joined(separator: " | ") + " |"
            lines.append(dataRow)
        }

        // Add row count info
        if result.hasMoreRows {
            lines.append("")
            lines.append("_Showing the first \(result.rowCount) rows; there are more_")
        }

        return lines.joined(separator: "\n")
    }

    private static let markdownNull = "*NULL*"

    /// `padding(toLength:)` counts in another way and cuts a text with an emoji.
    private static func padded(_ text: String, to width: Int) -> String {
        text + String(repeating: " ", count: max(0, width - text.count))
    }

    private func formatMarkdownHeader(_ columns: [String]) -> String {
        let header = "| " + columns.joined(separator: " | ") + " |"
        let separator = "|" + columns.map { _ in "---" }.joined(separator: "|") + "|"
        return header + "\n" + separator
    }

    // MARK: - CSV Format

    private func formatAsCSV(_ result: QueryResultSet) -> String {
        var lines: [String] = []

        // Header row
        lines.append(result.columns.map { escapeCSV($0) }.joined(separator: ","))

        // Data rows
        for row in result.rows {
            let csvRow = row.map { $0.map(escapeCSV) ?? "" }.joined(separator: ",")
            lines.append(csvRow)
        }

        return lines.joined(separator: "\n")
    }

    /// Like DuckDB, an empty text is written as `""` and `NULL` as nothing.
    private func escapeCSV(_ value: String) -> String {
        // Bytes, because Swift sees a carriage return and a line feed as one character.
        guard value.isEmpty || value.utf8.contains(where: { ",\"\n\r".utf8.contains($0) }) else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal))\""
    }
}

// MARK: - Convenience Extensions

extension QueryResultSet {
    /// Format result as JSON
    public func asJSON() -> String {
        ResultFormatter().format(self, as: .json)
    }

    /// Format result as Markdown
    public func asMarkdown() -> String {
        ResultFormatter().format(self, as: .markdown)
    }

    /// Format result as CSV
    public func asCSV() -> String {
        ResultFormatter().format(self, as: .csv)
    }
}
