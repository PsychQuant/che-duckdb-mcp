import Foundation

/// Reads the words that DuckDB's parser does not take apart for us: the start of an `EXPLAIN`, and a `PRAGMA`. What it finds
/// is checked like any other text, and a form it does not know is refused.
struct StatementText {
    /// Bytes, because Swift sees an apostrophe with a combining character as one character that is not an apostrophe.
    private let text: [UInt8]
    private var position = 0

    init(_ sql: String) { text = Array(sql.utf8) }

    /// The parts of an `EXPLAIN`, or nil when the text is not one.
    static func explain(_ sql: String) -> (isAnalyze: Bool, options: String, explained: String)? {
        var text = StatementText(sql)
        while text.take(";") {}
        guard text.take(word: ["explain"]) != nil else { return nil }
        let isAnalyze = text.take(word: ["analyze", "analyse"]) != nil
        let options = text.takeOptions() ?? ""
        text.skipBlanks()
        return (isAnalyze, options, text.rest)
    }

    /// The name of a `PRAGMA` and its argument as a text in SQL. Nil when the text is not a `PRAGMA`; the name is nil when it
    /// has a form that is not known here.
    static func pragma(_ sql: String) -> (name: String?, argument: String)? {
        var text = StatementText(sql)
        while text.take(";") {}
        guard text.take(word: ["pragma"]) != nil else { return nil }
        guard let name = text.takeWord() ?? text.takeQuotedName() else { return (nil, "") }
        var argument = ""
        if text.take("(") {
            guard let taken = text.takeArgument(), text.take(")") else { return (nil, "") }
            argument = taken
        } else if text.take("=") {
            guard let taken = text.takeArgument() else { return (nil, "") }
            argument = taken
        }
        while text.take(";") {}
        text.skipBlanks()
        return (text.rest.isEmpty ? name.lowercased() : nil, argument)
    }

    /// The text without the semicolons at its end, so that it can stand in parentheses.
    static func withoutTerminator(_ sql: String) -> String {
        String(decoding: sql.utf8.reversed().drop { isBlank($0) || $0 == UInt8(ascii: ";") }.reversed(), as: UTF8.self)
    }

    // MARK: - Reading

    private var rest: String { String(decoding: text[position...], as: UTF8.self) }

    private func starts(with start: String) -> Bool { text[position...].starts(with: start.utf8) }

    private static func isBlank(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }

    private static func isWord(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
            UInt8(ascii: "_"), 0x80...: true
        default: false
        }
    }

    /// Skips blanks and comments; a comment between `/*` and `*/` can have others in it.
    private mutating func skipBlanks() {
        while position < text.count {
            if Self.isBlank(text[position]) {
                position += 1
            } else if starts(with: "--") {
                position = text[position...].firstIndex { $0 == 0x0A || $0 == 0x0D } ?? text.count
            } else if starts(with: "/*") {
                let start = position
                var depth = 0
                repeat {
                    if starts(with: "/*") { depth += 1; position += 2 }
                    else if starts(with: "*/") { depth -= 1; position += 2 }
                    else { position += 1 }
                } while depth > 0 && position < text.count
                guard depth == 0 else { position = start; return }
            } else {
                return
            }
        }
    }

    private mutating func take(_ mark: String) -> Bool {
        skipBlanks()
        guard starts(with: mark) else { return false }
        position += mark.utf8.count
        return true
    }

    private mutating func takeWord() -> String? {
        skipBlanks()
        let word = text[position...].prefix(while: Self.isWord)
        guard !word.isEmpty else { return nil }
        position += word.count
        return String(decoding: word, as: UTF8.self)
    }

    /// Takes the next word if it is one of `words`.
    private mutating func take(word words: [String]) -> String? {
        let start = position
        if let word = takeWord(), words.contains(word.lowercased()) { return word }
        position = start
        return nil
    }

    /// Takes a text in quotation marks, with the marks. Two marks in it stand for one.
    private mutating func takeQuoted(_ mark: String) -> String? {
        let start = position
        guard take(mark) else { return nil }
        let begin = position - 1, quote = mark.utf8.first
        while let end = text[position...].firstIndex(where: { $0 == quote }) {
            position = end + 1
            guard position < text.count, text[position] == quote else { return String(decoding: text[begin..<position], as: UTF8.self) }
            position += 1
        }
        position = start
        return nil
    }

    /// Takes a name in quotation marks, without the marks.
    private mutating func takeQuotedName() -> String? {
        takeQuoted("\"").map { String($0.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"", options: .literal) }
    }

    /// Takes the options of an `EXPLAIN`, such as `(ANALYZE, FORMAT json)`, and returns them without comments.
    private mutating func takeOptions() -> String? {
        let start = position
        if take("("), let first = take(word: ["analyze", "analyse", "format"]) {
            var options = [first]
            while let option = takeWord() ?? takeQuoted("'") ?? takeQuoted("\"") ?? (take(",") ? "," : nil) { options.append(option) }
            if take(")") { return "(\(options.joined(separator: " ")))" }
        }
        position = start
        return nil
    }

    /// Takes a text between two marks of the form `$word$`, with the marks.
    private mutating func takeDollarQuoted() -> String? {
        let start = position
        guard take("$") else { return nil }
        let begin = position - 1
        position += text[position...].prefix(while: Self.isWord).count
        if position < text.count, text[position] == UInt8(ascii: "$") {
            let mark = text[begin...position]
            position += 1
            while position < text.count {
                if text[position...].starts(with: mark) {
                    position += mark.count
                    return String(decoding: text[begin..<position], as: UTF8.self)
                }
                position += 1
            }
        }
        position = start
        return nil
    }

    /// Takes a text as `E'…'`, in which a backslash changes the meaning of the character after it.
    private mutating func takeEscaped() -> String? {
        skipBlanks()
        guard starts(with: "e'") || starts(with: "E'") else { return nil }
        let begin = position
        position += 2
        while position < text.count {
            switch text[position] {
            case UInt8(ascii: "\\"): position += 2
            case UInt8(ascii: "'"):
                position += 1
                if position < text.count, text[position] == UInt8(ascii: "'") { position += 1; continue }
                return String(decoding: text[begin..<position], as: UTF8.self)
            default: position += 1
            }
        }
        position = begin
        return nil
    }

    /// Takes a text, or a name, which becomes a text.
    private mutating func takeArgument() -> String? {
        if let quoted = takeQuoted("'") ?? takeDollarQuoted() ?? takeEscaped() { return quoted }
        var parts: [String] = []
        repeat {
            // The marks stay: the text is read as a name again.
            guard let part = takeWord() ?? takeQuoted("\"") else { return nil }
            parts.append(part)
        } while take(".")
        return "'" + parts.joined(separator: ".").replacingOccurrences(of: "'", with: "''", options: .literal) + "'"
    }
}
