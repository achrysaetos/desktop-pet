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
        let clock = ContinuousClock()
        let start = clock.now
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
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }

    func testRunReturnsAfterDirectChildExitsWhenDescendantKeepsPipesOpen() async throws {
        let clock = ContinuousClock()
        let start = clock.now

        let output = try await Subprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "(/bin/sleep 2) & exit 0"],
            timeout: .seconds(1)
        )

        XCTAssertEqual(output.status, 0)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(1))
    }

    func testRunRejectsOutputBeyondCaptureBudgetWithoutBlockingChild() async {
        let clock = ContinuousClock()
        let start = clock.now

        do {
            _ = try await Subprocess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: [
                    "-c",
                    "/usr/bin/head -c 1048577 /dev/zero; /usr/bin/head -c 1048577 /dev/zero >&2",
                ],
                timeout: .seconds(3)
            )
            XCTFail("Expected output limit failure")
        } catch let error as Subprocess.Error {
            XCTAssertEqual(error, .outputLimitExceeded("stdout"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertLessThan(start.duration(to: clock.now), .seconds(3))
    }
}
