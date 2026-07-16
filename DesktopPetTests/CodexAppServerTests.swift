import XCTest
@testable import DesktopPet

final class CodexAppServerTests: XCTestCase {
    func testConnectWaitsForInitializeResponseBeforeInitializedNotification() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)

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

    func testChildExitFailsPendingRequestAndPublishesDisconnected() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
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

    func testRequestTimeoutFailsAndDisconnects() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestTimeout: .milliseconds(50)
        )
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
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
        var events = server.events.makeAsyncIterator()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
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

    func testEventStreamPreservesLargeOrderedBurst() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        for index in 0..<750 {
            await transport.receive(
                try RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object(["delta": .string("\(index)")])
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

        let received = expectation(description: "all ordered bridge events")
        let reader = Task {
            var deltas: [String] = []
            for await event in server.events {
                guard case let .agentDelta(delta) = event else { continue }
                deltas.append(delta)
                if deltas.count == 750 {
                    received.fulfill()
                    return deltas
                }
            }
            return deltas
        }

        await fulfillment(of: [received], timeout: 2)
        reader.cancel()
        let deltas = await reader.value
        await server.disconnect()
        XCTAssertEqual(deltas, (0..<750).map(String.init))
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
    nonisolated let events: AsyncStream<RPCTransportEvent>
    nonisolated let outgoing: AsyncStream<Data>

    private let eventContinuation: AsyncStream<RPCTransportEvent>.Continuation
    private let outgoingContinuation: AsyncStream<Data>.Continuation

    init() {
        var eventContinuation: AsyncStream<RPCTransportEvent>.Continuation!
        events = AsyncStream { eventContinuation = $0 }
        self.eventContinuation = eventContinuation

        var outgoingContinuation: AsyncStream<Data>.Continuation!
        outgoing = AsyncStream { outgoingContinuation = $0 }
        self.outgoingContinuation = outgoingContinuation
    }

    func start() async throws {}

    func send(_ data: Data) async throws {
        outgoingContinuation.yield(data)
    }

    func stop() async {
        eventContinuation.finish()
        outgoingContinuation.finish()
    }

    func receive(_ data: Data) {
        eventContinuation.yield(.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) {
        eventContinuation.yield(.terminated(exitCode: exitCode, stderrTail: stderr))
    }
}
