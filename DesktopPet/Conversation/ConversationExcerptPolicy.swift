import Foundation

enum ConversationExcerptPolicy {
    static let inspectionByteLimit = 8 * 1024
    static let graphemeLimit = 600
    static let utf8ByteLimit = 2 * 1024
    static let unsafeFallback = "Reply ready — open Activity."

    static func excerpt(from response: String) -> String? {
        let inspected = utf8Prefix(response, byteLimit: inspectionByteLimit)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let separated = inspected.replacingOccurrences(
            of: #"\n[ \t]*\n+"#,
            with: "\u{0}",
            options: .regularExpression
        )

        var safeParagraphs: [String] = []
        for rawParagraph in separated.split(separator: "\u{0}", omittingEmptySubsequences: true) {
            let paragraph = String(rawParagraph)
            guard !isUnsafe(paragraph) else { continue }
            let normalized = paragraph
                .split(whereSeparator: \Character.isWhitespace)
                .joined(separator: " ")
            guard !normalized.isEmpty else { continue }
            safeParagraphs.append(normalized)
        }
        guard !safeParagraphs.isEmpty else { return nil }
        return bounded(safeParagraphs.joined(separator: "\n\n"))
    }

    private static func bounded(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(min(value.utf8.count, utf8ByteLimit))
        var graphemeCount = 0
        var byteCount = 0
        for character in value {
            let characterBytes = String(character).utf8.count
            guard
                graphemeCount < graphemeLimit,
                byteCount + characterBytes <= utf8ByteLimit
            else { break }
            result.append(character)
            graphemeCount += 1
            byteCount += characterBytes
        }
        return result
    }

    static func utf8Prefix(_ value: String, byteLimit: Int) -> String {
        guard byteLimit > 0 else { return "" }
        let utf8 = value.utf8
        let start = utf8.startIndex
        let end = utf8.endIndex
        guard let limit = utf8.index(start, offsetBy: byteLimit, limitedBy: end) else {
            return value
        }

        var boundary = limit
        while boundary != start, String.Index(boundary, within: value) == nil {
            boundary = utf8.index(before: boundary)
        }
        guard let stringBoundary = String.Index(boundary, within: value) else { return "" }
        return String(value[..<stringBoundary])
    }

    private static func isUnsafe(_ paragraph: String) -> Bool {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if paragraph.contains("`") { return true }
        if isStructurallyCodeLike(paragraph) { return true }

        let unsafeContentPatterns = [
            #"!\s*\[|\]\s*\("#,
            #"(?i)\b(?:https?://|www\.)"#,
            #"(?:^|[\s(\"'])(?:/|~/|\.\.?/)[^\s]+"#,
            #"\b[A-Za-z]:\\[^\s]+"#,
            #"\b[A-Za-z0-9_.-]+/[A-Za-z0-9_.~/-]+"#,
            #"<\s*/?\s*[A-Za-z][^>]*>"#,
        ]
        return unsafeContentPatterns.contains { matches($0, in: trimmed) }
    }

    private static func isStructurallyCodeLike(_ paragraph: String) -> Bool {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)

        let lines = paragraph.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.contains(where: { line in
            line.hasPrefix("    ") || line.hasPrefix("\t")
        }) {
            return true
        }

        let paragraphShapes = [
            #"(?s)^\s*(?:\{.*\}|\[.*\])\s*$"#,
            #"(?is)^\s*(?:SELECT\b[\s\S]*\bFROM\b|INSERT\b[\s\S]*\bINTO\b|UPDATE\b[\s\S]*\bSET\b|DELETE\b[\s\S]*\bFROM\b|WITH\b[\s\S]*\b(?:SELECT|INSERT|UPDATE|DELETE)\b|(?:CREATE|ALTER|DROP)\b[\s\S]*\b(?:TABLE|VIEW|INDEX|DATABASE)\b)[\s\S]*$"#,
        ]
        if paragraphShapes.contains(where: { matches($0, in: trimmed) }) {
            return true
        }

        let lineShapes = [
            #"^\s*(?:```|~~~)"#,
            #"^\s*[$%#>]\s+"#,
            #"^(?:(?:public|private|protected|internal|open|static|final|export|default|async)\s+)*(?:(?:let|var|const)\s+[A-Za-z_$][A-Za-z0-9_$]*\b|(?:func|function|def)\s+[A-Za-z_$][A-Za-z0-9_$]*\s*\(|(?:class|struct|enum|protocol|interface|extension|typealias|type)\s+[A-Za-z_$][A-Za-z0-9_$]*\b)"#,
            #"^(?:import|from|using|package|#\s*include)\b"#,
            #"^(?:return|throw|raise|yield|break|continue)\b"#,
            #"^(?:if|else|elif|for|while|switch|case|guard|do|try|catch|finally)\b.*(?:\(|\)|\{|\}|:|;)"#,
            #"^(?:await|try)\s+[A-Za-z_$][A-Za-z0-9_$]*(?:\.[A-Za-z_$][A-Za-z0-9_$]*)*\(.*\)"#,
            #"^[A-Za-z_$][A-Za-z0-9_$]*(?:\.[A-Za-z_$][A-Za-z0-9_$]*|\[[^\]\n]+\])*\s*(?:[+\-*/%&|^?]|<<|>>)?=(?![=>])\s*.+$"#,
            #"^[A-Za-z_$][A-Za-z0-9_$]*(?:\.[A-Za-z_$][A-Za-z0-9_$]*)*\(.*\)\s*;?$"#,
            #"=>|->"#,
            #";\s*$"#,
            #"^\s*[\{\[]|[\}\]]\s*$"#,
        ]
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if lineShapes.contains(where: { matches($0, in: line) }) {
                return true
            }
        }
        return false
    }

    private static func matches(_ pattern: String, in value: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}
