import XCTest
@testable import DesktopPet

final class CodexAppServerTests: XCTestCase {
    func testDisconnectDuringVersionResolutionDoesNotStartTransport() async {
        let gate = ServerAsyncGate()
        let transport = TestRPCTransport()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: {
                await gate.wait()
                return "codex-cli 0.144.4"
            },
            requestTimeout: .milliseconds(50)
        )

        let connect = Task { try await server.connect() }
        try? await Task.sleep(for: .milliseconds(20))
        await server.disconnect()
        await gate.open()

        do {
            _ = try await connect.value
            XCTFail("Connection completed after disconnect")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let startCount = await transport.startCount
        XCTAssertEqual(startCount, 0)
    }

    func testConnectCancellationDuringVersionResolutionDoesNotStartTransport() async {
        let gate = ServerAsyncGate()
        let transport = TestRPCTransport()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: {
                await gate.wait()
                return "codex-cli 0.144.4"
            }
        )

        let connect = Task { try await server.connect() }
        try? await Task.sleep(for: .milliseconds(20))
        connect.cancel()
        await gate.open()

        do {
            _ = try await connect.value
            XCTFail("Cancelled connection completed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let startCount = await transport.startCount
        XCTAssertEqual(startCount, 0)
        await server.disconnect()
    }

    func testConnectWaitsForInitializeResponseBeforeInitializedNotification() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )

        let connect = Task { try await server.connect() }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        let initialize = try RPCMessageCodec.decode(initializeData)
        guard case let .request(initializeID, method, params) = initialize else {
            return XCTFail("Expected initialize request")
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(params, CodexRequestFactory.initializeParams)

        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.144.4"),
                ])
            )
        )

        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        let info = try await connect.value
        XCTAssertEqual(info.codexVersion, "0.144.4")
        XCTAssertEqual(info.codexHome, "/Users/test/.codex")
        XCTAssertNil(info.warning)
    }

    func testResumeFailureFallsBackToStartAndReturnsEffectiveConfiguration() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let start = Task {
            try await server.startOrResumeThread(
                cwd: "/tmp/project",
                savedThreadId: "stale-thread"
            )
        }

        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, resumeMethod, resumeParams) = try RPCMessageCodec.decode(resumeData) else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(resumeMethod, "thread/resume")
        XCTAssertEqual(
            resumeParams,
            CodexRequestFactory.resumeThreadParams(
                threadID: "stale-thread",
                cwd: "/tmp/project"
            )
        )
        await transport.receive(
            try RPCWireEncoder.failure(
                id: resumeID,
                error: RPCError(code: -32000, message: "not found", data: nil)
            )
        )

        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, startParams) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start request")
        }
        XCTAssertEqual(startMethod, "thread/start")
        XCTAssertEqual(startParams, CodexRequestFactory.startThreadParams(cwd: "/tmp/project"))
        await transport.receive(
            try RPCWireEncoder.response(
                id: startID,
                result: threadResult(id: "fresh-thread")
            )
        )

        let info = try await start.value
        XCTAssertEqual(info.id, "fresh-thread")
        XCTAssertEqual(info.cwd, "/tmp/project")
        XCTAssertEqual(info.model, "gpt-5-codex")
        XCTAssertEqual(info.sandbox, "workspace-write")
        XCTAssertEqual(info.approvalPolicy, "on-request")
    }

    func testResponsesAreCorrelatedWhenTheyArriveOutOfOrder() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let first = Task { try await server.startTurn(threadId: "thread-a", text: "A") }
        let firstValue = await outgoing.next()
        let firstRequest = try XCTUnwrap(firstValue)
        let second = Task { try await server.startTurn(threadId: "thread-b", text: "B") }
        let secondValue = await outgoing.next()
        let secondRequest = try XCTUnwrap(secondValue)

        guard
            case let .request(firstID, _, _) = try RPCMessageCodec.decode(firstRequest),
            case let .request(secondID, _, _) = try RPCMessageCodec.decode(secondRequest)
        else { return XCTFail("Expected two requests") }

        await transport.receive(
            try RPCWireEncoder.response(
                id: secondID,
                result: .object(["turn": .object(["id": .string("turn-b")])])
            )
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: firstID,
                result: .object(["turn": .object(["id": .string("turn-a")])])
            )
        )

        let firstInfo = try await first.value
        let secondInfo = try await second.value
        XCTAssertEqual(firstInfo.id, "turn-a")
        XCTAssertEqual(secondInfo.id, "turn-b")
    }

    func testUnknownServerRequestGetsMethodNotSupportedAndCompatibilityEvent() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("future-1"),
                method: "future/request",
                params: .object(["new": .bool(true)])
            )
        )

        let failureData = await outgoing.next()
        guard let failureData else { return XCTFail("Expected method-not-supported response") }
        guard case let .failure(id, error) = try RPCMessageCodec.decode(failureData) else {
            return XCTFail("Expected JSON-RPC failure")
        }
        XCTAssertEqual(id, .string("future-1"))
        XCTAssertEqual(error.code, -32601)

        let compatibility = await events.next()
        XCTAssertEqual(
            compatibility,
            .compatibilityError(
                "Unsupported app-server request 'future/request' from Codex 0.144.4."
            )
        )
    }

    func testServerResponseWriteFailureClosesConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()
        await transport.failNextSend()

        do {
            try await server.respond(requestId: .integer(9), result: .object(["ok": .bool(true)]))
            XCTFail("Expected response write to fail")
        } catch {
            XCTAssertTrue(error is TestTransportError)
        }

        let disconnected = expectation(description: "fatal send failure disconnects")
        let consumer = Task {
            guard case let .disconnected(message) = await events.next() else { return }
            XCTAssertTrue(message.contains("server response"))
            disconnected.fulfill()
        }
        await fulfillment(of: [disconnected], timeout: 0.1)
        let stopCount = await transport.stopCount
        XCTAssertEqual(stopCount, 1)
        await server.disconnect()
        consumer.cancel()
    }

    func testChildExitFailsPendingRequestAndPublishesDisconnected() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        let turn = Task { try await server.startTurn(threadId: "thread-1", text: "hello") }
        _ = await outgoing.next()
        await transport.terminate(exitCode: 9, stderr: "bounded diagnostic")

        do {
            _ = try await turn.value
            XCTFail("Expected pending turn request to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("status 9"))
        }
        let disconnected = await events.next()
        guard case let .disconnected(message) = disconnected else {
            return XCTFail("Expected disconnected event")
        }
        XCTAssertTrue(message.contains("bounded diagnostic"))
    }

    func testTransportStreamClosureImmediatelyFailsPendingRequest() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            requestTimeout: .milliseconds(50)
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        let turn = Task { try await server.startTurn(threadId: "thread-1", text: "hello") }
        _ = await outgoing.next()
        await transport.closeEventStream()

        do {
            _ = try await turn.value
            XCTFail("Expected pending request to fail when the transport stream closed")
        } catch {
            guard case let CodexBridgeError.transportClosed(message) = error else {
                return XCTFail("Expected transportClosed, got \(error)")
            }
            XCTAssertTrue(message.contains("event stream closed"))
        }

        guard case .disconnected = await events.next() else {
            return XCTFail("Expected disconnected event")
        }
        let stopCount = await transport.stopCount
        XCTAssertEqual(stopCount, 1)
    }

    func testTurnRequestTimeoutClosesTransportAndIgnoresLateResponse() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let turn = Task { try await server.startTurn(threadId: "thread-1", text: "hello") }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected turn/start request")
        }
        XCTAssertEqual(method, "turn/start")

        do {
            _ = try await turn.value
            XCTFail("Expected turn request to time out")
        } catch {
            XCTAssertEqual(
                error as? CodexBridgeError,
                .requestTimedOut(method: "turn/start")
            )
        }

        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["turn": .object(["id": .string("too-late")])])
            )
        )
        try await Task.sleep(for: .milliseconds(20))
        let stopCount = await transport.stopCount
        XCTAssertEqual(stopCount, 1)
    }

    func testRequestDeadlineDoesNotIncludeSlowTransportTeardown() async throws {
        let transport = TestRPCTransport(stopDelay: .milliseconds(200))
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            requestTimeout: .milliseconds(30)
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        let clock = ContinuousClock()
        let started = clock.now
        let turn = Task { try await server.startTurn(threadId: "thread-1", text: "hello") }
        _ = await outgoing.next()
        do {
            _ = try await turn.value
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(
                error as? CodexBridgeError,
                .requestTimedOut(method: "turn/start")
            )
        }
        let elapsed = started.duration(to: clock.now)
        XCTAssertTrue(elapsed < .milliseconds(100), "Deadline included teardown: \(elapsed)")

        guard case .disconnected = await events.next() else {
            return XCTFail("Expected shutdown to finish after the request resumed")
        }
    }

    func testResumeTimeoutDoesNotRetryThreadStartOnUncertainConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.startOrResumeThread(
                cwd: "/tmp/project",
                savedThreadId: "saved-thread"
            )
        }
        _ = await outgoing.next()

        do {
            _ = try await resume.value
            XCTFail("Expected thread/resume to time out")
        } catch {
            XCTAssertEqual(
                error as? CodexBridgeError,
                .requestTimedOut(method: "thread/resume")
            )
        }

        let sentData = await transport.sentData
        let requestMethods = try sentData.compactMap { data -> String? in
            guard case let .request(_, method, _) = try RPCMessageCodec.decode(data) else {
                return nil
            }
            return method
        }
        XCTAssertEqual(requestMethods, ["initialize", "thread/resume"])
    }

    func testCallerCancellationClosesTransportAndLateResponseIsIgnored() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            requestTimeout: .seconds(60)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let turn = Task { try await server.startTurn(threadId: "thread-1", text: "hello") }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, _, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected turn/start request")
        }

        turn.cancel()
        do {
            _ = try await turn.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["turn": .object(["id": .string("too-late")])])
            )
        )
        try await Task.sleep(for: .milliseconds(20))
        let stopCount = await transport.stopCount
        XCTAssertEqual(stopCount, 1)
    }

    func testInterruptSendsExplicitTurnInterruptRequest() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let interrupt = Task {
            try await server.interrupt(threadId: "thread-1", turnId: "turn-1")
        }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, params) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected turn/interrupt request")
        }
        XCTAssertEqual(method, "turn/interrupt")
        XCTAssertEqual(
            params,
            CodexRequestFactory.interruptParams(threadID: "thread-1", turnID: "turn-1")
        )
        await transport.receive(try RPCWireEncoder.response(id: id, result: .object([:])))
        try await interrupt.value
    }

    func testAgentDeltasAreCoalescedAndFlushedBeforeTurnCompletion() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            deltaFlushInterval: .seconds(60)
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        let deltaCount = 2_000
        for _ in 0..<deltaCount {
            await transport.receive(
                try RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread-1"),
                        "turnId": .string("turn-1"),
                        "itemId": .string("message-1"),
                        "delta": .string("x"),
                    ])
                )
            )
        }
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-1"),
                        "status": .string("completed"),
                    ]),
                ])
            )
        )

        let coalescedDelta = await events.next()
        XCTAssertEqual(
            coalescedDelta,
            .agentDelta(
                threadID: "thread-1",
                turnID: "turn-1",
                delta: String(repeating: "x", count: deltaCount)
            )
        )
        let completed = await events.next()
        XCTAssertEqual(
            completed,
            .turnCompleted(
                threadID: "thread-1",
                turnID: "turn-1",
                status: .completed,
                message: nil
            )
        )
    }

    func testPendingAgentDeltaFlushesAfterConfiguredInterval() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" },
            deltaFlushInterval: .milliseconds(10)
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                    "delta": .string("Hello"),
                ])
            )
        )

        let received = expectation(description: "coalesced delta published on schedule")
        let consumer = Task {
            let event = await events.next()
            XCTAssertEqual(
                event,
                .agentDelta(threadID: "thread-1", turnID: "turn-1", delta: "Hello")
            )
            received.fulfill()
        }
        await fulfillment(of: [received], timeout: 0.1)
        await server.disconnect()
        _ = await consumer.result
    }

    func testDisconnectFinishesServerEventStream() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            versionProvider: { "codex-cli 0.144.4" }
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await events.next()

        let ended = expectation(description: "server event stream finished")
        let consumer = Task {
            if await events.next() == nil {
                ended.fulfill()
            }
        }
        await server.disconnect()
        await fulfillment(of: [ended], timeout: 0.1)
        consumer.cancel()
    }

    private func completeHandshake(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator
    ) async throws {
        let connect = Task { try await server.connect() }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(id, _, _) = try RPCMessageCodec.decode(initializeData) else {
            return XCTFail("Expected initialize request")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("test"),
                ])
            )
        )
        _ = await outgoing.next()
        _ = try await connect.value
    }

    private func threadResult(id: String) -> JSONValue {
        .object([
            "thread": .object(["id": .string(id)]),
            "cwd": .string("/tmp/project"),
            "model": .string("gpt-5-codex"),
            "modelProvider": .string("openai"),
            "sandbox": .string("workspace-write"),
            "approvalPolicy": .string("on-request"),
            "approvalsReviewer": .string("user"),
        ])
    }
}

private actor TestRPCTransport: RPCTransport {
    nonisolated let events: AsyncStream<RPCTransportEvent>
    nonisolated let outgoing: AsyncStream<Data>

    private let eventContinuation: AsyncStream<RPCTransportEvent>.Continuation
    private let outgoingContinuation: AsyncStream<Data>.Continuation
    private let stopDelay: Duration?
    private(set) var stopCount = 0
    private(set) var startCount = 0
    private(set) var sentData: [Data] = []
    private var shouldFailNextSend = false

    init(stopDelay: Duration? = nil) {
        self.stopDelay = stopDelay
        var eventContinuation: AsyncStream<RPCTransportEvent>.Continuation!
        events = AsyncStream { eventContinuation = $0 }
        self.eventContinuation = eventContinuation

        var outgoingContinuation: AsyncStream<Data>.Continuation!
        outgoing = AsyncStream { outgoingContinuation = $0 }
        self.outgoingContinuation = outgoingContinuation
    }

    func start() async throws {
        startCount += 1
    }

    func send(_ data: Data) async throws {
        if shouldFailNextSend {
            shouldFailNextSend = false
            throw TestTransportError.sendFailed
        }
        sentData.append(data)
        outgoingContinuation.yield(data)
    }

    func stop() async {
        stopCount += 1
        if let stopDelay {
            await Task.detached {
                try? await Task.sleep(for: stopDelay)
            }.value
        }
        eventContinuation.finish()
        outgoingContinuation.finish()
    }

    func receive(_ data: Data) {
        eventContinuation.yield(.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) {
        eventContinuation.yield(.terminated(exitCode: exitCode, stderrTail: stderr))
    }

    func closeEventStream() {
        eventContinuation.finish()
    }

    func failNextSend() {
        shouldFailNextSend = true
    }
}

private enum TestTransportError: Error {
    case sendFailed
}

private actor ServerAsyncGate {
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
