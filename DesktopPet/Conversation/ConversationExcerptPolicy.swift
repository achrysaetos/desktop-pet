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

        if raw.split(separator: "\n", omittingEmptySubsequences: false).contains(where: {
            $0.hasPrefix("    ") || $0.hasPrefix("\t")
        }) {
            return false
        }

        let lowercased = paragraph.lowercased()
        let unsafeFragments = [
            "http://", "https://", "www.", "file://", "](", "![", "```", "~~~",
        ]
        guard !unsafeFragments.contains(where: lowercased.contains) else { return false }

        let patterns = [
            #"<[A-Za-z/][^>]*>"#,
            #"(?:^|\s)(?:~?/|\.{1,2}/|[A-Za-z]:\\)\S+"#,
            #"(?:^|\s)\S+/\S+"#,
            #"(?i)^\s*(?:func|class|struct|enum|protocol|extension|import|let|var|return|if|for|while|switch|guard|await|try|select|insert|update|delete|create|alter|drop)\b"#,
            #"(?m)^\s*[$>%]\s+"#,
            #"\b[A-Za-z_]\w*\s*=\s*[^=\s]"#,
            #"\b[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\s*\([^)]*\)\s*;?\s*$"#,
        ]
        guard !patterns.contains(where: { pattern in
            paragraph.range(of: pattern, options: .regularExpression) != nil
        }) else { return false }

        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        if
            (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))
        {
            return false
        }

        return true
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
