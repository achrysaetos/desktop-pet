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
        session.receive(.agentDelta(threadID: "live-thread", turnID: "turn-1", delta: "Hello"))
        session.receive(.agentDelta(threadID: "live-thread", turnID: "turn-1", delta: " there"))
        session.receive(
            .turnCompleted(
                threadID: "live-thread",
                turnID: "turn-1",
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

    func testStopInterruptsTheActiveThreadAndTurn() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        session.composerText = "Keep working"
        await session.send()

        await session.stop()

        let interrupts = await service.interruptRequests
        XCTAssertEqual(interrupts, [.init(threadID: "live-thread", turnID: "turn-1")])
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

    func testStaleThreadAndTurnEventsCannotMutateActiveTurn() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        session.composerText = "Hello"
        await session.send()

        session.receive(
            .agentDelta(threadID: "stale-thread", turnID: "turn-1", delta: "wrong thread")
        )
        session.receive(
            .agentDelta(threadID: "live-thread", turnID: "stale-turn", delta: "wrong turn")
        )
        let staleItem: JSONValue = .object([
            "id": .string("stale-item"),
            "type": .string("commandExecution"),
            "command": .string("rm -rf ignored"),
        ])
        session.receive(
            .itemStarted(threadID: "stale-thread", turnID: "turn-1", item: staleItem)
        )
        session.receive(
            .itemCompleted(threadID: "live-thread", turnID: "stale-turn", item: staleItem)
        )
        session.receive(
            .retryingError(
                threadID: "live-thread",
                turnID: "stale-turn",
                message: "wrong error",
                willRetry: false
            )
        )
        session.receive(
            .turnCompleted(
                threadID: "live-thread",
                turnID: "stale-turn",
                status: .completed,
                message: nil
            )
        )

        XCTAssertEqual(session.responseText, "")
        XCTAssertTrue(session.toolActivity.isEmpty)
        XCTAssertTrue(session.isTurnActive)
        XCTAssertEqual(session.activeTurnID, "turn-1")
        XCTAssertNil(session.lastError)
    }

    func testResponseKeepsNewestValidUTF8WithinDisplayLimit() async {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        await session.connect()
        session.composerText = "Generate a long response"
        await session.send()

        let newest = "newest text ✅"
        let oversized = String(repeating: "a", count: 600 * 1024) + newest
        session.receive(
            .agentDelta(threadID: "live-thread", turnID: "turn-1", delta: oversized)
        )

        XCTAssertLessThanOrEqual(session.responseText.utf8.count, 512 * 1024)
        XCTAssertTrue(session.responseText.hasPrefix("[Earlier output truncated]\n"))
        XCTAssertTrue(session.responseText.hasSuffix(newest))
        XCTAssertNotNil(session.responseText.data(using: .utf8))
    }

    func testFailedConnectCancelsEventConsumer() async {
        let recorder = StreamTerminationRecorder()
        let service = FailingCodexService(recorder: recorder)
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )

        await session.connect()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(session.connectionState, .failed("connection failed"))
        let eventConsumerTerminated = await recorder.terminated
        XCTAssertTrue(eventConsumerTerminated)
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

        session.receive(.requestResolved(.integer(1)))
        XCTAssertEqual(session.pendingRequests, [file])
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

    struct InterruptRequest: Sendable, Equatable {
        let threadID: String
        let turnID: String
    }

    nonisolated let events: AsyncStream<CodexEvent> = AsyncStream { _ in }

    private(set) var lastThreadRequest: ThreadRequest?
    private(set) var turnRequests: [TurnRequest] = []
    private(set) var interruptRequests: [InterruptRequest] = []
    private(set) var responses: [Response] = []

    func connect() async throws -> ConnectionInfo {
        ConnectionInfo(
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

    func interrupt(threadId: String, turnId: String) async throws {
        interruptRequests.append(InterruptRequest(threadID: threadId, turnID: turnId))
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        responses.append(Response(id: requestId, result: result))
    }

    func disconnect() async {}
}

private actor StreamTerminationRecorder {
    private(set) var terminated = false

    func recordTermination() {
        terminated = true
    }
}

private actor FailingCodexService: CodexServing {
    nonisolated let events: AsyncStream<CodexEvent>
    private let eventContinuation: AsyncStream<CodexEvent>.Continuation

    init(recorder: StreamTerminationRecorder) {
        let (events, continuation) = AsyncStream.makeStream(of: CodexEvent.self)
        self.events = events
        eventContinuation = continuation
        continuation.onTermination = { _ in
            Task { await recorder.recordTermination() }
        }
    }

    func connect() async throws -> ConnectionInfo {
        throw TestConnectionError.failed
    }

    func startOrResumeThread(cwd: String, savedThreadId: String?) async throws -> ThreadInfo {
        fatalError("Connection must fail first")
    }

    func startTurn(threadId: String, text: String) async throws -> TurnInfo {
        fatalError("Connection must fail first")
    }

    func interrupt(threadId: String, turnId: String) async throws {}
    func respond(requestId: RPCID, result: JSONValue) async throws {}

    func disconnect() async {}
}

private enum TestConnectionError: Error, LocalizedError {
    case failed

    var errorDescription: String? { "connection failed" }
}

private final class InMemoryPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(preferences: PetPreferences = PetPreferences()) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}
