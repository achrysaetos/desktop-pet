import XCTest
@testable import DesktopPet

final class CodexAppServerTests: XCTestCase {
    func testConnectUsesRealtimeInitializeOnlyForVerifiedRealtimeLaunch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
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
        XCTAssertEqual(params, CodexRequestFactory.initializeParams(realtimeEnabled: true))

        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.145.0"),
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
        XCTAssertEqual(info.codexVersion, "0.145.0")
        XCTAssertEqual(info.codexHome, "/Users/test/.codex")
        XCTAssertNil(info.warning)
        XCTAssertEqual(info.liveVoiceAvailability, .available)
    }

    func testConnectKeepsVoiceUnavailableAfterTextOnlyLaunchEvenWithExactInitializedVersion() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .textOnly,
                preflight: .unsupported(version: "0.144.4")
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: "codex-app-server/0.145.0"
        )

        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .unsupportedCodexVersion(expected: "0.145.0", detected: "0.145.0")
            )
        )
    }

    func testConnectRejectsSuffixedInitializedVersionsForRealtimeLaunch() async throws {
        for version in ["0.145.0-alpha", "0.145.0-dev", "0.145.0+local"] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .realtimeV3,
                    preflight: .verified
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/\(version)",
                expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
            )

            XCTAssertEqual(info.codexVersion, version)
            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(
                    .launchVersionDisagreement(
                        expected: "0.145.0",
                        preflight: "0.145.0",
                        initialized: version
                    )
                )
            )
            XCTAssertNotNil(info.warning)
        }
    }

    func testConnectKeepsTextConnectionUsableForVerifiedLaunchAndInitializedMismatch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: "codex-app-server/0.144.4",
            expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )

        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .launchVersionDisagreement(
                    expected: "0.145.0",
                    preflight: "0.145.0",
                    initialized: "0.144.4"
                )
            )
        )
        XCTAssertNotNil(info.warning)
    }

    func testConnectRejectsMissingInitializedVersionForVerifiedRealtimeLaunch() async throws {
        let transport = TestRPCTransport(
            startInfo: RPCTransportStartInfo(
                launchMode: .realtimeV3,
                preflight: .verified
            )
        )
        let info = try await connect(
            transport: transport,
            initializedUserAgent: nil,
            expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )

        XCTAssertEqual(info.codexVersion, "unknown")
        XCTAssertEqual(
            info.liveVoiceAvailability,
            .unavailable(
                .launchVersionDisagreement(
                    expected: "0.145.0",
                    preflight: "0.145.0",
                    initialized: "unknown"
                )
            )
        )
        XCTAssertNotNil(info.warning)
    }

    func testConnectUsesTextCapabilitiesForFailedAndUnparseablePreflight() async throws {
        for preflight in [CodexVersionPreflight.unavailable, .unsupported(version: nil)] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .textOnly,
                    preflight: preflight
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/0.144.4",
                expectedInitializeParams: CodexRequestFactory.initializeParams(realtimeEnabled: false)
            )

            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(.versionCheckUnavailable(expected: "0.145.0"))
            )
        }
    }

    func testConnectWarnsWhenUnavailablePreflightDisagreesWithExactInitializedVersion() async throws {
        for preflight in [CodexVersionPreflight.unavailable, .unsupported(version: nil)] {
            let transport = TestRPCTransport(
                startInfo: RPCTransportStartInfo(
                    launchMode: .textOnly,
                    preflight: preflight
                )
            )
            let info = try await connect(
                transport: transport,
                initializedUserAgent: "codex-app-server/0.145.0"
            )

            XCTAssertEqual(
                info.liveVoiceAvailability,
                .unavailable(.versionCheckUnavailable(expected: "0.145.0"))
            )
            XCTAssertNotNil(info.warning)
        }
    }

    func testRealtimeStartAndStopUseExactV3RequestsAndAcceptEmptyResponses() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let start = Task {
            try await server.startRealtime(
                threadID: "thread-voice",
                offerSDP: "v=0\r\no=desktop-pet"
            )
        }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, startParams) =
            try RPCMessageCodec.decode(startData)
        else {
            return XCTFail("Expected realtime start request")
        }
        XCTAssertEqual(startMethod, "thread/realtime/start")
        XCTAssertEqual(
            startParams,
            .object([
                "threadId": .string("thread-voice"),
                "version": .string("v3"),
                "outputModality": .string("audio"),
                "transport": .object([
                    "type": .string("webrtc"),
                    "sdp": .string("v=0\r\no=desktop-pet"),
                ]),
            ])
        )
        await transport.receive(
            try RPCWireEncoder.response(id: startID, result: .object([:]))
        )
        try await start.value

        let stop = Task {
            try await server.stopRealtime(threadID: "thread-voice")
        }
        let stopValue = await outgoing.next()
        let stopData = try XCTUnwrap(stopValue)
        guard case let .request(stopID, stopMethod, stopParams) =
            try RPCMessageCodec.decode(stopData)
        else {
            return XCTFail("Expected realtime stop request")
        }
        XCTAssertEqual(stopMethod, "thread/realtime/stop")
        XCTAssertEqual(stopParams, .object(["threadId": .string("thread-voice")]))
        await transport.receive(
            try RPCWireEncoder.response(id: stopID, result: .object([:]))
        )
        try await stop.value
        await server.disconnect()
    }

    func testRealtimeStartRejectsEveryResponseExceptExactEmptyObjectWithoutDisconnecting() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let events = CodexEventRecorder()
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { await events.record($0) }
        )
        _ = await events.next()

        for invalidResult in [
            JSONValue.array([]),
            .object(["accepted": .bool(true)]),
        ] {
            let start = Task {
                try await server.startRealtime(
                    threadID: "thread-invalid",
                    offerSDP: "offer"
                )
            }
            let value = await outgoing.next()
            let data = try XCTUnwrap(value)
            guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
                return XCTFail("Expected realtime start request")
            }
            XCTAssertEqual(method, "thread/realtime/start")
            await transport.receive(
                try RPCWireEncoder.response(id: id, result: invalidResult)
            )
            do {
                try await start.value
                XCTFail("Expected invalid realtime start response")
            } catch let error as RealtimeRequestError {
                XCTAssertEqual(error, .invalidStartResponse)
            }
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let publishedEvents = await events.values
        let stopCallCount = await transport.stopCallCount
        XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
        XCTAssertEqual(stopCallCount, 0)
        await server.disconnect()
    }

    func testRealtimeTimeoutsAreRequestLocalAndLeaveTextRequestsUsable() async throws {
        for operation in RealtimeOperation.allCases {
            let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
            var outgoing = transport.outgoing.makeAsyncIterator()
            let server = CodexAppServer(
                transport: transport,
                requestTimeout: .milliseconds(20)
            )
            let events = CodexEventRecorder()
            try await completeRealtimeHandshake(
                server: server,
                transport: transport,
                outgoing: &outgoing,
                eventHandler: { await events.record($0) }
            )
            _ = await events.next()

            let realtime = operation.task(on: server)
            let requestValue = await outgoing.next()
            let requestData = try XCTUnwrap(requestValue)
            guard case let .request(_, method, _) = try RPCMessageCodec.decode(requestData) else {
                return XCTFail("Expected realtime request")
            }
            XCTAssertEqual(method, operation.method)

            do {
                try await realtime.value
                XCTFail("Expected realtime timeout")
            } catch let error as CodexBridgeError {
                XCTAssertEqual(error, .requestTimedOut(operation.method))
            }

            try await assertModelListStillWorks(
                server: server,
                transport: transport,
                outgoing: &outgoing
            )
            let publishedEvents = await events.values
            let stopCallCount = await transport.stopCallCount
            XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
            XCTAssertEqual(stopCallCount, 0)
            await server.disconnect()
        }
    }

    func testRealtimeCancellationRemovesOnlyItsRequestAndLateResponsesAreIgnored() async throws {
        for operation in RealtimeOperation.allCases {
            let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
            var outgoing = transport.outgoing.makeAsyncIterator()
            let server = CodexAppServer(
                transport: transport,
                requestTimeout: .milliseconds(20)
            )
            let events = CodexEventRecorder()
            try await completeRealtimeHandshake(
                server: server,
                transport: transport,
                outgoing: &outgoing,
                eventHandler: { await events.record($0) }
            )
            _ = await events.next()

            let realtime = operation.task(on: server)
            let requestValue = await outgoing.next()
            let requestData = try XCTUnwrap(requestValue)
            guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
                return XCTFail("Expected realtime request")
            }
            XCTAssertEqual(method, operation.method)
            realtime.cancel()
            do {
                try await realtime.value
                XCTFail("Expected realtime cancellation")
            } catch is CancellationError {
            }

            await transport.receive(
                try RPCWireEncoder.response(id: id, result: .object([:]))
            )
            try await Task.sleep(for: .milliseconds(40))

            try await assertModelListStillWorks(
                server: server,
                transport: transport,
                outgoing: &outgoing
            )
            let publishedEvents = await events.values
            let stopCallCount = await transport.stopCallCount
            XCTAssertFalse(publishedEvents.contains(where: \.isDisconnected))
            XCTAssertEqual(stopCallCount, 0)
            await server.disconnect()
        }
    }

    func testRealtimeTimeoutAndCancellationSettleWhileTheWriterIsSuspended() async throws {
        for shouldCancel in [false, true] {
            let sendController = TestSendController()
            let transport = TestRPCTransport(
                startInfo: Self.realtimeStartInfo,
                sendController: sendController
            )
            var outgoing = transport.outgoing.makeAsyncIterator()
            let server = CodexAppServer(
                transport: transport,
                requestTimeout: .milliseconds(20)
            )
            try await completeRealtimeHandshake(
                server: server,
                transport: transport,
                outgoing: &outgoing
            )

            await sendController.suspendNextSend()
            let realtime = Task {
                try await server.startRealtime(
                    threadID: "thread-stalled",
                    offerSDP: "offer"
                )
            }
            let suspendedData = await sendController.waitForSuspendedData()
            guard case let .request(_, method, _) = try RPCMessageCodec.decode(suspendedData) else {
                return XCTFail("Expected stalled realtime request")
            }
            XCTAssertEqual(method, "thread/realtime/start")
            if shouldCancel {
                realtime.cancel()
            }

            do {
                try await realtime.value
                XCTFail(shouldCancel ? "Expected cancellation" : "Expected timeout")
            } catch is CancellationError {
                XCTAssertTrue(shouldCancel)
            } catch let error as CodexBridgeError {
                XCTAssertFalse(shouldCancel)
                XCTAssertEqual(error, .requestTimedOut("thread/realtime/start"))
            }
            let stopCallsBeforeDisconnect = await transport.stopCallCount
            XCTAssertEqual(stopCallsBeforeDisconnect, 0)

            await server.disconnect()
            let stopCallsAfterDisconnect = await transport.stopCallCount
            let suspendedSendCount = await sendController.suspendedSendCount
            XCTAssertEqual(stopCallsAfterDisconnect, 1)
            XCTAssertEqual(suspendedSendCount, 0)
        }
    }

    func testWriterStartsFreshWorkerAfterTheQueueDrainsCompletely() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let writerLifecycle = WriterLifecycleRecorder()
        let server = CodexAppServer(
            transport: transport,
            writerLifecycleObserver: writerLifecycle.record
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        _ = await writerLifecycle.nextRetiredWriter()
        _ = await writerLifecycle.nextRetiredWriter()

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let firstWriterID = await writerLifecycle.nextStartedWriter()
        let firstRetiredWriterID = await writerLifecycle.nextRetiredWriter()
        XCTAssertEqual(firstRetiredWriterID, firstWriterID)

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let secondWriterID = await writerLifecycle.nextStartedWriter()
        let secondRetiredWriterID = await writerLifecycle.nextRetiredWriter()
        XCTAssertEqual(secondRetiredWriterID, secondWriterID)
        XCTAssertNotEqual(secondWriterID, firstWriterID)
        await server.disconnect()
    }

    func testEarlyServerRequestWriterSurvivesTransportStartReturning() async throws {
        let startController = TestStartController()
        await startController.suspendNextStart()
        let sendController = TestSendController()
        await sendController.suspendNextSend()
        let initializeAttempted = expectation(description: "initialize attempted")
        let transport = TestRPCTransport(
            startController: startController,
            sendController: sendController,
            attemptedMessageObserver: { message in
                if message.methodName == "initialize" {
                    initializeAttempted.fulfill()
                }
            }
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let writerLifecycle = WriterLifecycleRecorder()
        let server = CodexAppServer(
            transport: transport,
            writerLifecycleObserver: writerLifecycle.record
        )
        let connect = Task { try await server.connect { _ in } }
        await startController.waitUntilStartIsSuspended()

        let earlyCallback = Task {
            await transport.receive(
                try! RPCWireEncoder.request(
                    id: .string("early-server-request"),
                    method: "future/request",
                    params: .object([:])
                )
            )
        }
        let earlyReplyData = await sendController.waitForSuspendedData()
        guard case let .failure(earlyReplyID, earlyReplyError) =
            try RPCMessageCodec.decode(earlyReplyData)
        else {
            return XCTFail("Expected the early method-not-supported reply")
        }
        XCTAssertEqual(earlyReplyID, .string("early-server-request"))
        XCTAssertEqual(earlyReplyError.code, -32601)

        await startController.releaseSuspendedStart()
        _ = await writerLifecycle.nextAdvancedGeneration()
        await sendController.resumeSuspendedSends()
        _ = await outgoing.next()

        await fulfillment(of: [initializeAttempted], timeout: 0.2)
        let attempts = await transport.attemptedMessages
        guard
            case let .request(initializeID, initializeMethod, _)? =
                attempts.last(where: { $0.methodName == "initialize" })
        else {
            await server.disconnect()
            _ = try? await connect.value
            await earlyCallback.value
            return
        }
        XCTAssertEqual(initializeMethod, "initialize")
        _ = await outgoing.next()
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
        _ = await outgoing.next()
        _ = try await connect.value
        await earlyCallback.value
        await server.disconnect()
    }

    func testReconnectWaitsForOldWriterAndFencesItsQueuedBytesFromTheNewGeneration() async throws {
        let sendController = TestSendController()
        let transport = TestRPCTransport(
            startInfo: Self.realtimeStartInfo,
            sendController: sendController
        )
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        await sendController.suspendNextSend(holdFailureAfterStop: true)
        let oldFirst = Task { try await server.listModels() }
        let suspendedData = await sendController.waitForSuspendedData()
        guard case let .request(_, oldFirstMethod, _) =
            try RPCMessageCodec.decode(suspendedData)
        else {
            return XCTFail("Expected stalled old-generation request")
        }
        XCTAssertEqual(oldFirstMethod, "model/list")
        let oldSecond = Task { try await server.startThread(cwd: "/tmp/old") }
        oldSecond.cancel()
        do {
            _ = try await oldSecond.value
            XCTFail("Expected queued old-generation cancellation")
        } catch is CancellationError {
        }

        let disconnectState = CompletionState()
        let disconnect = Task {
            await server.disconnect()
            await disconnectState.markComplete()
        }
        await sendController.waitUntilFailureIsHeld()
        let completedWhileWriterHeld = await disconnectState.isComplete
        XCTAssertFalse(completedWhileWriterHeld)
        await sendController.releaseHeldFailure()
        await disconnect.value
        let completedAfterWriterReleased = await disconnectState.isComplete
        XCTAssertTrue(completedAfterWriterReleased)

        await assertTransportClosed(oldFirst)

        let reconnect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, initializeParams) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected new-generation initialize")
        }
        XCTAssertEqual(initializeMethod, "initialize")
        XCTAssertEqual(
            initializeParams,
            CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: initializeID,
                result: Self.realtimeInitializeResult
            )
        )
        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        _ = try await reconnect.value

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let attemptedMessages = await transport.attemptedMessages
        let attemptedMethods = attemptedMessages.map(\.methodName)
        XCTAssertEqual(
            attemptedMethods,
            [
                "initialize",
                "initialized",
                "model/list",
                "initialize",
                "initialized",
                "model/list",
            ]
        )
        await server.disconnect()
    }

    func testStartReturningAfterShutdownCannotInitializeOrPoisonTheReplacementConnection() async throws {
        let startController = TestStartController()
        await startController.suspendNextStart()
        let transport = TestRPCTransport(startController: startController)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let retiredConnectFinished = expectation(description: "retired connect finished")
        let retiredConnectState = CompletionState()
        let retiredConnect = Task {
            do {
                let info = try await server.connect { _ in }
                await retiredConnectState.markComplete()
                retiredConnectFinished.fulfill()
                return info
            } catch {
                await retiredConnectState.markComplete()
                retiredConnectFinished.fulfill()
                throw error
            }
        }
        await startController.waitUntilStartIsSuspended()

        await server.disconnect()

        let replacementConnect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected replacement initialize request")
        }
        XCTAssertEqual(initializeMethod, "initialize")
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
        _ = await outgoing.next()
        _ = try await replacementConnect.value

        await startController.releaseSuspendedStart()
        await fulfillment(of: [retiredConnectFinished], timeout: 0.2)
        let retiredConnectCompleted = await retiredConnectState.isComplete
        if !retiredConnectCompleted {
            retiredConnect.cancel()
        }
        do {
            _ = try await retiredConnect.value
            XCTFail("Expected the retired startup to fail")
        } catch let error as CodexBridgeError {
            guard case .transportClosed = error else {
                return XCTFail("Expected transport-closed startup failure, got \(error)")
            }
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        await server.disconnect()
    }

    func testPaginatedRequestCannotResumeIntoAReplacementConnectionAfterShutdown() async throws {
        let completionGate = RequestCompletionGate(method: "model/list")
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(
            transport: transport,
            requestCompletionObserver: { method in
                await completionGate.waitIfTarget(method)
            }
        )
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let retiredListFinished = expectation(description: "retired paginated request finished")
        let retiredListState = CompletionState()
        let retiredList = Task {
            do {
                let models = try await server.listModels()
                await retiredListState.markComplete()
                retiredListFinished.fulfill()
                return models
            } catch {
                await retiredListState.markComplete()
                retiredListFinished.fulfill()
                throw error
            }
        }
        let pageValue = await outgoing.next()
        let pageData = try XCTUnwrap(pageValue)
        guard case let .request(pageID, pageMethod, _) =
            try RPCMessageCodec.decode(pageData)
        else {
            return XCTFail("Expected first model page request")
        }
        XCTAssertEqual(pageMethod, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(
                id: pageID,
                result: .object([
                    "data": .array([
                        modelObject(id: "model-a", model: "gpt-a", isDefault: true),
                    ]),
                    "nextCursor": .string("page-2"),
                ])
            )
        )
        await completionGate.waitUntilTargetIsBlocked()

        await server.disconnect()
        let replacementConnect = Task { try await server.connect { _ in } }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected replacement initialize request")
        }
        XCTAssertEqual(initializeMethod, "initialize")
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
        _ = await outgoing.next()
        _ = try await replacementConnect.value

        await completionGate.open()
        await fulfillment(of: [retiredListFinished], timeout: 0.2)
        let retiredListCompleted = await retiredListState.isComplete
        if !retiredListCompleted {
            retiredList.cancel()
        }
        do {
            _ = try await retiredList.value
            XCTFail("Expected the retired pagination to fail")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .notConnected)
        }

        try await assertModelListStillWorks(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        await server.disconnect()
    }

    func testStaleTransportDataCallbackCannotPublishIntoAReplacementConnection() async throws {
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
        await server.disconnect()

        let reconnect = Task {
            try await server.connect { await events.record($0) }
        }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(initializeID, initializeMethod, _) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected replacement initialize request")
        }
        XCTAssertEqual(initializeMethod, "initialize")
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
        _ = await outgoing.next()
        _ = try await reconnect.value
        _ = await events.next()

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("stale"),
                ])
            ),
            handlerAt: 0
        )
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("current"),
                ])
            ),
            handlerAt: 1
        )

        let delivered = await events.next()
        XCTAssertEqual(delivered.deltaText, "current")
        await server.disconnect()
    }

    func testStaleTransportTerminationCallbackCannotShutDownAReplacementConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
        await server.disconnect()
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        await transport.terminate(
            exitCode: 9,
            stderr: "retired process",
            handlerAt: 0
        )

        do {
            try await server.startRealtime(threadID: "thread", offerSDP: "offer")
            XCTFail("Expected text-only realtime unavailability")
        } catch let error as RealtimeRequestError {
            XCTAssertEqual(error, .unavailable)
        }
        await server.disconnect()
    }

    func testRealtimeStartUnavailableDoesNotAllocateAnIDOrEnqueueAWrite() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        do {
            try await server.startRealtime(threadID: "thread", offerSDP: "offer")
            XCTFail("Expected unavailable realtime start")
        } catch let error as RealtimeRequestError {
            XCTAssertEqual(error, .unavailable)
        }

        let models = Task { try await server.listModels() }
        let value = await outgoing.next()
        let data = try XCTUnwrap(value)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(data) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(id, .integer(2))
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["data": .array([])])
            )
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])

        let turn = Task {
            try await server.startTurn(
                threadId: "thread-1",
                text: "Text still works",
                overrides: .inherited
            )
        }
        let turnValue = await outgoing.next()
        let turnData = try XCTUnwrap(turnValue)
        guard case let .request(turnID, turnMethod, _) =
            try RPCMessageCodec.decode(turnData)
        else {
            return XCTFail("Expected turn/start request")
        }
        XCTAssertEqual(turnMethod, "turn/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: turnID,
                result: .object([
                    "turn": .object(["id": .string("ordinary-turn")]),
                ])
            )
        )
        let receivedTurn = try await turn.value
        XCTAssertEqual(receivedTurn.id, "ordinary-turn")
        await server.disconnect()
    }

    func testRealtimeStartThenStopAreWrittenInFIFOOrderWhileStartResponseIsPending() async throws {
        let transport = TestRPCTransport(startInfo: Self.realtimeStartInfo)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeRealtimeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )

        let start = Task {
            try await server.startRealtime(threadID: "thread", offerSDP: "offer")
        }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        let stop = Task {
            try await server.stopRealtime(threadID: "thread")
        }
        let stopValue = await outgoing.next()
        let stopData = try XCTUnwrap(stopValue)
        guard
            case let .request(startID, startMethod, _) = try RPCMessageCodec.decode(startData),
            case let .request(stopID, stopMethod, _) = try RPCMessageCodec.decode(stopData)
        else {
            return XCTFail("Expected realtime start and stop requests")
        }
        XCTAssertEqual([startMethod, stopMethod], [
            "thread/realtime/start",
            "thread/realtime/stop",
        ])

        await transport.receive(
            try RPCWireEncoder.response(id: stopID, result: .object([:]))
        )
        await transport.receive(
            try RPCWireEncoder.response(id: startID, result: .object([:]))
        )
        try await stop.value
        try await start.value
        await server.disconnect()
    }

    func testTransportCallbackWaitsForApplicationReduction() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let gate = AsyncEventGate()
        let completion = CompletionState()

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                if case .agentDelta = event {
                    await gate.wait()
                }
            }
        )

        let delivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
            await completion.markComplete()
        }
        await gate.waitUntilEntered()
        let completedWhileBlocked = await completion.isComplete
        XCTAssertFalse(completedWhileBlocked)

        await gate.open()
        await delivery.value
        let completedAfterOpening = await completion.isComplete
        XCTAssertTrue(completedAfterOpening)
        await server.disconnect()
    }

    func testDisconnectedWaitsForInFlightApplicationReduction() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let reductionGate = AsyncEventGate()
        let trace = ApplicationDeliveryTrace()
        let disconnectedEntered = expectation(
            description: "disconnected entered while reduction was blocked"
        )
        disconnectedEntered.isInverted = true

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                switch event {
                case .agentDelta:
                    await trace.record("delta-entered")
                    await reductionGate.wait()
                    await trace.record("delta-completed")
                case .disconnected:
                    await trace.record("disconnected")
                    disconnectedEntered.fulfill()
                default:
                    break
                }
            }
        )

        let delivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
        }
        await reductionGate.waitUntilEntered()

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await stopGate.waitUntilEntered()
        await stopGate.open()
        await fulfillment(of: [disconnectedEntered], timeout: 0.1)

        await reductionGate.open()
        await delivery.value
        await termination.value

        let entries = await trace.entries
        let disconnectedCount = await trace.disconnectedCount
        XCTAssertEqual(entries, [
            "delta-entered",
            "delta-completed",
            "disconnected",
        ])
        XCTAssertEqual(disconnectedCount, 1)
    }

    func testShutdownDrainsOverlappingApplicationReductionsAndRejectsLateEvents() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let olderGate = AsyncEventGate()
        let newerGate = AsyncEventGate()
        let trace = ApplicationDeliveryTrace()
        let disconnectedEntered = expectation(
            description: "disconnected entered while older reduction was blocked"
        )
        disconnectedEntered.isInverted = true

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                switch event.deltaText {
                case "older":
                    await trace.record("older-entered")
                    await olderGate.wait()
                    await trace.record("older-completed")
                case "newer":
                    await trace.record("newer-entered")
                    await newerGate.wait()
                    await trace.record("newer-completed")
                case "late":
                    await trace.record("late-entered")
                default:
                    if case .disconnected = event {
                        await trace.record("disconnected")
                        disconnectedEntered.fulfill()
                    }
                }
            }
        )

        let olderDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("older-item"),
                        "delta": .string("older"),
                    ])
                )
            )
        }
        await olderGate.waitUntilEntered()

        let newerDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("newer-item"),
                        "delta": .string("newer"),
                    ])
                )
            )
        }
        await newerGate.waitUntilEntered()
        await newerGate.open()
        await newerDelivery.value

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await stopGate.waitUntilEntered()
        let lateDelivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("late-item"),
                        "delta": .string("late"),
                    ])
                ),
                handlerAt: 0
            )
        }
        await lateDelivery.value
        await stopGate.open()
        await fulfillment(of: [disconnectedEntered], timeout: 0.1)

        await olderGate.open()
        await olderDelivery.value
        await termination.value

        let entries = await trace.entries
        XCTAssertEqual(entries, [
            "older-entered",
            "newer-entered",
            "newer-completed",
            "older-completed",
            "disconnected",
        ])
    }

    func testNonterminalHandlerDisconnectDoesNotAwaitItsOwnDelivery() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let handlerEntry = AsyncEventGate()
        let handlerCompletion = CompletionState()
        let reentrantDisconnectReturned = expectation(
            description: "nonterminal handler disconnect returned"
        )

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                guard case .agentDelta = event else { return }
                await handlerEntry.signalEntry()
                await server.disconnect()
                await handlerCompletion.markComplete()
                reentrantDisconnectReturned.fulfill()
            }
        )

        let delivery = Task {
            await transport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
        }
        await handlerEntry.waitUntilEntered()
        await fulfillment(of: [reentrantDisconnectReturned], timeout: 0.2)

        if await handlerCompletion.isComplete {
            await delivery.value
            await server.disconnect()
        }
    }

    func testDelayedHandlerChildDisconnectWaitsAfterInvocationCompletes() async throws {
        let stopGate = AsyncStopGate()
        let transport = TestRPCTransport(stopGate: stopGate)
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let childRelease = AsyncEventGate()
        let childReturned = AsyncEventGate()
        let disconnectReturnedEarly = expectation(
            description: "delayed inherited child returned before shutdown completed"
        )
        disconnectReturnedEarly.isInverted = true

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                guard case .agentDelta = event else { return }
                Task {
                    await childRelease.wait()
                    await server.disconnect()
                    disconnectReturnedEarly.fulfill()
                    await childReturned.signalEntry()
                }
                await childRelease.waitUntilEntered()
            }
        )

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("first"),
                ])
            )
        )
        await childRelease.open()
        await stopGate.waitUntilEntered()
        await fulfillment(of: [disconnectReturnedEarly], timeout: 0.1)

        await stopGate.open()
        await childReturned.waitUntilEntered()
    }

    func testHandlerDisconnectingDifferentServerAtSameEpochWaitsForShutdown() async throws {
        let firstTransport = TestRPCTransport()
        let secondStopGate = AsyncStopGate()
        let secondTransport = TestRPCTransport(stopGate: secondStopGate)
        var firstOutgoing = firstTransport.outgoing.makeAsyncIterator()
        var secondOutgoing = secondTransport.outgoing.makeAsyncIterator()
        let firstServer = CodexAppServer(transport: firstTransport)
        let secondServer = CodexAppServer(transport: secondTransport)
        let disconnectReturned = AsyncEventGate()
        let disconnectReturnedEarly = expectation(
            description: "cross-server disconnect returned before shutdown completed"
        )
        disconnectReturnedEarly.isInverted = true

        try await completeHandshake(
            server: secondServer,
            transport: secondTransport,
            outgoing: &secondOutgoing
        )
        try await completeHandshake(
            server: firstServer,
            transport: firstTransport,
            outgoing: &firstOutgoing,
            eventHandler: { event in
                guard case .agentDelta = event else { return }
                await secondServer.disconnect()
                disconnectReturnedEarly.fulfill()
                await disconnectReturned.signalEntry()
            }
        )

        let delivery = Task {
            await firstTransport.receive(
                try! RPCWireEncoder.notification(
                    method: "item/agentMessage/delta",
                    params: .object([
                        "threadId": .string("thread"),
                        "turnId": .string("turn"),
                        "itemId": .string("item"),
                        "delta": .string("first"),
                    ])
                )
            )
        }
        await secondStopGate.waitUntilEntered()
        await fulfillment(of: [disconnectReturnedEarly], timeout: 0.1)

        await secondStopGate.open()
        await disconnectReturned.waitUntilEntered()
        await delivery.value
        await firstServer.disconnect()
    }

    func testExternalDuplicateDisconnectWaitsForShutdownBeforeReconnect() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let terminalGate = AsyncEventGate()
        let duplicateDisconnectReturned = expectation(
            description: "external duplicate disconnect returned during shutdown"
        )
        duplicateDisconnectReturned.isInverted = true

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                guard case .disconnected = event else { return }
                await terminalGate.wait()
            }
        )

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await terminalGate.waitUntilEntered()
        let duplicateDisconnect = Task {
            await server.disconnect()
            duplicateDisconnectReturned.fulfill()
        }
        await fulfillment(of: [duplicateDisconnectReturned], timeout: 0.1)

        await terminalGate.open()
        await termination.value
        await duplicateDisconnect.value

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing
        )
        let startCallCount = await transport.startCallCount
        XCTAssertEqual(startCallCount, 2)
        await server.disconnect()
    }

    func testReentrantDisconnectReturnsInsideTerminalHandler() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let terminalGate = AsyncEventGate()
        let reentrantDisconnectReturned = expectation(
            description: "reentrant disconnect returned"
        )

        try await completeHandshake(
            server: server,
            transport: transport,
            outgoing: &outgoing,
            eventHandler: { event in
                guard case .disconnected = event else { return }
                Task {
                    await server.disconnect()
                    reentrantDisconnectReturned.fulfill()
                }
                await terminalGate.wait()
            }
        )

        let termination = Task {
            await transport.terminate(exitCode: 7, stderr: "closed")
        }
        await terminalGate.waitUntilEntered()
        await fulfillment(of: [reentrantDisconnectReturned], timeout: 0.2)

        await terminalGate.open()
        await termination.value
    }

    func testExplicitResumeLeavesUnavailableFallbackToTheCaller() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let resume = Task {
            try await server.resumeThread(
                threadId: "stale-thread",
                cwd: "/tmp/project"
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

        do {
            _ = try await resume.value
            XCTFail("Expected unavailable resume error")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, -32600)
        }

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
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

    func testListsExactRecentThreadsAndParsesSummaryMetadata() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task {
            try await server.listRecentThreads(cwd: "/tmp/project", limit: 10)
        }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, params) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected thread/list request")
        }
        XCTAssertEqual(method, "thread/list")
        XCTAssertEqual(params, CodexRequestFactory.listThreadsParams(cwd: "/tmp/project", limit: 10))

        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object([
                    "data": .array([
                        threadObject(
                            id: "thread-1",
                            name: "Parser cleanup",
                            preview: "Simplify the parser",
                            recencyAt: 1_700_000_000
                        ),
                        threadObject(
                            id: "foreign",
                            cwd: "/tmp/other",
                            preview: "Ignore me",
                            recencyAt: 1_800_000_000
                        ),
                    ]),
                    "nextCursor": .null,
                ])
            )
        )

        let summaries = try await listing.value
        XCTAssertEqual(
            summaries,
            [
                ThreadSummary(
                    id: "thread-1",
                    name: "Parser cleanup",
                    preview: "Simplify the parser",
                    cwd: "/tmp/project",
                    recencyDate: Date(timeIntervalSince1970: 1_700_000_000)
                ),
            ]
        )
        await server.disconnect()
    }

    func testListsAllVisibleModelPages() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task { try await server.listModels() }
        let firstValue = await outgoing.next()
        let firstData = try XCTUnwrap(firstValue)
        guard case let .request(firstID, firstMethod, firstParams) = try RPCMessageCodec.decode(firstData) else {
            return XCTFail("Expected first model/list request")
        }
        XCTAssertEqual(firstMethod, "model/list")
        XCTAssertEqual(firstParams, CodexRequestFactory.listModelsParams(cursor: nil))
        await transport.receive(
            try RPCWireEncoder.response(
                id: firstID,
                result: .object([
                    "data": .array([modelObject(id: "default", model: "gpt-5.2-codex", isDefault: true)]),
                    "nextCursor": .string("page-2"),
                ])
            )
        )

        let secondValue = await outgoing.next()
        let secondData = try XCTUnwrap(secondValue)
        guard case let .request(secondID, secondMethod, secondParams) = try RPCMessageCodec.decode(secondData) else {
            return XCTFail("Expected second model/list request")
        }
        XCTAssertEqual(secondMethod, "model/list")
        XCTAssertEqual(secondParams, CodexRequestFactory.listModelsParams(cursor: "page-2"))
        await transport.receive(
            try RPCWireEncoder.response(
                id: secondID,
                result: .object([
                    "data": .array([modelObject(id: "mini", model: "gpt-5.2-codex-mini", isDefault: false)]),
                    "nextCursor": .null,
                ])
            )
        )

        let models = try await listing.value
        XCTAssertEqual(
            models,
            [
                ModelOption(
                    id: "default",
                    model: "gpt-5.2-codex",
                    displayName: "gpt-5.2-codex",
                    description: "Model gpt-5.2-codex",
                    isDefault: true
                ),
                ModelOption(
                    id: "mini",
                    model: "gpt-5.2-codex-mini",
                    displayName: "gpt-5.2-codex-mini",
                    description: "Model gpt-5.2-codex-mini",
                    isDefault: false
                ),
            ]
        )
        await server.disconnect()
    }

    func testRepeatedModelCursorFailsWithoutCorruptingConnection() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let listing = Task { try await server.listModels() }
        for _ in 0..<2 {
            let requestValue = await outgoing.next()
            let requestData = try XCTUnwrap(requestValue)
            guard case let .request(id, _, _) = try RPCMessageCodec.decode(requestData) else {
                return XCTFail("Expected model/list request")
            }
            await transport.receive(
                try RPCWireEncoder.response(
                    id: id,
                    result: .object([
                        "data": .array([]),
                        "nextCursor": .string("loop"),
                    ])
                )
            )
        }

        do {
            _ = try await listing.value
            XCTFail("Expected repeated cursor failure")
        } catch let error as CodexBridgeError {
            XCTAssertEqual(error, .repeatedCursor(method: "model/list", cursor: "loop"))
        }

        let turn = Task {
            try await server.startTurn(
                threadId: "thread",
                text: "still connected",
                overrides: .inherited
            )
        }
        let turnValue = await outgoing.next()
        let turnData = try XCTUnwrap(turnValue)
        guard case let .request(turnID, method, _) = try RPCMessageCodec.decode(turnData) else {
            return XCTFail("Expected turn/start after discovery failure")
        }
        XCTAssertEqual(method, "turn/start")
        await transport.receive(
            try RPCWireEncoder.response(
                id: turnID,
                result: .object(["turn": .object(["id": .string("turn-1")])])
            )
        )
        let turnInfo = try await turn.value
        XCTAssertEqual(turnInfo.id, "turn-1")
        await server.disconnect()
    }

    func testExplicitThreadTurnAndUnsubscribeAPIsUseTypedRequests() async throws {
        let transport = TestRPCTransport()
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

        let start = Task { try await server.startThread(cwd: "/tmp/project") }
        let startValue = await outgoing.next()
        let startData = try XCTUnwrap(startValue)
        guard case let .request(startID, startMethod, _) = try RPCMessageCodec.decode(startData) else {
            return XCTFail("Expected thread/start")
        }
        XCTAssertEqual(startMethod, "thread/start")
        await transport.receive(try RPCWireEncoder.response(id: startID, result: threadResult(id: "thread-1")))
        let info = try await start.value
        XCTAssertEqual(info.effectiveReviewer, .user)

        let steer = Task {
            try await server.steerTurn(
                threadId: "thread-1",
                expectedTurnId: "turn-1",
                text: "Narrow the scope"
            )
        }
        let steerValue = await outgoing.next()
        let steerData = try XCTUnwrap(steerValue)
        guard case let .request(steerID, steerMethod, steerParams) = try RPCMessageCodec.decode(steerData) else {
            return XCTFail("Expected turn/steer")
        }
        XCTAssertEqual(steerMethod, "turn/steer")
        XCTAssertEqual(
            steerParams,
            CodexRequestFactory.steerTurnParams(
                threadID: "thread-1",
                expectedTurnID: "turn-1",
                text: "Narrow the scope"
            )
        )
        await transport.receive(
            try RPCWireEncoder.response(id: steerID, result: .object(["turnId": .string("turn-1")]))
        )
        try await steer.value

        let unsubscribe = Task { try await server.unsubscribeThread(threadId: "thread-1") }
        let unsubscribeValue = await outgoing.next()
        let unsubscribeData = try XCTUnwrap(unsubscribeValue)
        guard case let .request(unsubscribeID, unsubscribeMethod, _) = try RPCMessageCodec.decode(unsubscribeData) else {
            return XCTFail("Expected thread/unsubscribe")
        }
        XCTAssertEqual(unsubscribeMethod, "thread/unsubscribe")
        await transport.receive(try RPCWireEncoder.response(id: unsubscribeID, result: .object([:])))
        try await unsubscribe.value
        await server.disconnect()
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
            try await server.resumeThread(
                threadId: "unavailable-thread",
                cwd: "/tmp/project"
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
            try await server.resumeThread(
                threadId: "slow-thread",
                cwd: "/tmp/project"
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

        let first = Task {
            try await server.startTurn(threadId: "thread-a", text: "A", overrides: .inherited)
        }
        let firstValue = await outgoing.next()
        let firstRequest = try XCTUnwrap(firstValue)
        let second = Task {
            try await server.startTurn(threadId: "thread-b", text: "B", overrides: .inherited)
        }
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
                threadId: nil,
                turnId: nil,
                message: "Unsupported app-server request 'future/request' from Codex 0.144.4."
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
        guard case let .compatibilityError(threadID, turnID, message) = await events.next() else {
            return XCTFail("Expected compatibility error instead of a request card")
        }
        XCTAssertEqual(threadID, "thread")
        XCTAssertEqual(turnID, "turn")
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

        let turn = Task {
            try await server.startTurn(
                threadId: "thread-1",
                text: "hello",
                overrides: .inherited
            )
        }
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

        let turn = Task {
            try await server.startTurn(threadId: "thread", text: "hello", overrides: .inherited)
        }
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
        let stopCallCount = await transport.stopCallCount
        XCTAssertEqual(stopCallCount, 1)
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
            try await server.startTurn(
                threadId: "thread",
                text: "cancel me",
                overrides: .inherited
            )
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
            try await server.startTurn(threadId: "thread", text: "next", overrides: .inherited)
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

        let turn = Task {
            try await server.startTurn(threadId: "thread", text: "hello", overrides: .inherited)
        }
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

    func testMalformedRealtimeNotificationPublishesLocalErrorAndKeepsConnectionUsable() async throws {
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
                method: "thread/realtime/sdp",
                params: .object([
                    "threadId": .string("thread-1"),
                    "sdp": .string(String(repeating: "a", count: RealtimeLimits.sdpBytes + 1)),
                ])
            )
        )
        guard case let .realtimeProtocolError(threadID, message) = await events.next() else {
            return XCTFail("Expected local realtime protocol error")
        }
        XCTAssertEqual(threadID, "thread-1")
        XCTAssertTrue(message.contains("thread/realtime/sdp"))

        let models = Task { try await server.listModels() }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(id: id, result: .object(["data": .array([])]))
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])
        await server.disconnect()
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
        XCTAssertFalse(
            lateEvents.contains(
                .agentDelta(
                    threadId: "thread",
                    turnId: "turn",
                    itemId: "item",
                    delta: "late"
                )
            )
        )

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

        var recordedEvents: [CodexEvent] = []
        for _ in 0..<752 {
            recordedEvents.append(await events.next())
        }
        let deltas = recordedEvents.compactMap { event -> String? in
            guard case let .agentDelta(_, _, _, delta) = event else { return nil }
            return delta
        }
        await server.disconnect()
        XCTAssertEqual(deltas, (0..<750).map(String.init))
    }

    private static let realtimeStartInfo = RPCTransportStartInfo(
        launchMode: .realtimeV3,
        preflight: .verified
    )

    private static let realtimeInitializeResult = JSONValue.object([
        "codexHome": .string("/Users/test/.codex"),
        "platformFamily": .string("unix"),
        "platformOs": .string("macos"),
        "userAgent": .string("codex-app-server/0.145.0"),
    ])

    private func completeRealtimeHandshake(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator,
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void = { _ in }
    ) async throws {
        let connect = Task { try await server.connect(eventHandler: eventHandler) }
        let initializeValue = await outgoing.next()
        let initializeData = try XCTUnwrap(initializeValue)
        guard case let .request(id, method, params) =
            try RPCMessageCodec.decode(initializeData)
        else {
            return XCTFail("Expected initialize request")
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(
            params,
            CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: Self.realtimeInitializeResult
            )
        )
        let initializedValue = await outgoing.next()
        let initializedData = try XCTUnwrap(initializedValue)
        XCTAssertEqual(
            try RPCMessageCodec.decode(initializedData),
            .notification(method: "initialized", params: .object([:]))
        )
        let info = try await connect.value
        XCTAssertEqual(info.liveVoiceAvailability, .available)
    }

    private func assertModelListStillWorks(
        server: CodexAppServer,
        transport: TestRPCTransport,
        outgoing: inout AsyncStream<Data>.Iterator
    ) async throws {
        let models = Task { try await server.listModels() }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, _) = try RPCMessageCodec.decode(requestData) else {
            return XCTFail("Expected model/list request")
        }
        XCTAssertEqual(method, "model/list")
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(["data": .array([])])
            )
        )
        let receivedModels = try await models.value
        XCTAssertEqual(receivedModels, [])
    }

    private func assertTransportClosed<Success>(
        _ task: Task<Success, any Error>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await task.value
            XCTFail("Expected old-generation request to close", file: file, line: line)
        } catch let error as CodexBridgeError {
            guard case .transportClosed = error else {
                return XCTFail(
                    "Expected transport-closed failure, got \(error)",
                    file: file,
                    line: line
                )
            }
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    private func connect(
        transport: TestRPCTransport,
        initializedUserAgent: String?,
        expectedInitializeParams: JSONValue? = nil
    ) async throws -> ConnectionInfo {
        var outgoing = transport.outgoing.makeAsyncIterator()
        let server = CodexAppServer(transport: transport)
        let connection = Task { try await server.connect { _ in } }
        let requestValue = await outgoing.next()
        let requestData = try XCTUnwrap(requestValue)
        guard case let .request(id, method, params) = try RPCMessageCodec.decode(requestData) else {
            XCTFail("Expected initialize request")
            throw NSError(domain: "CodexAppServerTests", code: 1)
        }
        XCTAssertEqual(method, "initialize")
        XCTAssertEqual(
            params,
            expectedInitializeParams ?? CodexRequestFactory.initializeParams(realtimeEnabled: false)
        )
        var initializeResult: [String: JSONValue] = [:]
        if let initializedUserAgent {
            initializeResult["userAgent"] = .string(initializedUserAgent)
        }
        await transport.receive(
            try RPCWireEncoder.response(
                id: id,
                result: .object(initializeResult)
            )
        )
        _ = await outgoing.next()
        return try await connection.value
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
            "thread": threadObject(
                id: id,
                name: "Thread name",
                preview: "Thread preview",
                recencyAt: 1_700_000_000
            ),
            "cwd": .string("/tmp/project"),
            "model": .string("gpt-5-codex"),
            "modelProvider": .string("openai"),
            "sandbox": .string("workspace-write"),
            "approvalPolicy": .string("on-request"),
            "approvalsReviewer": .string("user"),
        ])
    }

    private func threadObject(
        id: String,
        cwd: String = "/tmp/project",
        name: String? = nil,
        preview: String,
        recencyAt: Int64
    ) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(id),
            "cwd": .string(cwd),
            "preview": .string(preview),
            "recencyAt": .number(Double(recencyAt)),
            "updatedAt": .number(Double(recencyAt)),
            "status": .object(["type": .string("idle")]),
        ]
        object["name"] = name.map(JSONValue.string) ?? .null
        return .object(object)
    }

    private func modelObject(id: String, model: String, isDefault: Bool) -> JSONValue {
        .object([
            "id": .string(id),
            "model": .string(model),
            "displayName": .string(model),
            "description": .string("Model \(model)"),
            "isDefault": .bool(isDefault),
        ])
    }
}

private enum RealtimeOperation: CaseIterable {
    case start
    case stop

    var method: String {
        switch self {
        case .start:
            "thread/realtime/start"
        case .stop:
            "thread/realtime/stop"
        }
    }

    func task(on server: CodexAppServer) -> Task<Void, any Error> {
        Task {
            switch self {
            case .start:
                try await server.startRealtime(
                    threadID: "thread-realtime",
                    offerSDP: "offer"
                )
            case .stop:
                try await server.stopRealtime(threadID: "thread-realtime")
            }
        }
    }
}

private extension CodexEvent {
    var isDisconnected: Bool {
        if case .disconnected = self { return true }
        return false
    }

    var deltaText: String? {
        guard case let .agentDelta(_, _, _, delta) = self else { return nil }
        return delta
    }
}

private extension RPCMessage {
    var methodName: String {
        switch self {
        case let .request(_, method, _), let .notification(method, _):
            method
        case .response:
            "response"
        case .failure:
            "failure"
        }
    }
}

private actor TestRPCTransport: RPCTransport {
    nonisolated let outgoing: AsyncStream<Data>

    private let outgoingContinuation: AsyncStream<Data>.Continuation
    private let stopGate: AsyncStopGate?
    private let startInfo: RPCTransportStartInfo
    private let startController: TestStartController?
    private let sendController: TestSendController?
    private let attemptedMessageObserver: (@Sendable (RPCMessage) -> Void)?
    private var eventHandler: (@Sendable (RPCTransportEvent) async -> Void)?
    private var eventHandlers: [(@Sendable (RPCTransportEvent) async -> Void)] = []
    private(set) var attemptedMessages: [RPCMessage] = []
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(
        stopGate: AsyncStopGate? = nil,
        startInfo: RPCTransportStartInfo = RPCTransportStartInfo(
            launchMode: .textOnly,
            preflight: .unsupported(version: "test")
        ),
        startController: TestStartController? = nil,
        sendController: TestSendController? = nil,
        attemptedMessageObserver: (@Sendable (RPCMessage) -> Void)? = nil
    ) {
        self.stopGate = stopGate
        self.startInfo = startInfo
        self.startController = startController
        self.sendController = sendController
        self.attemptedMessageObserver = attemptedMessageObserver
        var outgoingContinuation: AsyncStream<Data>.Continuation!
        outgoing = AsyncStream { outgoingContinuation = $0 }
        self.outgoingContinuation = outgoingContinuation
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        startCallCount += 1
        self.eventHandler = eventHandler
        eventHandlers.append(eventHandler)
        await startController?.waitBeforeReturning()
        return startInfo
    }

    func send(_ data: Data) async throws {
        if let message = try? RPCMessageCodec.decode(data) {
            attemptedMessages.append(message)
            attemptedMessageObserver?(message)
        }
        try await sendController?.waitBeforeSending(data)
        outgoingContinuation.yield(data)
    }

    func stop() async {
        stopCallCount += 1
        await sendController?.failSuspendedSends()
        await stopGate?.stop()
        eventHandler = nil
    }

    func receive(_ data: Data) async {
        await eventHandler?(.line(data))
    }

    func receive(_ data: Data, handlerAt index: Int) async {
        await eventHandlers[index](.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) async {
        await eventHandler?(.terminated(exitCode: exitCode, stderrTail: stderr))
    }

    func terminate(exitCode: Int32, stderr: String, handlerAt index: Int) async {
        await eventHandlers[index](
            .terminated(exitCode: exitCode, stderrTail: stderr)
        )
    }
}

private enum TestRPCTransportError: Error {
    case stopped
}

private actor TestStartController {
    private var shouldSuspendNextStart = false
    private var isStartSuspended = false
    private var suspensionContinuation: CheckedContinuation<Void, Never>?
    private var startSuspendedWaiters: [CheckedContinuation<Void, Never>] = []

    func suspendNextStart() {
        shouldSuspendNextStart = true
    }

    func waitBeforeReturning() async {
        guard shouldSuspendNextStart else { return }
        shouldSuspendNextStart = false
        isStartSuspended = true
        let waiters = startSuspendedWaiters
        startSuspendedWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        await withCheckedContinuation { suspensionContinuation = $0 }
    }

    func waitUntilStartIsSuspended() async {
        guard !isStartSuspended else { return }
        await withCheckedContinuation { startSuspendedWaiters.append($0) }
    }

    func releaseSuspendedStart() {
        isStartSuspended = false
        suspensionContinuation?.resume()
        suspensionContinuation = nil
    }
}

private actor RequestCompletionGate {
    private let targetMethod: String
    private var isBlocked = false
    private var isOpen = false
    private var blockedWaiters: [CheckedContinuation<Void, Never>] = []
    private var openContinuation: CheckedContinuation<Void, Never>?

    init(method: String) {
        targetMethod = method
    }

    func waitIfTarget(_ method: String) async {
        guard method == targetMethod, !isOpen else { return }
        isBlocked = true
        let waiters = blockedWaiters
        blockedWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        await withCheckedContinuation { openContinuation = $0 }
    }

    func waitUntilTargetIsBlocked() async {
        guard !isBlocked else { return }
        await withCheckedContinuation { blockedWaiters.append($0) }
    }

    func open() {
        isOpen = true
        openContinuation?.resume()
        openContinuation = nil
    }
}

private actor TestSendController {
    private var sendsToSuspend = 0
    private var holdNextFailure = false
    private var suspended: [CheckedContinuation<Void, any Error>] = []
    private var latestSuspendedData: Data?
    private var suspendedDataWaiters: [CheckedContinuation<Data, Never>] = []
    private var failureIsHeld = false
    private var failureHeldWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseHeldFailureWaiters: [CheckedContinuation<Void, Never>] = []
    private var heldFailureIsReleased = true

    var suspendedSendCount: Int { suspended.count }

    func suspendNextSend(holdFailureAfterStop: Bool = false) {
        sendsToSuspend += 1
        holdNextFailure = holdFailureAfterStop
        if holdFailureAfterStop {
            heldFailureIsReleased = false
        }
    }

    func waitBeforeSending(_ data: Data) async throws {
        guard sendsToSuspend > 0 else { return }
        sendsToSuspend -= 1
        let shouldHoldFailure = holdNextFailure
        holdNextFailure = false
        latestSuspendedData = data
        let dataWaiters = suspendedDataWaiters
        suspendedDataWaiters.removeAll()
        for waiter in dataWaiters {
            waiter.resume(returning: data)
        }

        do {
            try await withCheckedThrowingContinuation { continuation in
                suspended.append(continuation)
            }
        } catch {
            if shouldHoldFailure, !heldFailureIsReleased {
                failureIsHeld = true
                let heldWaiters = failureHeldWaiters
                failureHeldWaiters.removeAll()
                for waiter in heldWaiters {
                    waiter.resume()
                }
                await withCheckedContinuation { continuation in
                    releaseHeldFailureWaiters.append(continuation)
                }
            }
            throw error
        }
    }

    func waitForSuspendedData() async -> Data {
        if let latestSuspendedData {
            return latestSuspendedData
        }
        return await withCheckedContinuation { continuation in
            suspendedDataWaiters.append(continuation)
        }
    }

    func failSuspendedSends() {
        let continuations = suspended
        suspended.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: TestRPCTransportError.stopped)
        }
    }

    func resumeSuspendedSends() {
        let continuations = suspended
        suspended.removeAll()
        for continuation in continuations {
            continuation.resume(returning: ())
        }
    }

    func waitUntilFailureIsHeld() async {
        guard !failureIsHeld else { return }
        await withCheckedContinuation { continuation in
            failureHeldWaiters.append(continuation)
        }
    }

    func releaseHeldFailure() {
        heldFailureIsReleased = true
        let waiters = releaseHeldFailureWaiters
        releaseHeldFailureWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor CompletionState {
    private(set) var isComplete = false

    func markComplete() {
        isComplete = true
    }
}

private actor ApplicationDeliveryTrace {
    private(set) var entries: [String] = []
    private(set) var disconnectedCount = 0

    func record(_ entry: String) {
        entries.append(entry)
        if entry == "disconnected" {
            disconnectedCount += 1
        }
    }
}

private final class WriterLifecycleRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [CodexWriterLifecycleEvent] = []
    private var waiters: [CheckedContinuation<CodexWriterLifecycleEvent, Never>] = []

    func record(_ event: CodexWriterLifecycleEvent) {
        lock.lock()
        if waiters.isEmpty {
            buffered.append(event)
            lock.unlock()
        } else {
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.resume(returning: event)
        }
    }

    func nextStartedWriter() async -> UInt64 {
        while true {
            if case let .started(writerID) = await next() {
                return writerID
            }
        }
    }

    func nextRetiredWriter() async -> UInt64 {
        while true {
            if case let .retired(writerID) = await next() {
                return writerID
            }
        }
    }

    func nextAdvancedGeneration() async -> UInt64 {
        while true {
            if case let .generationAdvanced(generation) = await next() {
                return generation
            }
        }
    }

    private func next() async -> CodexWriterLifecycleEvent {
        await withCheckedContinuation { continuation in
            enqueue(continuation)
        }
    }

    private func enqueue(
        _ continuation: CheckedContinuation<CodexWriterLifecycleEvent, Never>
    ) {
        lock.lock()
        if buffered.isEmpty {
            waiters.append(continuation)
            lock.unlock()
        } else {
            let event = buffered.removeFirst()
            lock.unlock()
            continuation.resume(returning: event)
        }
    }
}

private actor AsyncEventGate {
    private var isEntered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !isEntered else { return }
        await withCheckedContinuation { continuation in
            entryWaiters.append(continuation)
        }
    }

    func wait() async {
        signalEntry()
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            openWaiters.append(continuation)
        }
    }

    func signalEntry() {
        isEntered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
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
