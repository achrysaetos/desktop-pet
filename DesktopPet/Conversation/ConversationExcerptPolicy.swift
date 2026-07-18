import Foundation

enum ConversationExcerptPolicy {
    static func excerpt(from source: String) -> String? {
        let normalized = String(source.prefix(2_048))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let paragraphNormalized = normalized.replacingOccurrences(
            of: #"\n[ \t]*\n"#,
            with: "\n\n",
            options: .regularExpression
        )

        for paragraph in paragraphNormalized.components(separatedBy: "\n\n") {
            let prose = paragraph
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            if isPlainProse(raw: paragraph, normalized: prose) {
                return bound(prose)
            }
        }

        return nil
    }

    private static func isPlainProse(raw: String, normalized paragraph: String) -> Bool {
        guard !paragraph.isEmpty else { return false }

        return raw.split(separator: "\n", omittingEmptySubsequences: false).allSatisfy(isPlainProseLine)
            && isPlainProseLine(Substring(paragraph))
    }

    private static func isPlainProseLine(_ rawLine: Substring) -> Bool {
        let line = String(rawLine)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }

        return !isCode(line)
            && !isStructuralMarkup(line)
            && !isObviousURLOrPath(line)
            && !isStructuredFragment(line, trimmed: trimmed)
            && !isErrorMessage(line)
    }

    private static func isCode(_ line: String) -> Bool {
        line.hasPrefix("    ") || line.hasPrefix("\t") || line.contains("`")
            || line.range(of: #"^\s*~~~"#, options: .regularExpression) != nil
    }

    private static func isStructuralMarkup(_ line: String) -> Bool {
        matches(
            line,
            patterns: [
                #"<[A-Za-z/!][^>]*>"#,
                #"^\s*(?:#{1,6}\s+|>\s+|[-+*]\s+|\d+[.)]\s+|\[[^\]]+\]:\s*)"#,
                #"!?\[[^\]]*\]\([^)]*\)"#,
            ]
        )
    }

    private static func isObviousURLOrPath(_ line: String) -> Bool {
        line.lowercased().contains("://") || line.lowercased().contains("www.")
            || matches(
                line,
                patterns: [
                    #"(?:~?/|\.{1,2}/|[A-Za-z]:\\|\\\\)\S*"#,
                    #"\b(?:[A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+"#,
                    #"\S+\\\S+"#,
                ]
            )
    }

    private static func isStructuredFragment(_ line: String, trimmed: String) -> Bool {
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return true
        }

        return matches(
            line,
            patterns: [
                #"(?:^|[,{])\s*\"[^\"]+\"\s*:\s*"#,
                #"^\s*(?:[$%]\s+|>\s+)"#,
                #"\b[A-Za-z_]\w*\s*(?:[+\-*/%]?=)\s*[^=\s]"#,
                #"\b[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\s*\([^)]*\)\s*;?\s*$"#,
                #"(?i)^\s*(?:func|function|class|struct|enum|protocol|extension|interface|typealias|import|let|var|const|def|return|if|for|while|switch|guard|throw|raise|yield|select|insert|update|delete|create|alter|drop|from)\b"#,
            ]
        )
    }

    private static func isErrorMessage(_ line: String) -> Bool {
        line.range(
            of: #"(?i)^\s*(?:error|exception|fatal|traceback|uncaught|failure|failed|panic)\b"#,
            options: .regularExpression
        ) != nil
    }

    private static func matches(_ line: String, patterns: [String]) -> Bool {
        patterns.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    private static func bound(_ prose: String) -> String {
        var result = ""
        var byteCount = 0

        for character in prose {
            let characterBytes = String(character).utf8.count
            if result.count + 1 > 179 || byteCount + characterBytes > 509 {
                return result + "…"
            }
            result.append(character)
            byteCount += characterBytes
        }

        return result
    }
}
