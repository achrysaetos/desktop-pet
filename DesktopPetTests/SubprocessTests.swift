import XCTest
@testable import DesktopPet

final class SubprocessTests: XCTestCase {
    func testRunDrainsOutputWhileChildIsRunning() async throws {
        let output = try await Subprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/head"),
            arguments: ["-c", "131072", "/dev/zero"],
            timeout: .seconds(2),
            terminationGracePeriod: .milliseconds(50)
        )

        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.stdout.count, 131_072)
        XCTAssertTrue(output.stderr.isEmpty)
    }

    func testRunTimesOutAndForceKillsTermIgnoringChild() async {
        do {
            _ = try await Subprocess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "trap '' TERM; while :; do :; done"],
                timeout: .milliseconds(50),
                terminationGracePeriod: .milliseconds(50)
            )
            XCTFail("Expected timeout")
        } catch let error as Subprocess.Error {
            XCTAssertEqual(error, .timedOut("/bin/sh"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
