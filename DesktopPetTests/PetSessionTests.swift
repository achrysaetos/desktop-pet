import XCTest
@testable import DesktopPet

@MainActor
final class PetSessionTests: XCTestCase {
    func testConnectResumesSavedThreadAndPersistsReturnedThreadID() async {
        let service = FakeCodexService()
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(threadID: "saved-thread")
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: "/tmp/project"
        )

        await session.connect()

        XCTAssertEqual(session.connectionState, .connected)
        XCTAssertEqual(session.threadInfo?.id, "live-thread")
        XCTAssertEqual(store.load().threadID, "live-thread")
        let resume = await service.lastThreadRequest
        XCTAssertEqual(resume?.cwd, "/tmp/project")
        XCTAssertEqual(resume?.savedThreadID, "saved-thread")
    }

    func testStreamingTurnIsAssembledAndTerminalStatusStopsTurn() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        session.composerText = "Hello"

        await session.send()
        await service.emit(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "Hello"
            )
        )
        await service.emit(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: " there"
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn-1",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.responseText, "Hello there")
        XCTAssertFalse(session.isTurnActive)
        XCTAssertNil(session.activeTurnID)
        let turns = await service.turnRequests
        XCTAssertEqual(turns.map(\.text), ["Hello"])
    }

    func testReconnectNeverAutomaticallyResendsInterruptedText() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        session.composerText = "Do this once"
        await session.send()

        session.receive(.disconnected("child exited"))
        await session.reconnect()

        let turns = await service.turnRequests
        XCTAssertEqual(turns.map(\.text), ["Do this once"])
        XCTAssertFalse(session.isTurnActive)
    }

    func testPendingRequestsQueueResolveAndUserInputAutoResolves() async throws {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        let approval = PendingServerRequest(
            id: .integer(7),
            method: "item/commandExecution/requestApproval",
            params: .object(["command": .string("pwd")])
        )
        session.receive(.pendingRequest(approval))
        XCTAssertEqual(session.pendingRequests, [approval])

        await session.answer(approval, with: .approval(.decline))
        XCTAssertTrue(session.pendingRequests.isEmpty)

        let input = PendingServerRequest(
            id: .string("question-1"),
            method: "item/tool/requestUserInput",
            params: .object([
                "autoResolutionMs": .number(5),
                "questions": .array([
                    .object([
                        "id": .string("choice"),
                        "options": .array([
                            .object(["label": .string("Recommended")]),
                            .object(["label": .string("Alternative")]),
                        ]),
                    ]),
                ]),
            ])
        )
        session.receive(.pendingRequest(input))
        try await Task.sleep(for: .milliseconds(30))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(responses[0].id, .integer(7))
        XCTAssertEqual(
            responses[1].result,
            ServerRequestAnswer.userInput(["choice": ["Recommended"]]).result
        )
        XCTAssertTrue(session.pendingRequests.isEmpty)
    }

    func testRapidManualAnswersSendOnlyFirstResponse() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(20),
            method: "item/commandExecution/requestApproval",
            params: .object([:])
        )
        session.receive(.pendingRequest(request))

        let first = Task { await session.answer(request, with: .approval(.decline)) }
        await gate.waitUntilEntered()
        XCTAssertTrue(session.pendingRequests.isEmpty)

        await session.answer(request, with: .approval(.cancel))
        let responsesWhileBlocked = await service.responses
        XCTAssertEqual(responsesWhileBlocked.count, 1)

        await gate.open()
        await first.value
        let finalResponses = await service.responses
        XCTAssertEqual(finalResponses.count, 1)
    }

    func testSuccessfulResponseIgnoresDuplicateRequestUntilResolution() async {
        let service = FakeCodexService()
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(21),
            method: "item/commandExecution/requestApproval",
            params: .object([:])
        )
        session.receive(.pendingRequest(request))

        await session.answer(request, with: .approval(.decline))
        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))

        let responsesBeforeResolution = await service.responses
        XCTAssertEqual(responsesBeforeResolution.count, 1)
        XCTAssertTrue(session.pendingRequests.isEmpty)

        session.receive(.requestResolved(threadId: "live-thread", requestId: request.id))
        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))

        let responsesAfterResolution = await service.responses
        XCTAssertEqual(responsesAfterResolution.count, 2)
    }

    func testAutoResolutionAndManualAnswerSendExactlyOneResponse() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .string("timed-question"),
            method: "item/tool/requestUserInput",
            params: .object([
                "autoResolutionMs": .number(1),
                "questions": .array([
                    .object([
                        "id": .string("choice"),
                        "options": .array([
                            .object(["label": .string("Recommended")]),
                        ]),
                    ]),
                ]),
            ])
        )
        session.receive(.pendingRequest(request))

        await gate.waitUntilEntered()
        await session.answer(request, with: .userInput(["choice": ["Manual"]]))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(responses[0].result, request.autoResolvedUserInput.result)
        await gate.open()
    }

    func testFailedResponseRestoresCardAtOriginalPositionAndAllowsRetry() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let requests = (0..<3).map { index in
            PendingServerRequest(
                id: .integer(Int64(30 + index)),
                method: "item/commandExecution/requestApproval",
                params: .object([:])
            )
        }
        for request in requests { session.receive(.pendingRequest(request)) }

        let response = Task {
            await session.answer(requests[1], with: .approval(.decline))
        }
        await gate.waitUntilEntered()
        XCTAssertEqual(session.pendingRequests, [requests[0], requests[2]])

        await gate.open()
        await response.value
        XCTAssertEqual(session.pendingRequests, requests)
        XCTAssertEqual(session.lastError, "Response failed.")

        await session.answer(requests[1], with: .approval(.cancel))
        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(session.pendingRequests, [requests[0], requests[2]])
    }

    func testFailedManualResponseDoesNotRestartAutoResolutionTimer() async throws {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .string("failed-timed-question"),
            method: "item/tool/requestUserInput",
            params: .object([
                "autoResolutionMs": .number(50),
                "questions": .array([]),
            ])
        )
        session.receive(.pendingRequest(request))

        let response = Task { await session.answer(request, with: .userInput([:])) }
        await gate.waitUntilEntered()
        await gate.open()
        await response.value
        try await Task.sleep(for: .milliseconds(80))

        let responses = await service.responses
        XCTAssertEqual(responses.count, 1)
        XCTAssertEqual(session.pendingRequests, [request])
    }

    func testResolvedDuringFailedResponseDoesNotRestoreCardAndClearsClaim() async {
        let gate = ResponseGate()
        let service = FakeCodexService(firstResponseGate: gate, failFirstResponse: true)
        let session = makeConnectedSession(service: service)
        await session.connect()
        let request = PendingServerRequest(
            id: .integer(40),
            method: "item/commandExecution/requestApproval",
            params: .object([:])
        )
        session.receive(.pendingRequest(request))

        let response = Task { await session.answer(request, with: .approval(.decline)) }
        await gate.waitUntilEntered()
        XCTAssertTrue(session.pendingRequests.isEmpty)
        session.receive(.requestResolved(threadId: "live-thread", requestId: request.id))
        await gate.open()
        await response.value
        XCTAssertTrue(session.pendingRequests.isEmpty)

        session.receive(.pendingRequest(request))
        await session.answer(request, with: .approval(.cancel))
        let responses = await service.responses
        XCTAssertEqual(responses.count, 2)
        XCTAssertTrue(session.pendingRequests.isEmpty)
    }

    func testResponseTextCapPreservesUTF8BoundaryAndMarksOnce() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let contentBudget = PetSession.responseTextByteLimit
            - PetSession.responseTruncationMarker.utf8.count
        let prefix = String(repeating: "a", count: contentBudget - 1)

        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: prefix
            )
        )
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "💥" + String(
                    repeating: "b",
                    count: PetSession.responseTruncationMarker.utf8.count
                )
            )
        )
        let truncated = session.responseText
        session.receive(
            .agentDelta(
                threadId: "live-thread",
                turnId: "turn-1",
                itemId: "message-1",
                delta: "ignored"
            )
        )

        XCTAssertTrue(truncated.hasPrefix(prefix))
        XCTAssertTrue(truncated.hasSuffix(PetSession.responseTruncationMarker))
        XCTAssertEqual(session.responseText.utf8.count, truncated.utf8.count)
        XCTAssertLessThanOrEqual(truncated.utf8.count, PetSession.responseTextByteLimit)
        XCTAssertFalse(truncated.contains("�"))
        XCTAssertFalse(truncated.contains("💥"))
        XCTAssertFalse(truncated.contains("b"))
        XCTAssertEqual(
            truncated.components(separatedBy: PetSession.responseTruncationMarker).count - 1,
            1
        )
    }

    func testConcurrentRequestsForceOpenAndResolvedNotificationRemovesOnlyMatchingCard() {
        let service = FakeCodexService()
        let store = InMemoryPetPreferencesStore(
            preferences: PetPreferences(isCollapsed: true)
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store,
            cwd: "/tmp/project"
        )
        let command = PendingServerRequest(
            id: .integer(1),
            method: "item/commandExecution/requestApproval",
            params: .object([:])
        )
        let file = PendingServerRequest(
            id: .integer(2),
            method: "item/fileChange/requestApproval",
            params: .object([:])
        )

        session.receive(.pendingRequest(command))
        session.receive(.pendingRequest(file))
        XCTAssertFalse(session.isCollapsed)
        XCTAssertEqual(session.pendingRequests, [command, file])

        session.receive(.requestResolved(threadId: "live-thread", requestId: .integer(1)))
        XCTAssertEqual(session.pendingRequests, [file])
    }

    func testApprovalDetailsIncludeReasonAndCachedFileChanges() {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: .object([
                    "id": .string("change-1"),
                    "type": .string("fileChange"),
                    "changes": .array([
                        .object(["path": .string("Sources/App.swift")]),
                    ]),
                ])
            )
        )
        let request = PendingServerRequest(
            id: .integer(1),
            method: "item/fileChange/requestApproval",
            params: .object([
                "itemId": .string("change-1"),
                "reason": .string("Needs generated output"),
                "grantRoot": .string("/tmp/project/Generated"),
            ])
        )

        let details = session.approvalDetails(for: request)
        XCTAssertEqual(
            details.map(\.label),
            ["Reason", "Requested changes", "Granted write root"]
        )
        XCTAssertEqual(details[0].value, "Needs generated output")
        XCTAssertTrue(details[1].value.contains("Sources/App.swift"))
        XCTAssertEqual(details[2].value, "/tmp/project/Generated")
    }

    func testMissingFileContextExplainsAndRestrictsApprovalDecisions() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let request = fileApproval(id: 50, itemID: "missing")

        XCTAssertEqual(
            session.approvalDecisions(for: request),
            [.decline, .cancel]
        )
        let detail = session.approvalDetails(for: request).first {
            $0.label == "Requested changes unavailable"
        }
        XCTAssertNotNil(detail)
        XCTAssertTrue(detail?.value.contains("Allowing this request is disabled") == true)
    }

    func testFileChangeContextCountAndAggregateByteLimitsRejectExcess() {
        let countSession = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        for index in 0..<33 {
            countSession.receive(
                .itemStarted(
                    threadId: "live-thread",
                    turnId: "turn-1",
                    item: fileChangeItem(id: "change-\(index)", text: "x")
                )
            )
        }
        XCTAssertEqual(
            countSession.approvalDecisions(for: fileApproval(id: 51, itemID: "change-0")),
            ApprovalDecision.allCases
        )
        XCTAssertEqual(
            countSession.approvalDecisions(for: fileApproval(id: 52, itemID: "change-32")),
            [.decline, .cancel]
        )

        let byteSession = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let largeText = String(repeating: "x", count: 4 * 1024 * 1024)
        byteSession.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: fileChangeItem(id: "large-1", text: largeText)
            )
        )
        byteSession.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn-1",
                item: fileChangeItem(id: "large-2", text: largeText)
            )
        )
        XCTAssertEqual(
            byteSession.approvalDecisions(for: fileApproval(id: 53, itemID: "large-1")),
            ApprovalDecision.allCases
        )
        XCTAssertEqual(
            byteSession.approvalDecisions(for: fileApproval(id: 54, itemID: "large-2")),
            [.decline, .cancel]
        )
    }

    func testTurnBoundaryClearsFileChangeContexts() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let request = fileApproval(id: 55, itemID: "change")
        session.receive(
            .itemStarted(
                threadId: "live-thread",
                turnId: "turn",
                item: fileChangeItem(id: "change", text: "visible")
            )
        )
        XCTAssertEqual(session.approvalDecisions(for: request), ApprovalDecision.allCases)

        session.receive(
            .turnCompleted(
                threadId: "live-thread",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.approvalDecisions(for: request), [.decline, .cancel])
    }

    func testApprovalDetailsIncludeCommandNetworkAndPolicyContext() {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let request = PendingServerRequest(
            id: .integer(2),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "command": .string("curl https://example.com"),
                "cwd": .string("/tmp/project"),
                "networkApprovalContext": .object([
                    "host": .string("example.com"),
                    "protocol": .string("https"),
                ]),
                "additionalPermissions": .object([
                    "network": .object(["enabled": .bool(true)]),
                ]),
                "proposedExecpolicyAmendment": .array([.string("curl")]),
                "proposedNetworkPolicyAmendments": .array([
                    .object([
                        "action": .string("allow"),
                        "host": .string("example.com"),
                    ]),
                ]),
            ])
        )

        XCTAssertEqual(
            session.approvalDetails(for: request).map(\.label),
            [
                "Command",
                "Working directory",
                "Network access",
                "Additional permissions",
                "Execution policy amendment",
                "Network policy amendments",
            ]
        )
    }

    func testCommandApprovalDisplaysActionsWhenCommandIsAbsent() {
        let session = PetSession(
            serviceFactory: { FakeCodexService() },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        let request = PendingServerRequest(
            id: .integer(3),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "commandActions": .array([
                    .object([
                        "type": .string("read"),
                        "command": .string("cat README.md"),
                    ]),
                ]),
            ])
        )

        let details = session.approvalDetails(for: request)
        XCTAssertEqual(details.map(\.label), ["Command actions"])
        XCTAssertTrue(details[0].value.contains("cat README.md"))
    }

    private func makeConnectedSession(service: FakeCodexService) -> PetSession {
        PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
    }

    private func fileApproval(id: Int64, itemID: String) -> PendingServerRequest {
        PendingServerRequest(
            id: .integer(id),
            method: "item/fileChange/requestApproval",
            params: .object(["itemId": .string(itemID)])
        )
    }

    private func fileChangeItem(id: String, text: String) -> JSONValue {
        .object([
            "id": .string(id),
            "type": .string("fileChange"),
            "changes": .array([.object(["diff": .string(text)])]),
        ])
    }
}

private enum FakeCodexServiceError: Error, LocalizedError {
    case responseFailed

    var errorDescription: String? { "Response failed." }
}

private actor ResponseGate {
    private var entered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func wait() async {
        entered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        guard !isOpen else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

private actor FakeCodexService: CodexServing {
    struct ThreadRequest: Sendable {
        let cwd: String
        let savedThreadID: String?
    }

    struct TurnRequest: Sendable {
        let threadID: String
        let text: String
    }

    struct Response: Sendable {
        let id: RPCID
        let result: JSONValue
    }

    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private(set) var lastThreadRequest: ThreadRequest?
    private(set) var turnRequests: [TurnRequest] = []
    private(set) var responses: [Response] = []
    private let firstResponseGate: ResponseGate?
    private let failFirstResponse: Bool

    init(
        firstResponseGate: ResponseGate? = nil,
        failFirstResponse: Bool = false
    ) {
        self.firstResponseGate = firstResponseGate
        self.failFirstResponse = failFirstResponse
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        self.eventHandler = eventHandler
        return ConnectionInfo(
            codexVersion: "0.144.4",
            codexHome: "/Users/test/.codex",
            userAgent: "test",
            warning: nil
        )
    }

    func startOrResumeThread(cwd: String, savedThreadId: String?) async throws -> ThreadInfo {
        lastThreadRequest = ThreadRequest(cwd: cwd, savedThreadID: savedThreadId)
        return ThreadInfo(
            id: "live-thread",
            cwd: cwd,
            model: "gpt-5-codex",
            sandbox: "workspace-write",
            approvalPolicy: "on-request"
        )
    }

    func startTurn(threadId: String, text: String) async throws -> TurnInfo {
        turnRequests.append(TurnRequest(threadID: threadId, text: text))
        return TurnInfo(id: "turn-1")
    }

    func interrupt(threadId: String, turnId: String) async throws {}

    func respond(requestId: RPCID, result: JSONValue) async throws {
        responses.append(Response(id: requestId, result: result))
        guard responses.count == 1 else { return }
        if let firstResponseGate { await firstResponseGate.wait() }
        if failFirstResponse { throw FakeCodexServiceError.responseFailed }
    }

    func emit(_ event: CodexEvent) async {
        await eventHandler?(event)
    }

    func disconnect() async {
        eventHandler = nil
    }
}

private final class InMemoryPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(preferences: PetPreferences = PetPreferences()) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}
