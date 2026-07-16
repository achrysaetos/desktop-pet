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

    func testProcessTransportPreservesLargeOrderedBurst() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            i=0
            while [ "$i" -lt 750 ]; do
              printf '{"index":%s}\\n' "$i"
              i=$((i + 1))
            done
            while :; do :; done
            """
        )
        defer { script.remove() }
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment }
        )
        try await transport.start()
        try await Task.sleep(for: .milliseconds(150))

        let received = expectation(description: "all ordered lines")
        let reader = Task {
            var indexes: [Int] = []
            for await event in transport.events {
                guard case let .line(data) = event else { continue }
                let value = try? JSONDecoder().decode([String: Int].self, from: data)
                if let index = value?["index"] { indexes.append(index) }
                if indexes.count == 750 {
                    received.fulfill()
                    return indexes
                }
            }
            return indexes
        }

        await fulfillment(of: [received], timeout: 2)
        await transport.stop()
        reader.cancel()
        let indexes = await reader.value
        XCTAssertEqual(indexes, Array(0..<750))
    }

    func testStopWhileEnvironmentResolvesPreventsLateProcessLaunch() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            while :; do :; done
            """
        )
        defer { script.remove() }
        let gate = EnvironmentGate()
        let resolving = expectation(description: "environment resolution started")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: {
                resolving.fulfill()
                return await gate.wait()
            }
        )
        let start = Task { try await transport.start() }
        await fulfillment(of: [resolving], timeout: 1)

        await transport.stop()
        await gate.open(with: ProcessInfo.processInfo.environment)

        do {
            try await start.value
            XCTFail("Expected stopped startup to be cancelled")
            await transport.stop()
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private struct TemporaryExecutable {
    let url: URL

    init(body: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-test-\(UUID().uuidString)")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

private actor EnvironmentGate {
    private var environment: [String: String]?
    private var continuation: CheckedContinuation<[String: String], Never>?

    func wait() async -> [String: String] {
        if let environment { return environment }
        return await withCheckedContinuation { continuation = $0 }
    }

    func open(with environment: [String: String]) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: environment)
        } else {
            self.environment = environment
        }
    }
}
