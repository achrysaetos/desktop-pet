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
            if isSafeProse(raw: paragraph, normalized: prose) {
                return bound(prose)
            }
        }

        return nil
    }

    private static func isSafeProse(raw: String, normalized paragraph: String) -> Bool {
        guard !paragraph.isEmpty else { return false }

        return !raw.split(separator: "\n", omittingEmptySubsequences: false).contains(where: isUnsafeRawLine)
            && !isUnsafeRawLine(Substring(paragraph))
    }

    private static func isUnsafeRawLine(_ rawLine: Substring) -> Bool {
        let line = String(rawLine)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        if line.hasPrefix("    ") || line.hasPrefix("\t") || line.contains("`")
            || line.contains("*") || line.contains("_") {
            return true
        }

        let lowercased = line.lowercased()
        let unsafeFragments = [
            "://", "www.", "](", "![", "```", "~~~",
        ]
        if unsafeFragments.contains(where: lowercased.contains) {
            return true
        }

        let patterns = [
            #"<[A-Za-z/!?]"#,
            #"(?:~?/|\.{1,2}/|[A-Za-z]:\\|\\\\)\S+"#,
            #"[A-Za-z0-9_.-]+\\\S+"#,
            #"\S+/\S+"#,
            #"(?i)[A-Za-z][A-Za-z0-9+.-]*:\S+"#,
            #"(?i)\b(?:[a-z0-9-]+\.)+[a-z]{2,}(?::\d+)?(?:/\S*)?"#,
            #"(?m)^\s*#{1,6}\s+"#,
            #"(?i)^\s*(?:(?:public|private|internal|fileprivate|open|final|static|override|mutating|nonmutating|async|throws|rethrows|actor|indirect|lazy|weak|unowned|convenience|required|prefix|postfix|infix)\s+)*(?:func|function|class|struct|enum|protocol|extension|interface|type|typealias|package|using|import|let|var|const|return|if|for|while|switch|guard|await|try|select|insert|update|delete|create|alter|drop|def|throw|raise|yield)\b"#,
            #"(?i)^\s*from\s+\S+\s+import\b"#,
            #"(?m)^\s*(?:[$%]\s+|>\s+|[-*+]\s+|\d+[.)]\s+|\[[^\]]+\]:\s*)"#,
            #"(\*{1,3}|_{1,3})\S(?:.*?\S)?\1"#,
            #"\b[A-Za-z_]\w*\s*(?:[+\-*/%]?=)\s*[^=\s]"#,
            #"\b[A-Za-z_]\w*\s*(?:->|=>)\s*[A-Za-z_]\w*"#,
            #"(?m)^\s*[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*(?:\s*\([^)]*\))?\s*;\s*$"#,
            #"\b[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\s*\([^)]*\)\s*;?\s*$"#,
            #"\b[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\s*\([^)]*$"#,
            #"(?i)(?:[\"'])?\b[A-Za-z0-9_ -]*(?:api(?:[-_ ]?key)|authorization|cookie|credential|password|secret|session(?:[_-]?id)?|token)[A-Za-z0-9_ -]*(?:[\"'])?\s*(?:=|:)\s*\S+"#,
            #"[\"'][^\"'\n]+[\"']\s*:\s*\S+"#,
            #"(?i)^\s*with\b.*\bselect\b"#,
            #"(?i)^\s*(?:error|exception|fatal|traceback|uncaught|failure|failed|panic)\b"#,
        ]
        guard !patterns.contains(where: { pattern in
            line.range(of: pattern, options: .regularExpression) != nil
        }) else { return true }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            return true
        }

        return false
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
