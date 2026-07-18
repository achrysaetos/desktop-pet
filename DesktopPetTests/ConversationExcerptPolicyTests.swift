import XCTest
@testable import DesktopPet

final class ConversationExcerptPolicyTests: XCTestCase {
    func testKeepsSafeAssistantProse() {
        let cases = [
            ("Here is a concise answer.", "Here is a concise answer."),
            ("Use snake_case identifiers when helpful.", "Use snake_case identifiers when helpful."),
            ("Use *brief emphasis* in ordinary prose.", "Use *brief emphasis* in ordinary prose."),
            ("Note: the requested work is ready.", "Note: the requested work is ready."),
            ("The credential token can be rotated later.", "The credential token can be rotated later."),
            ("Call tel:+1-312-555-0100 if needed.", "Call tel:+1-312-555-0100 if needed."),
            ("example.com is the public bare domain.", "example.com is the public bare domain."),
            ("An unfinished <div marker is ordinary prose.", "An unfinished <div marker is ordinary prose."),
            ("The update is ready\r\nincluding all requested tests.", "The update is ready including all requested tests."),
        ]

        for (source, expected) in cases {
            XCTAssertEqual(ConversationExcerptPolicy.excerpt(from: source), expected, source)
        }
    }

    func testRejectsNonProsePresentationCategories() {
        let cases = [
            ("    indentedCode()", "indented code"),
            ("\tindentedCode()", "tab-indented code"),
            ("```swift\nlet token = secret\n```", "fenced code"),
            ("Ran `git status` before replying.", "inline code"),
            ("<aside>Internal status</aside>", "HTML tag"),
            ("## Internal diagnostic output", "heading"),
            ("> quoted reply", "quote"),
            ("- private list entry", "unordered list"),
            ("1. private list entry", "ordered list"),
            ("[Open the report](file:///tmp/report.txt)", "link"),
            ("![preview](file:///tmp/report.png)", "image"),
            ("See https://example.com/private for details.", "hierarchical URL"),
            ("See www.example.com/private for details.", "www URL"),
            ("Updated Sources/DesktopPet/Secrets.swift successfully.", "slash path"),
            (#"Open \\fileserver\private\reply.txt now."#, "backslash path"),
            (#"{\"token\":\"secret\"}"#, "JSON structure"),
            (#"\"token\": \"secret\""#, "JSON field"),
            ("$ defaults read com.example.secret", "shell prompt"),
            ("value = calculateResult()", "assignment"),
            ("loadSecret()", "call-shaped fragment"),
            ("func loadSecret() { return value }", "code declaration"),
            ("SELECT * FROM private_records;", "SQL declaration"),
            ("Error: request failed while reading the response.", "error marker"),
        ]

        for (source, category) in cases {
            XCTAssertNil(ConversationExcerptPolicy.excerpt(from: source), category)
        }
    }

    func testSelectsFirstSafeParagraphAndNormalizesWhitespace() {
        let source = "See https://example.com/private for details.\n \t \nA safe summary\n"
            + "follows.\n\nA later paragraph should not be surfaced."

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(from: source),
            "A safe summary follows."
        )
    }

    func testBoundsExcerptByGraphemeAndUTF8Budgets() throws {
        let source = String(repeating: "A", count: 220)
            + String(repeating: "🧑🏽‍💻", count: 100)

        let excerpt = try XCTUnwrap(ConversationExcerptPolicy.excerpt(from: source))

        XCTAssertLessThanOrEqual(excerpt.count, 180)
        XCTAssertLessThanOrEqual(excerpt.utf8.count, 512)
    }

    func testPreservesAnExactUTF8BoundaryWithoutSplittingGraphemes() throws {
        let boundary = String(repeating: "e\u{301}", count: 169) + "aa"
        let excerpt = try XCTUnwrap(
            ConversationExcerptPolicy.excerpt(from: boundary + "e\u{301}")
        )

        XCTAssertEqual(excerpt, boundary + "…")
        XCTAssertEqual(excerpt.count, 172)
        XCTAssertEqual(excerpt.utf8.count, 512)
    }

    func testDoesNotInspectBeyondTheSafetyWindow() {
        let unsafePrefix = String(repeating: "https://example.com/private\n\n", count: 100)

        XCTAssertNil(
            ConversationExcerptPolicy.excerpt(
                from: unsafePrefix + "This prose appears after the inspection budget."
            )
        )
    }
}
