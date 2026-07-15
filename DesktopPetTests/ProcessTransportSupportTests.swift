import XCTest
@testable import DesktopPet

final class ProcessTransportSupportTests: XCTestCase {
    func testLoginShellEnvironmentParserStartsAfterSentinelAndIgnoresMalformedEntries() {
        let data = Data(
            "profile noise\n__CODEX_ENV_START__\0PATH=/opt/homebrew/bin:/usr/bin\0HOME=/Users/test\0broken\0EMPTY=\0"
                .utf8
        )

        XCTAssertEqual(
            LoginShellEnvironment.parse(data),
            [
                "PATH": "/opt/homebrew/bin:/usr/bin",
                "HOME": "/Users/test",
                "EMPTY": "",
            ]
        )
    }

    func testBoundedStderrTailKeepsOnlyNewestBytes() {
        var tail = BoundedDataTail(limit: 8)
        tail.append(Data("12345".utf8))
        tail.append(Data("67890".utf8))

        XCTAssertEqual(tail.string, "34567890")
    }
}
