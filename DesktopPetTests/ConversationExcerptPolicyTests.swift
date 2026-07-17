import XCTest
@testable import DesktopPet

final class ConversationExcerptPolicyTests: XCTestCase {
    func testSelectsFirstSafeParagraphAndNormalizesWhitespace() {
        let response = """
        ```swift
        print("secret")
        ```

        This   is\t the first
        safe paragraph.

        This paragraph is later.
        """

        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(from: response),
            "This is the first safe paragraph."
        )
    }

    func testRejectsEveryUnsafeParagraphCategory() {
        let unsafeParagraphs = [
            "```swift\nprint(1)\n```",
            "    let secret = 1",
            "$ printenv SECRET",
            "let value = call(argument)",
            "Read [the docs](https://example.com/private).",
            "![private image](asset.png)",
            "Visit https://example.com/private now.",
            "Open /Users/alice/private/file.txt.",
            "Open ~/private/file.txt.",
            "Open C:\\Users\\alice\\private.txt.",
            "Open Sources/Private/file.swift.",
            "Use <script>alert(1)</script>.",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(
                    from: unsafe + "\n\nA safe explanation follows."
                ),
                "A safe explanation follows.",
                unsafe
            )
            XCTAssertNil(ConversationExcerptPolicy.excerpt(from: unsafe), unsafe)
        }
    }

    func testRejectsInlineCodeAndUnmatchedBackticksWithoutRejectingQuotedProse() {
        let unsafeParagraphs = [
            "Ran `git status` with bash.",
            "The command begins `git status and never closes.",
            "The command ends after git status` without opening.",
            "Use ``git status`` to inspect the tree.",
        ]

        for paragraph in unsafeParagraphs {
            XCTAssertNil(ConversationExcerptPolicy.excerpt(from: paragraph), paragraph)
        }

        let safeParagraphs = [
            "It's ready for review.",
            "The assistant said \"the task is complete\" in ordinary prose.",
            "This remains safe (with useful context).",
        ]
        for paragraph in safeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(from: paragraph),
                paragraph,
                paragraph
            )
        }
    }

    func testRejectsUnfencedCallsJSONAndSQLWithoutRejectingProseParentheticals() {
        let unsafeParagraphs = [
            "print(secret)",
            #"{"token":"private","enabled":true}"#,
            "SELECT secret FROM credentials WHERE owner = 'alice';",
        ]

        for unsafe in unsafeParagraphs {
            XCTAssertNil(ConversationExcerptPolicy.excerpt(from: unsafe), unsafe)
        }
        XCTAssertEqual(
            ConversationExcerptPolicy.excerpt(
                from: "This is ordinary prose (with useful context)."
            ),
            "This is ordinary prose (with useful context)."
        )
    }

    func testRejectsStructuralCodeAcrossLanguages() {
        let codeLikeParagraphs = [
            "password = readSecret()",
            "x = 42;",
            "total += delta",
            "def reveal():",
            "function reveal() { return token; }",
            "const token = readSecret();",
            "func reveal() -> String { token }",
            "if (ready) { reveal(); }",
            "for item in values:\nprint(item)",
            "import secrets",
            "from vault import token",
            "return token",
            "throw new Error('private')",
            "value => transform(value)",
            "handler -> Result",
            "client.auth.readToken()\ncontinueWork()",
            #"{"token":"private","enabled":true}"#,
            #"["private", "values"]"#,
            "SELECT token FROM credentials WHERE owner = 'alice';",
        ]

        for paragraph in codeLikeParagraphs {
            XCTAssertNil(ConversationExcerptPolicy.excerpt(from: paragraph), paragraph)
        }
    }

    func testAcceptsNaturalProseThatResemblesCodeKeywords() {
        let safeParagraphs = [
            "This is ordinary prose (with useful context).",
            "Note: the task is ready for review.",
            "It's ready for the next step.",
            "1. First, review the completed result.",
            "The platform functions normally.",
            "Importantly, the result remains bounded.",
            "The returned summary is concise.",
            "A constant improvement is visible.",
        ]

        for paragraph in safeParagraphs {
            XCTAssertEqual(
                ConversationExcerptPolicy.excerpt(from: paragraph),
                paragraph,
                paragraph
            )
        }
    }

    func testInspectsNoMoreThanFirst2048Characters() {
        let hiddenSafeParagraph = String(repeating: "path/", count: 410).prefix(2_048)
            + "\n\nThis must not be inspected."

        XCTAssertNil(ConversationExcerptPolicy.excerpt(from: String(hiddenSafeParagraph)))
    }

    func testCapsExcerptAt180GraphemeClustersWithoutSplittingUnicode() {
        let family = "👨‍👩‍👧‍👦"
        let excerpt = ConversationExcerptPolicy.excerpt(
            from: String(repeating: family, count: 200)
        )

        XCTAssertEqual(excerpt?.count, 20)
        XCTAssertEqual(excerpt?.utf8.count, 500)
        XCTAssertEqual(excerpt, String(repeating: family, count: 20))
    }

    func testCapsASCIIAt180GraphemeClustersAndUTF8At512Bytes() {
        let ascii = ConversationExcerptPolicy.excerpt(from: String(repeating: "a", count: 300))
        let unicode = ConversationExcerptPolicy.excerpt(from: String(repeating: "é", count: 300))

        XCTAssertEqual(ascii?.count, 180)
        XCTAssertEqual(ascii?.utf8.count, 180)
        XCTAssertEqual(unicode?.count, 180)
        XCTAssertEqual(unicode?.utf8.count, 360)
    }

    func testPreservesComposedGraphemeClustersAtByteBoundary() {
        let composed = "e\u{301}"
        let excerpt = ConversationExcerptPolicy.excerpt(
            from: String(repeating: composed, count: 300)
        )

        XCTAssertEqual(excerpt?.count, 170)
        XCTAssertEqual(excerpt?.utf8.count, 510)
        XCTAssertEqual(excerpt, String(repeating: composed, count: 170))
    }
}
