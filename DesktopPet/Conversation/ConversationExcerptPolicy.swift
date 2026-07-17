import Foundation

enum ConversationExcerptPolicy {
    static let inspectionCharacterLimit = 2_048
    static let graphemeLimit = 180
    static let utf8ByteLimit = 512
    static let unsafeFallback = "Reply ready — open Activity."

    static func excerpt(from response: String) -> String? {
        let inspected = String(response.prefix(inspectionCharacterLimit))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let separated = inspected.replacingOccurrences(
            of: #"\n[ \t]*\n+"#,
            with: "\u{0}",
            options: .regularExpression
        )

        for rawParagraph in separated.split(separator: "\u{0}", omittingEmptySubsequences: true) {
            let paragraph = String(rawParagraph)
            guard !isUnsafe(paragraph) else { continue }
            let normalized = paragraph
                .split(whereSeparator: \Character.isWhitespace)
                .joined(separator: " ")
            guard !normalized.isEmpty else { continue }
            return bounded(normalized)
        }
        return nil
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

    private static func isUnsafe(_ paragraph: String) -> Bool {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let lines = paragraph.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.contains(where: { line in
            line.hasPrefix("    ") || line.hasPrefix("\t")
        }) {
            return true
        }

        let patterns = [
            #"(?m)^\s*(?:```|~~~)"#,
            #"(?m)^\s*[$%#>]\s+"#,
            #"\b(?:let|var|func|class|struct|enum|import|return)\b[^\n]*[=(){};]"#,
            #"(?m)^\s*[A-Za-z_][A-Za-z0-9_.]*\s*\([^\n)]*\)\s*;?\s*$"#,
            #"(?s)^\s*(?:\{.*\}|\[.*\])\s*$"#,
            #"(?is)^\s*(?:SELECT|INSERT|UPDATE|DELETE|WITH|CREATE|ALTER|DROP)\b[\s\S]*$"#,
            #"!\s*\[|\]\s*\("#,
            #"(?i)\b(?:https?://|www\.)"#,
            #"(?:^|[\s(\"'])(?:/|~/|\.\.?/)[^\s]+"#,
            #"\b[A-Za-z]:\\[^\s]+"#,
            #"\b[A-Za-z0-9_.-]+/[A-Za-z0-9_.~/-]+"#,
            #"<\s*/?\s*[A-Za-z][^>]*>"#,
        ]
        return patterns.contains { pattern in
            trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }
}
