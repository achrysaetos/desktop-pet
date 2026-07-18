import XCTest
@testable import DesktopPet

final class ConversationExcerptPolicyTests: XCTestCase {
    func testSelectsFirstPlainProseParagraph() {
        let text = """
        Here is a concise answer.

        A second paragraph should not be surfaced.
        """

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(from: text),
            "Here is a concise answer."
        )
    }

    func testAllowsNaturalParentheticalProse() {
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "The update is ready (including all requested tests)."
            ),
            "The update is ready (including all requested tests)."
        )
    }

    func testTreatsWhitespaceOnlyLinesAsParagraphBreaks() {
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "https://example.com/private\n \t \nA safe summary follows."
            ),
            "A safe summary follows."
        )
    }

    func testSkipsParagraphsThatCouldExposeMarkupPathsOrCode() {
        let unsafeParagraphs = [
            "See https://example.com/private for details.",
            "Updated /Users/me/Secret/file.swift successfully.",
            "Updated Sources/DesktopPet/Secrets.swift successfully.",
            "[Open the report](file:///tmp/report.txt)",
            "```swift\nlet token = secret\n```",
            "func loadSecret() { return value }",
            #"{\"token\":\"secret\"}"#,
            "value = calculateResult()",
            "$ defaults read com.example.secret",
            "    indentedCode()",
            "SELECT * FROM private_records;",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: "\(unsafe)\n\nThe requested work is ready."
                ),
                "The requested work is ready.",
                "Unexpectedly surfaced: \(unsafe)"
            )
        }
    }

    func testSkipsAmbiguousRawParagraphsAndSelectsTheNextSafeParagraph() {
        let unsafeParagraphs = [
            "Ran `git status` before replying.",
            "The command begins `git status and never closes.",
            "## Internal diagnostic output",
            "<script src=internal.example/private",
            "Fetch ssh://build.internal.example/private now.",
            "See build.internal.example/private for details.",
            #"Open \\fileserver\private\reply.txt."#,
            #"Open .\private\reply.txt."#,
            #"{\"token\":\"secret\""#,
            "Token: private-value",
            "Error: request failed while reading the response.",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: "\(unsafe)\n\nThe requested work is ready."
                ),
                "The requested work is ready.",
                "Unexpectedly surfaced: \(unsafe)"
            )
        }
    }

    func testRejectsSensitiveRawLinesBeforeWhitespaceNormalization() {
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "The requested work is ready.\nAuthorization: Bearer private-token\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsSpaceSeparatedAPIKeyPayload() {
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "API Key: sk-live-private\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testAllowsGenericNoteProse() {
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "Note: the requested work is ready for review."
            ),
            "Note: the requested work is ready for review."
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
