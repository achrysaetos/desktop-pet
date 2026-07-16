import XCTest
@testable import DesktopPet

final class CodexAppServerTests: XCTestCase {
    func testConnectWaitsForInitializeResponseBeforeInitializedNotification() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)

        let connect = Task { try await server.connect { _ in } }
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

    func testInvalidResumeRequestFallsBackToStartAndReturnsEffectiveConfiguration() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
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
                error: RPCError(code: -32600, message: "invalid resume request", data: nil)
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

    func testResumeDoesNotFallBackForOtherServerErrors() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.startOrResumeThread(
                cwd: "/tmp/project",
                savedThreadId: "unavailable-thread"
            )
        }
        let resumeValue = await outgoing.next()
        let resumeData = try XCTUnwrap(resumeValue)
        guard case let .request(resumeID, method, _) = try RPCMessageCodec.decode(resumeData) else {
            return XCTFail("Expected thread/resume request")
        }
        XCTAssertEqual(method, "thread/resume")
        await transport.receive(
            try RPCWireEncoder.failure(
                id: resumeID,
                error: RPCError(code: -32000, message: "backend unavailable", data: nil)
            )
        )

        do {
            _ = try await resume.value
            XCTFail("Expected resume error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, -32000)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await server.disconnect()
    }

    func testResumeTimeoutIsPropagatedWithoutFallback() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.startOrResumeThread(
                cwd: "/tmp/project",
                savedThreadId: "slow-thread"
            )
        }
        _ = await outgoing.next()

        do {
            _ = try await resume.value
            XCTFail("Expected resume timeout")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .requestTimedOut("thread/resume"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testResponsesAreCorrelatedWhenTheyArriveOutOfOrder() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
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
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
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

    func testInvalidKnownServerRequestGetsInvalidParamsWithoutCreatingCard() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("invalid-approval"),
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(1),
                    "cwd": .string("/tmp"),
                    "reason": .string("No command context"),
                ])
            )
        )

        let failureValue = await outgoing.next()
        let failureData = try XCTUnwrap(failureValue)
        guard case let .failure(id, error) = try RPCMessageCodec.decode(failureData) else {
            return XCTFail("Expected invalid-params response")
        }
        XCTAssertEqual(id, .string("invalid-approval"))
        XCTAssertEqual(error.code, -32602)
        guard case let .compatibilityError(message) = await events.next() else {
            return XCTFail("Expected compatibility error instead of a request card")
        }
        XCTAssertTrue(message.contains("item/commandExecution/requestApproval"))

        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("valid-approval"),
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "startedAtMs": .number(2),
                    "command": .string("git status"),
                    "cwd": .string("/tmp"),
                ])
            )
        )
        guard case let .pendingRequest(request) = await events.next() else {
            return XCTFail("Expected connection to remain usable")
        }
        XCTAssertEqual(request.id, .string("valid-approval"))
        await server.disconnect()
    }

    func testChildExitFailsPendingRequestAndPublishesDisconnected() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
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

    func testRequestTimeoutFailsAndDisconnects() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let turn = Task { try await server.startTurn(threadId: "thread", text: "hello") }
        _ = await outgoing.next()

        do {
            _ = try await turn.value
            XCTFail("Expected timeout")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .requestTimedOut("turn/start"))
        }
        guard case .disconnected = await events.next() else {
            return XCTFail("Expected timeout to disconnect the uncertain session")
        }
    }

    func testCancelledRequestRemovesContinuationAndConnectionRemainsUsable() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(1)
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let cancelledTurn = Task {
            try await server.startTurn(threadId: "thread", text: "cancel me")
        }
        let cancelledValue = await outgoing.next()
        let cancelledData = try XCTUnwrap(cancelledValue)
        guard case let .request(cancelledID, _, _) = try RPCMessageCodec.decode(cancelledData) else {
            return XCTFail("Expected turn/start")
        }
        cancelledTurn.cancel()
        do {
            _ = try await cancelledTurn.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        }

        await transport.receive(
            try RPCWireEncoder.response(
                id: cancelledID,
                result: .object(["turn": .object(["id": .string("late")])])
            )
        )

        let nextTurn = Task {
            try await server.startTurn(threadId: "thread", text: "next")
        }
        let nextValue = await outgoing.next()
        let nextData = try XCTUnwrap(nextValue)
        guard case let .request(nextID, _, _) = try RPCMessageCodec.decode(nextData) else {
            return XCTFail("Expected second turn/start")
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: nextID,
                result: .object(["turn": .object(["id": .string("next-turn")])])
            )
        )
        let nextTurnInfo = try await nextTurn.value
        XCTAssertEqual(nextTurnInfo.id, "next-turn")
        await server.disconnect()
    }

    func testMalformedMessageFailsPendingRequestAndDisconnects() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .seconds(1)
        )
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let turn = Task { try await server.startTurn(threadId: "thread", text: "hello") }
        _ = await outgoing.next()
        await transport.receive(Data("not-json".utf8))

        do {
            _ = try await turn.value
            XCTFail("Expected malformed transport to fail pending work")
        } catch let error as CodexBridgeError {
            guard case let .transportClosed(message) = error else {
                return XCTFail("Expected transport-closed error")
            }
            XCTAssertTrue(message.contains("Malformed app-server message"))
        }
        guard case let .disconnected(message) = await events.next() else {
            return XCTFail("Expected malformed transport to disconnect")
        }
        XCTAssertTrue(message.contains("Malformed app-server message"))
    }

    func testMalformedKnownNotificationDisconnectsWhileUnknownNotificationIsIgnored() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "future/notification",
                params: .object(["ignored": .bool(true)])
            )
        )
        let ignoredEvents = await events.values
        XCTAssertTrue(ignoredEvents.isEmpty)

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "turn/started",
                params: .object([:])
            )
        )
        guard case let .disconnected(message) = await events.next() else {
            return XCTFail("Expected malformed known notification to disconnect")
        }
        XCTAssertTrue(message.contains("Malformed app-server message"))
    }

    func testEventsAreIgnoredOnceShutdownBegins() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        let disconnect = Task { await server.disconnect() }
        await stopGate.waitUntilEntered()
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object(["delta": .string("late")])
            )
        )

        let lateEvents = await events.values
        XCTAssertFalse(lateEvents.contains(.agentDelta("late")))

        await stopGate.open()
        await disconnect.value
    }

    func testEventStreamPreservesLargeOrderedBurst() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )

        for index in 0..<750 {
            await transport.receive(
                try RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("\(index)"),
                    ])
                )
            )
        }
        await transport.receive(
            try RPCWireEncoder.request(
                id: .string("barrier"),
                method: "future/barrier",
                params: .object([:])
            )
        )
        let barrierValue = await outgoing.next()
        let barrierData = try XCTUnwrap(barrierValue)
        guard case let .failure(id, _) = try RPCMessageCodec.decode(barrierData) else {
            return XCTFail("Expected barrier response")
        }
        XCTAssertEqual(id, .string("barrier"))

        let recordedEvents = await events.values
        let deltas = recordedEvents.compactMap { event -> String? in
            guard case let .agentDelta(delta) = event else { return nil }
            return delta
        }
        await server.disconnect()
        XCTAssertEqual(deltas, (0..<750).map(String.init))
    }

    private func completeHandshake(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator,
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void = { _ in }
    ) async throws {
        let connect = Task { try await server.connect(eventHandler: eventHandler) }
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
                    "userAgent": .string("codex-app-server/0.144.4"),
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
    nonisolated let outgoing: AsyncStream<Data>

    private let outgoingContinuation: AsyncStream<Data>.Continuation
    private let stopGate: AsyncStopGate?
    private var eventHandler: (@Sendable (RPCTransportEvent) async -> Void)?

    init(stopGate: AsyncStopGate? = nil) {
        self.stopGate = stopGate
        var outgoingContinuation: AsyncStream<Data>.Continuation!
        outgoing = AsyncStream { outgoingContinuation = $0 }
        self.outgoingContinuation = outgoingContinuation
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws {
        self.eventHandler = eventHandler
    }

    func send(_ data: Data) async throws {
        outgoingContinuation.yield(data)
    }

    func stop() async {
        await stopGate?.stop()
        eventHandler = nil
        outgoingContinuation.finish()
    }

    func receive(_ data: Data) async {
        await eventHandler?(.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) async {
        await eventHandler?(.terminated(exitCode: exitCode, stderrTail: stderr))
    }
}

private actor AsyncStopGate {
    private var isEntered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopContinuation: CheckedContinuation<Void, Never>?

    func stop() async {
        isEntered = true
        entryWaiters.forEach { $0.resume() }
        entryWaiters.removeAll()
        guard !isOpen else { return }
        await withCheckedContinuation { stopContinuation = $0 }
    }

    func waitUntilEntered() async {
        guard !isEntered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func open() {
        isOpen = true
        stopContinuation?.resume()
        stopContinuation = nil
    }
}

private actor CodexEventRecorder {
    private var buffered: [CodexEvent] = []
    private var waiters: [CheckedContinuation<CodexEvent, Never>] = []

    var values: [CodexEvent] { buffered }

    func record(_ event: CodexEvent) {
        if waiters.isEmpty {
            buffered.append(event)
        } else {
            waiters.removeFirst().resume(returning: event)
        }
    }

    func next() async -> CodexEvent {
        if !buffered.isEmpty {
            return buffered.removeFirst()
        }
        return await withCheckedContinuation { waiters.append($0) }
    }
}
