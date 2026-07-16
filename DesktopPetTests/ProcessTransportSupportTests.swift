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
        let received = expectation(description: "all ordered lines")
        let recorder = EventCounter()
        try await transport.start { event in
            guard case let .line(data) = event else { return }
            let value = try? JSONDecoder().decode([String: Int].self, from: data)
            if let index = value?["index"] {
                let count = await recorder.record(index)
                if count == 750 {
                    received.fulfill()
                }
            }
        }

        await fulfillment(of: [received], timeout: 2)
        await transport.stop()
        let indexes = await recorder.values
        XCTAssertEqual(indexes, Array(0..<750))
    }

    func testProcessTransportWaitsForEventHandlerBeforeReadingNextLine() async throws {
        let script = try TemporaryExecutable(
            body: """
            #!/bin/sh
            printf '{"index":0}\\n'
            printf '{"index":1}\\n'
            while :; do :; done
            """
        )
        defer { script.remove() }
        let gate = AsyncGate()
        let received = EventCounter()
        let firstDelivery = expectation(description: "first line entered handler")
        let secondDelivery = expectation(description: "second line entered handler")
        let transport = ProcessRPCTransport(
            executableURL: script.url,
            workingDirectoryURL: script.url.deletingLastPathComponent(),
            environmentProvider: { ProcessInfo.processInfo.environment }
        )

        try await transport.start { event in
            guard case let .line(data) = event else { return }
            let value = try? JSONDecoder().decode([String: Int].self, from: data)
            guard let index = value?["index"] else { return }
            await received.record(index)
            if index == 0 {
                firstDelivery.fulfill()
                await gate.wait()
            } else if index == 1 {
                secondDelivery.fulfill()
            }
        }

        await fulfillment(of: [firstDelivery], timeout: 1)
        try await Task.sleep(for: .milliseconds(100))
        let blockedValues = await received.values
        XCTAssertEqual(blockedValues, [0])

        await gate.open()
        await fulfillment(of: [secondDelivery], timeout: 1)
        await transport.stop()
        let finalValues = await received.values
        XCTAssertEqual(finalValues, [0, 1])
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
        let start = Task { try await transport.start { _ in } }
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

private actor AsyncGate {
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor EventCounter {
    private(set) var values: [Int] = []

    @discardableResult
    func record(_ value: Int) -> Int {
        values.append(value)
        return values.count
    }
}
