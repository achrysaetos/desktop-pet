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
        await service.emit(.agentDelta("Hello"))
        await service.emit(.agentDelta(" there"))
        await service.emit(
            .turnCompleted(id: "turn-1", status: .completed, message: nil)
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

    func testApprovalDetailsIncludeReasonAndCachedFileChanges() {
        let service = FakeCodexService()
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: InMemoryPetPreferencesStore(),
            cwd: "/tmp/project"
        )
        session.receive(
            .itemStarted(
                .object([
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
