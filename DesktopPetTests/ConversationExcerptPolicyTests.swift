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

    func testRejectsSensitiveAssignmentSplitAcrossLines() {
        XCTAssertNil(
            ConversationExcerptPolicy.excerpt(from: "token\n=\nprivate-value")
        )

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "token\n=\nprivate-value\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsNonHierarchicalURI() {
        XCTAssertNil(
            ConversationExcerptPolicy.excerpt(from: "tel:+1-312-555-0100")
        )

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "tel:+1-312-555-0100\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsPunctuationBoundNonHierarchicalURI() {
        let unsafe = "Contact \"tel:+1-312-555-0100\" now."

        XCTAssertNil(ConversationExcerptPolicy.excerpt(from: unsafe))

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "\(unsafe)\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsQuotedSensitiveJSONField() {
        let unsafe = "\"token\": \"private-value\""

        XCTAssertNil(ConversationExcerptPolicy.excerpt(from: unsafe))

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "\(unsafe)\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsCompoundSensitiveConfigKey() {
        let unsafe = "access_token: ghp_private"

        XCTAssertNil(ConversationExcerptPolicy.excerpt(from: unsafe))

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "\(unsafe)\n\nOpen Activity."
            ),
            "Open Activity."
        )
    }

    func testRejectsExpandedUnsafeExcerptCategories() {
        let unsafeParagraphs = [
            "<!-- ghp_private -->",
            "<?private declaration?>",
            "Contact _tel:+1-312-555-0100_ now.",
            "- private list entry",
            "> private quote entry",
            "[private]: reference entry",
            "*private emphasis entry*",
            "accessToken: ghp_private",
            "def reveal():",
            "from vault import token",
            "total += delta",
            "value -> transform",
            "WITH private_values AS (SELECT token FROM vault) SELECT token FROM private_values",
            "Failure: private operation failed",
            "panic: private operation failed",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertNil(
                ConversationExcerptPolicy.excerpt(from: unsafe),
                "Unexpectedly surfaced: \(unsafe)"
            )
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: "\(unsafe)\n\nOpen Activity."
                ),
                "Open Activity.",
                "Unexpectedly selected: \(unsafe)"
            )
        }
    }

    func testAllowsSafeStructuralProseControls() {
        let safeParagraphs = [
            "The platform is ready for review.",
            "Importantly, the requested work is complete.",
            "The returned result is ready to inspect.",
            "A constant reminder helps keep the focus clear.",
        ]

        for safe in safeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(from: safe),
                safe,
                "Unexpectedly rejected: \(safe)"
            )
        }
    }

    func testRejectsRemainingUnsafeBoundaryCategories() {
        let unsafeParagraphs = [
            #"Open "\\server\share\secret.txt" now."#,
            #"Open"(./private/secret.txt)" now."#,
            "function reveal() {}",
            "const token = secret",
            "throw privateError",
            "value => transform",
            "privateValue;",
            "Failed: private operation",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertNil(
                ConversationExcerptPolicy.excerpt(from: unsafe),
                "Unexpectedly surfaced: \(unsafe)"
            )
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: "\(unsafe)\n\nOpen Activity."
                ),
                "Open Activity.",
                "Unexpectedly selected: \(unsafe)"
            )
        }
    }

    func testRejectsStreamingMarkdownMarkersAndSensitiveSuffixKeys() {
        let unsafeParagraphs = [
            "*ghp_private",
            "_ghp_private",
            "secretKey: ghp_private",
            "Secret Key: sk-live-private",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertNil(
                ConversationExcerptPolicy.excerpt(from: unsafe),
                "Unexpectedly surfaced: \(unsafe)"
            )
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: "\(unsafe)\n\nOpen Activity."
                ),
                "Open Activity.",
                "Unexpectedly selected: \(unsafe)"
            )
        }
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
