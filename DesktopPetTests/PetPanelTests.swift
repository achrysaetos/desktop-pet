import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class PetPanelGeometryTests: XCTestCase {
    func testPreferredSizeAndInsetAreTheApprovedValues() {
        XCTAssertEqual(PetPanelGeometry.preferredSize, NSSize(width: 420, height: 640))
        XCTAssertEqual(PetPanelGeometry.visibleInset, 12)
        XCTAssertEqual(PetPanelController.panelSize, PetPanelGeometry.preferredSize)
        XCTAssertEqual(CharacterPlacement.panelSize, PetPanelGeometry.preferredSize)
    }

    func testPreferredPanelIsClampedInsideInsetVisibleFrameWithNegativeOrigin() {
        let visibleFrame = NSRect(x: -1_440, y: 38, width: 1_440, height: 860)

        let frame = PetPanelGeometry.frame(
            origin: NSPoint(x: -1_600, y: 500),
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(frame, NSRect(x: -1_428, y: 246, width: 420, height: 640))
    }

    func testPanelWidthHeightAndOriginClampOnScreenSmallerThanPreferred() {
        let visibleFrame = NSRect(x: 300, y: -500, width: 360, height: 480)

        let frame = PetPanelGeometry.frame(
            origin: NSPoint(x: 900, y: -900),
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(frame, NSRect(x: 312, y: -488, width: 336, height: 456))
    }

    func testCharacterPlacementUsesInsetClampedPanelGeometry() {
        let visibleFrame = NSRect(x: 100, y: 50, width: 390, height: 500)
        let characterFrame = NSRect(x: 420, y: 80, width: 60, height: 100)

        let placement = CharacterPlacement.panelPlacement(
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(placement.frame, NSRect(x: 112, y: 62, width: 366, height: 476))
        XCTAssertEqual(placement.side, .left)
    }
}

@MainActor
final class PetPanelControllerTests: XCTestCase {
    func testConstructionOpenPendingAndScreenChangeAllApplyGeometry() {
        let session = makeSession(collapsed: true)
        let window = PetPanelWindowSpy()
        let initialVisibleFrame = NSRect(x: 0, y: 0, width: 1_000, height: 800)
        let controller = PetPanelController(
            session: session,
            panel: window,
            initialOrigin: NSPoint(x: 900, y: 700),
            visibleFrame: initialVisibleFrame,
            activateApplication: {}
        )
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        window.frame = .zero
        controller.open(activate: false)
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        window.isVisible = false
        window.frame = .zero
        controller.presentForPendingRequest()
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        let changedVisibleFrame = NSRect(x: -800, y: 30, width: 500, height: 550)
        controller.screenDidChange(visibleFrame: changedVisibleFrame)
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: changedVisibleFrame
            )
        )
    }

    func testPendingAttentionOrdersOnceWithoutActivationOrKeyFocus() {
        let session = makeSession(collapsed: true)
        let window = PetPanelWindowSpy()
        var activationCount = 0
        let controller = PetPanelController(
            session: session,
            panel: window,
            initialOrigin: .zero,
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800),
            activateApplication: { activationCount += 1 }
        )

        controller.presentForPendingRequest()
        controller.presentForPendingRequest()

        XCTAssertFalse(session.isCollapsed)
        XCTAssertEqual(window.orderFrontRegardlessCount, 1)
        XCTAssertEqual(window.makeKeyAndOrderFrontCount, 0)
        XCTAssertEqual(activationCount, 0)
    }

    private func makeSession(collapsed: Bool) -> PetSession {
        PetSession(
            serviceFactory: { PetPanelUnusedService() },
            preferencesStore: PetPanelPreferencesStore(isCollapsed: collapsed),
            cwd: ""
        )
    }
}

final class PetPanelViewStateTests: XCTestCase {
    func testLayoutHasFixedHeaderScrollingFormAndFixedFooter() {
        XCTAssertEqual(
            PetPanelLayoutContract.regions,
            [.fixedHeader, .scrollingForm, .fixedFooter]
        )
    }

    func testOrdinarySectionOrderExcludesAttention() {
        let state = makeState(health: .ready, hasSelectedFolder: true)

        XCTAssertEqual(state.sections, [.task, .character, .activity])
        XCTAssertTrue(state.attentionReasons.isEmpty)
    }

    func testEachActionableConditionShowsAttentionFirst() {
        let states: [(PetPanelViewState, PetPanelAttentionReason)] = [
            (makeState(hasPendingRequests: true), .pendingRequest),
            (makeState(hasSelectedFolder: false), .missingFolder),
            (makeState(health: .offline), .connectionRecovery),
            (makeState(canRetryCharacter: true), .rendererRecovery),
        ]

        for (state, expectedReason) in states {
            XCTAssertEqual(state.sections.first, .attention)
            XCTAssertTrue(state.attentionReasons.contains(expectedReason))
            XCTAssertEqual(Array(state.sections.dropFirst()), [.task, .character, .activity])
        }
    }

    func testActivityIncludesOnlyAvailableDetails() {
        let state = makeState(
            hasResponse: true,
            hasToolActivity: true,
            hasResumedThread: true,
            hasWarning: true,
            hasError: true,
            hasDiagnostics: true
        )

        XCTAssertEqual(
            state.activityDetails,
            [.response, .tools, .resumedThread, .warnings, .errors, .diagnostics]
        )
        XCTAssertTrue(makeState().activityDetails.isEmpty)
    }

    func testReconnectIsAlwaysAvailableAndOnlyProminentForRecovery() {
        for health in [PetHealthState.ready, .working, .connecting, .needsInput] {
            let state = makeState(health: health)
            XCTAssertTrue(state.showsReconnect)
            XCTAssertEqual(state.reconnectProminence, .quiet)
        }

        for health in [PetHealthState.offline, .error("boom")] {
            let state = makeState(health: health)
            XCTAssertTrue(state.showsReconnect)
            XCTAssertEqual(state.reconnectProminence, .prominent)
        }
    }

    private func makeState(
        health: PetHealthState = .unknown,
        hasPendingRequests: Bool = false,
        hasSelectedFolder: Bool = true,
        canRetryCharacter: Bool = false,
        hasResponse: Bool = false,
        hasToolActivity: Bool = false,
        hasResumedThread: Bool = false,
        hasWarning: Bool = false,
        hasError: Bool = false,
        hasDiagnostics: Bool = false
    ) -> PetPanelViewState {
        PetPanelViewState(
            health: health,
            hasPendingRequests: hasPendingRequests,
            hasSelectedFolder: hasSelectedFolder,
            canRetryCharacter: canRetryCharacter,
            hasResponse: hasResponse,
            hasToolActivity: hasToolActivity,
            hasResumedThread: hasResumedThread,
            hasWarning: hasWarning,
            hasError: hasError,
            hasDiagnostics: hasDiagnostics
        )
    }
}

final class PetPanelSourceContractTests: XCTestCase {
    func testRootUsesOneScrollingMiddleWithoutLegacyConversationControls() throws {
        let source = try source(named: "PetRootView.swift")

        XCTAssertEqual(source.components(separatedBy: "ScrollView {").count - 1, 1)
        XCTAssertFalse(source.contains(".frame(width: 376, height: 640)"))
        XCTAssertFalse(source.contains("TextEditor(text: $session.composerText)"))
        XCTAssertFalse(source.contains("Button(\"Send\")"))
        XCTAssertFalse(source.contains("Button(\"Steer\")"))
        XCTAssertFalse(source.contains("Button(\"Stop\""))
        XCTAssertTrue(source.contains("PetPanelHeader"))
        XCTAssertTrue(source.contains("PetPanelFooter"))
    }

    func testActivityIsSessionOnlySelectableAndReadsTheFullSessionResponse() throws {
        let source = try source(named: "PetPanelSections.swift")

        XCTAssertTrue(source.contains("@State private var isActivityExpanded = false"))
        XCTAssertTrue(source.contains("Text(verbatim: session.responseText)"))
        XCTAssertTrue(source.contains(".textSelection(.enabled)"))
        XCTAssertFalse(source.contains("session.responseText.prefix"))
    }

    func testTaskAndCharacterActionsRemainWiredToTheirExistingOwners() throws {
        let source = try source(named: "PetPanelSections.swift")
        let requiredCalls = [
            "session.selectFolder", "session.resumeRecentThread", "session.newTask",
            "session.selectModel", "session.selectReviewer", "characterSettings.selectAvatar",
            "characterSettings.selectScale", "characterSettings.setClickThrough",
            "characterSettings.setPausedAnimations", "characterSettings.setReducedMotion",
            "characterSettings.setDancing", "characterSettings.resetPosition",
            "characterSettings.retryCharacter",
        ]

        for call in requiredCalls {
            XCTAssertTrue(source.contains(call), "Missing preserved action: \(call)")
        }
    }

    func testTouchedPanelSourcesUseNoHardCodedBlackOrWhiteFills() throws {
        for name in ["PetRootView.swift", "PetPanelSections.swift", "PendingRequestCard.swift"] {
            let source = try source(named: name)
            XCTAssertFalse(source.contains(".background(.black"), name)
            XCTAssertFalse(source.contains(".background(.white"), name)
            XCTAssertFalse(source.contains(".fill(.black"), name)
            XCTAssertFalse(source.contains(".fill(.white"), name)
        }
    }

    private func source(named name: String) throws -> String {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: repository.appendingPathComponent("DesktopPet/UI/\(name)"),
            encoding: .utf8
        )
    }
}

@MainActor
private final class PetPanelWindowSpy: PetPanelWindowing {
    var frame = NSRect.zero
    var isVisible = false
    private(set) var setFrames: [NSRect] = []
    private(set) var orderFrontRegardlessCount = 0
    private(set) var makeKeyAndOrderFrontCount = 0

    func setFrame(_ frame: NSRect, display _: Bool) {
        self.frame = frame
        setFrames.append(frame)
    }

    func orderOut(_: Any?) {
        isVisible = false
    }

    func orderFrontRegardless() {
        orderFrontRegardlessCount += 1
        isVisible = true
    }

    func makeKeyAndOrderFront(_: Any?) {
        makeKeyAndOrderFrontCount += 1
        isVisible = true
    }
}

private final class PetPanelPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(isCollapsed: Bool) {
        preferences = PetPreferences(isCollapsed: isCollapsed)
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}

private actor PetPanelUnusedService: CodexServing {
    func connect(
        eventHandler _: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        throw PetPanelTestError.unused
    }

    func listRecentThreads(cwd _: String, limit _: Int) async throws -> [ThreadSummary] { [] }
    func listModels() async throws -> [ModelOption] { [] }
    func startThread(cwd _: String) async throws -> ThreadInfo { throw PetPanelTestError.unused }
    func resumeThread(threadId _: String, cwd _: String) async throws -> ThreadInfo {
        throw PetPanelTestError.unused
    }
    func unsubscribeThread(threadId _: String) async throws {}
    func startTurn(
        threadId _: String,
        text _: String,
        overrides _: TurnOverrides
    ) async throws -> TurnInfo { throw PetPanelTestError.unused }
    func steerTurn(threadId _: String, expectedTurnId _: String, text _: String) async throws {}
    func interrupt(threadId _: String, turnId _: String) async throws {}
    func respond(requestId _: RPCID, result _: JSONValue) async throws {}
    func disconnect() async {}
}

private enum PetPanelTestError: Error {
    case unused
}
