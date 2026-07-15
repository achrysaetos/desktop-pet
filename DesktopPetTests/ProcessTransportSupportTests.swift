import Darwin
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

    func testRuntimeContextCachesEnvironmentAndVersionForAppLifetime() async throws {
        let recorder = RuntimeCallRecorder()
        let runtime = CodexRuntimeContext(
            environmentResolver: {
                await recorder.recordEnvironmentResolution()
                return ["PATH": "/test/bin"]
            },
            versionResolver: { environment in
                await recorder.recordVersionResolution(environment: environment)
                return "codex-cli 0.144.4"
            }
        )

        let firstEnvironment = try await runtime.environment()
        let secondEnvironment = try await runtime.environment()
        let firstVersion = try await runtime.version()
        let secondVersion = try await runtime.version()
        XCTAssertEqual(firstEnvironment, ["PATH": "/test/bin"])
        XCTAssertEqual(secondEnvironment, ["PATH": "/test/bin"])
        XCTAssertEqual(firstVersion, "codex-cli 0.144.4")
        XCTAssertEqual(secondVersion, "codex-cli 0.144.4")

        let calls = await recorder.calls
        XCTAssertEqual(calls.environment, 1)
        XCTAssertEqual(calls.version, 1)
        XCTAssertEqual(calls.versionEnvironment, ["PATH": "/test/bin"])
    }

    func testCapturedProcessDrainsStdoutAndStderrConcurrently() async throws {
        let result = try await CapturedProcess.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: [
                "-c",
                "/usr/bin/head -c 100000 /dev/zero | /usr/bin/tr '\\0' x; "
                    + "/usr/bin/head -c 100000 /dev/zero | /usr/bin/tr '\\0' y >&2",
            ],
            environment: ProcessInfo.processInfo.environment,
            timeout: .seconds(2)
        )

        XCTAssertEqual(result.terminationStatus, 0)
        XCTAssertEqual(result.stdout.count, 100_000)
        XCTAssertEqual(result.stderr.count, 100_000)
    }

    func testCapturedProcessTimesOutAndTerminatesHelper() async {
        do {
            _ = try await CapturedProcess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 0.2"],
                environment: ProcessInfo.processInfo.environment,
                timeout: .milliseconds(10)
            )
            XCTFail("Expected helper timeout")
        } catch {
            XCTAssertEqual(error as? CapturedProcessError, .timedOut)
        }
    }

    func testCapturedProcessTimeoutIsBoundedWhenDescendantHoldsPipes() async throws {
        let childPIDURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: childPIDURL) }

        var environment = ProcessInfo.processInfo.environment
        environment["CHILD_PID_FILE"] = childPIDURL.path
        let finished = expectation(description: "helper timeout remains bounded")
        let run = Task {
            do {
                _ = try await CapturedProcess.run(
                    executableURL: URL(fileURLWithPath: "/bin/sh"),
                    arguments: [
                        "-c",
                        "/bin/sh -c 'trap \"\" HUP TERM; exec sleep 10' & child=$!; "
                            + "printf '%s' \"$child\" > \"$CHILD_PID_FILE\"; wait",
                    ],
                    environment: environment,
                    timeout: .milliseconds(100)
                )
                XCTFail("Expected helper timeout")
            } catch {
                XCTAssertEqual(error as? CapturedProcessError, .timedOut)
            }
            finished.fulfill()
        }

        await fulfillment(of: [finished], timeout: 0.75)
        if
            let pidText = try? String(contentsOf: childPIDURL, encoding: .utf8),
            let childPID = Int32(pidText),
            kill(childPID, 0) == 0
        {
            kill(childPID, SIGKILL)
        }
        _ = await run.result
    }

    func testCapturedProcessFinalDrainIsBoundedAfterParentExits() async throws {
        let childPIDURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: childPIDURL) }

        var environment = ProcessInfo.processInfo.environment
        environment["CHILD_PID_FILE"] = childPIDURL.path
        let finished = expectation(description: "final helper drain remains bounded")
        let run = Task { () throws -> CapturedProcessResult in
            defer { finished.fulfill() }
            return try await CapturedProcess.run(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: [
                    "-c",
                    "/bin/sh -c 'trap \"\" HUP TERM; exec sleep 10' & child=$!; "
                        + "printf '%s' \"$child\" > \"$CHILD_PID_FILE\"; printf captured",
                ],
                environment: environment,
                timeout: .seconds(5)
            )
        }

        await fulfillment(of: [finished], timeout: 0.75)
        if
            let pidText = try? String(contentsOf: childPIDURL, encoding: .utf8),
            let childPID = Int32(pidText),
            kill(childPID, 0) == 0
        {
            kill(childPID, SIGKILL)
        }
        let result = try await run.value
        XCTAssertEqual(result.terminationStatus, 0)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "captured")
    }

    func testCodexVersionUsesProvidedRuntimeEnvironment() async throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try Data("#!/bin/sh\nprintf 'codex-cli %s' \"$CODEX_TEST_VERSION\"\n".utf8)
            .write(to: scriptURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: scriptURL.path
        )
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let version = try await CodexCLI.version(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            environment: ["CODEX_TEST_VERSION": "0.144.4"],
            timeout: .seconds(1)
        )

        XCTAssertEqual(version, "codex-cli 0.144.4")
    }

    func testTransportDrainsEveryLineAndStderrBeforeReportingTermination() async throws {
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            i=0
            while [ "$i" -lt 5000 ]; do
              printf '{"method":"event","params":{"index":%s}}\\n' "$i"
              i=$((i + 1))
            done
            printf 'final diagnostic' >&2
            exit 7
            """
        )
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            environmentProvider: { ProcessInfo.processInfo.environment }
        )
        var events = transport.events.makeAsyncIterator()
        try await transport.start()
        try await Task.sleep(for: .milliseconds(300))

        var lineCount = 0
        var termination: (Int32, String)?
        while let event = await events.next() {
            switch event {
            case .line:
                lineCount += 1
            case let .terminated(status, stderr):
                termination = (status, stderr)
            }
            if termination != nil { break }
        }

        XCTAssertEqual(lineCount, 5_000)
        XCTAssertEqual(termination?.0, 7)
        XCTAssertEqual(termination?.1, "final diagnostic")
        let eventAfterTermination = await events.next()
        XCTAssertNil(eventAfterTermination)
        await transport.stop()
    }

    func testTransportStopAllowsGracefulTerminationWithinGracePeriod() async throws {
        let readyURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let stoppedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            trap 'printf graceful > "$STOPPED_FILE"; exit 0' TERM
            printf ready > "$READY_FILE"
            while :; do sleep 0.05; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: readyURL)
            try? FileManager.default.removeItem(at: stoppedURL)
            try? FileManager.default.removeItem(at: scriptURL)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["READY_FILE"] = readyURL.path
        environment["STOPPED_FILE"] = stoppedURL.path
        let runtimeEnvironment = environment
        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            shutdownGracePeriod: .seconds(1),
            environmentProvider: { runtimeEnvironment }
        )
        try await transport.start()

        for _ in 0..<100 where !FileManager.default.fileExists(atPath: readyURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: readyURL.path))

        await transport.stop()

        XCTAssertEqual(
            try String(contentsOf: stoppedURL, encoding: .utf8),
            "graceful"
        )
    }

    func testTransportStopInterruptsBlockedStdinWrite() async throws {
        let pidURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            trap '' TERM
            printf '%s' "$$" > "$PID_FILE"
            while :; do sleep 0.05; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: pidURL)
            try? FileManager.default.removeItem(at: scriptURL)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["PID_FILE"] = pidURL.path
        let runtimeEnvironment = environment
        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            shutdownGracePeriod: .milliseconds(50),
            environmentProvider: { runtimeEnvironment }
        )
        try await transport.start()
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pidText = try String(contentsOf: pidURL, encoding: .utf8)
        let pid = try XCTUnwrap(Int32(pidText))

        let send = Task {
            try await transport.send(Data(repeating: 0x61, count: 4 * 1024 * 1024))
        }
        try await Task.sleep(for: .milliseconds(20))
        let stopped = expectation(description: "stop returns while stdin write is blocked")
        let stop = Task {
            await transport.stop()
            stopped.fulfill()
        }

        await fulfillment(of: [stopped], timeout: 0.5)
        if kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
        }
        _ = await stop.result
        send.cancel()
        _ = await send.result
    }

    func testStopDuringEnvironmentResolutionPreventsChildLaunch() async throws {
        let gate = AsyncGate()
        let pidURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            printf '%s' "$$" > "$PID_FILE"
            while :; do sleep 0.05; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: pidURL)
            try? FileManager.default.removeItem(at: scriptURL)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["PID_FILE"] = pidURL.path
        let runtimeEnvironment = environment
        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            shutdownGracePeriod: .milliseconds(50),
            environmentProvider: {
                await gate.wait()
                return runtimeEnvironment
            }
        )

        let start = Task { try await transport.start() }
        try await Task.sleep(for: .milliseconds(20))
        await transport.stop()
        await gate.open()

        switch await start.result {
        case .success:
            XCTFail("Transport started after stop completed")
        case let .failure(error):
            XCTAssertTrue(error is CancellationError)
        }
        await transport.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidURL.path))
    }

    func testTransportStopWaitsAndForceKillsUnresponsiveChild() async throws {
        let pidURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            printf '%s' "$$" > "$PID_FILE"
            trap '' TERM
            while :; do sleep 0.05; done
            """
        )
        defer {
            try? FileManager.default.removeItem(at: pidURL)
            try? FileManager.default.removeItem(at: scriptURL)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["PID_FILE"] = pidURL.path
        let runtimeEnvironment = environment
        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            shutdownGracePeriod: .milliseconds(50),
            environmentProvider: { runtimeEnvironment }
        )
        try await transport.start()

        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pidText = try String(contentsOf: pidURL, encoding: .utf8)
        let pid = try XCTUnwrap(Int32(pidText))

        await transport.stop()

        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testTransportReportsOversizedJSONLFrameAsTerminationDiagnostic() async throws {
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            trap '' TERM
            printf '123456789'
            while :; do sleep 0.05; done
            """
        )
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            maxFrameBytes: 8,
            shutdownGracePeriod: .milliseconds(50),
            environmentProvider: { ProcessInfo.processInfo.environment }
        )
        var events = transport.events.makeAsyncIterator()
        try await transport.start()

        let terminated = expectation(description: "protocol violation terminates child")
        let consumer = Task {
            guard case let .terminated(_, diagnostic) = await events.next() else {
                return XCTFail("Expected termination diagnostic")
            }
            XCTAssertTrue(diagnostic.contains("JSON-RPC frame exceeded 8 bytes"))
            terminated.fulfill()
        }
        await fulfillment(of: [terminated], timeout: 0.75)
        await transport.stop()
        consumer.cancel()
    }

    func testTransportReportsIncompleteJSONLFrameAtEOF() async throws {
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            printf '{"id":'
            """
        )
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            environmentProvider: { ProcessInfo.processInfo.environment }
        )
        var events = transport.events.makeAsyncIterator()
        try await transport.start()

        guard case let .terminated(_, diagnostic) = await events.next() else {
            return XCTFail("Expected termination diagnostic")
        }
        XCTAssertTrue(diagnostic.contains("incomplete JSON-RPC frame of 6 bytes"))
    }

    func testTransportTerminatesWhenStdoutClosesWhileChildKeepsRunning() async throws {
        let scriptURL = try makeExecutableScript(
            """
            #!/bin/sh
            exec 1>&-
            trap '' TERM
            while :; do sleep 0.05; done
            """
        )
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let transport = ProcessRPCTransport(
            executableURL: scriptURL,
            workingDirectoryURL: FileManager.default.temporaryDirectory,
            shutdownGracePeriod: .milliseconds(50),
            environmentProvider: { ProcessInfo.processInfo.environment }
        )
        var events = transport.events.makeAsyncIterator()
        try await transport.start()

        let terminated = expectation(description: "stdout EOF terminates transport")
        let consumer = Task {
            guard case let .terminated(_, diagnostic) = await events.next() else { return }
            XCTAssertTrue(diagnostic.contains("JSON-RPC stdout closed unexpectedly"))
            terminated.fulfill()
        }
        await fulfillment(of: [terminated], timeout: 0.75)
        await transport.stop()
        consumer.cancel()
    }

    private func makeExecutableScript(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
        return url
    }
}

private actor RuntimeCallRecorder {
    private(set) var calls = (
        environment: 0,
        version: 0,
        versionEnvironment: [String: String]()
    )

    func recordEnvironmentResolution() {
        calls.environment += 1
    }

    func recordVersionResolution(environment: [String: String]) {
        calls.version += 1
        calls.versionEnvironment = environment
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}
