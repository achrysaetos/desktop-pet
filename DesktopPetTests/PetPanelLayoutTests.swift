import AppKit
import SwiftUI
import XCTest
@testable import DesktopPet

@MainActor
final class PetPanelLayoutTests: XCTestCase {
    func testProductionCharacterSettingsDoNotExposeDancingControl() throws {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceURL = testDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("DesktopPet/UI/PetRootView.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        XCTAssertFalse(source.contains("\"Dancing\""))
        XCTAssertFalse(source.contains(".setDancing("))
    }

    func testPlacementDelegateReportsFinalVisibleFrameAfterEveryRefit() throws {
        let controller = PetPanelController(
            session: makePanelSession(),
            characterSettings: CharacterSettingsModel()
        )
        let delegate = PetPanelPlacementDelegateSpy()
        controller.placementDelegate = delegate
        let characterFrame = NSRect(x: 100, y: 300, width: 220, height: 352)
        let visibleFrame = NSRect(x: 0, y: 0, width: 800, height: 700)

        controller.setAnchor(characterFrame: characterFrame, visibleFrame: visibleFrame)
        controller.open(activate: false)
        let visiblePlacement = try XCTUnwrap(delegate.frames.last ?? nil)
        XCTAssertEqual(visiblePlacement, controller.panel.frame)

        let reportCount = delegate.frames.count
        controller.setAnchor(characterFrame: characterFrame, visibleFrame: visibleFrame)

        XCTAssertEqual(delegate.frames.count, reportCount + 1)
        XCTAssertEqual(try XCTUnwrap(delegate.frames.last ?? nil), controller.panel.frame)
    }

    func testPlacementDelegateReportsNilAfterPanelIsHidden() throws {
        let controller = PetPanelController(
            session: makePanelSession(),
            characterSettings: CharacterSettingsModel()
        )
        let delegate = PetPanelPlacementDelegateSpy()
        controller.placementDelegate = delegate
        controller.open(activate: false)
        XCTAssertNotNil(delegate.frames.last ?? nil)

        XCTAssertTrue(controller.dismissForConversation())

        XCTAssertNil(try XCTUnwrap(delegate.frames.last))
    }

    func testOutsideDismissalReportsNilPlacementAfterHidingPanel() throws {
        let controller = PetPanelController(
            session: makePanelSession(),
            characterSettings: CharacterSettingsModel()
        )
        let delegate = PetPanelPlacementDelegateSpy()
        controller.placementDelegate = delegate
        controller.open(activate: false)
        XCTAssertNotNil(delegate.frames.last ?? nil)

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )

        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(try XCTUnwrap(delegate.frames.last))
    }

    func testLatestReplyPersistenceBindingReflectsAndUpdatesSession() {
        let session = makePanelSession()
        let view = PetRootView(
            session: session,
            characterSettings: CharacterSettingsModel(),
            onCollapseChanged: { _ in },
            onContentHeightChange: { _ in }
        )

        XCTAssertTrue(view.latestReplyPersistenceSelection.wrappedValue)
        view.latestReplyPersistenceSelection.wrappedValue = false
        XCTAssertFalse(session.keepsLatestReplyVisible)
    }

    func testGeometryFitsShortContentAndClampsTallContent() {
        let visible = NSRect(x: 0, y: 0, width: 800, height: 700)

        XCTAssertEqual(
            PetPanelGeometry.size(contentHeight: 188, visibleFrame: visible),
            NSSize(width: 300, height: 188)
        )
        XCTAssertEqual(
            PetPanelGeometry.size(contentHeight: 900, visibleFrame: visible),
            NSSize(width: 300, height: 420)
        )
    }

    func testGeometryHonorsMinimumAndSmallScreenVisibleInsets() {
        XCTAssertEqual(
            PetPanelGeometry.size(
                contentHeight: 0,
                visibleFrame: NSRect(x: 0, y: 0, width: 240, height: 200)
            ),
            NSSize(width: 216, height: 44)
        )
        XCTAssertEqual(
            PetPanelGeometry.size(
                contentHeight: 900,
                visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 300)
            ),
            NSSize(width: 300, height: 276)
        )
    }

    func testReportedContentHeightRemainsAuthoritativeOverInitialFittingEstimate() {
        var measurement = PetPanelContentMeasurement()

        XCTAssertEqual(measurement.heightForPresentation(fittingHeight: 188), 188)
        XCTAssertNil(measurement.reportedHeight)

        XCTAssertTrue(measurement.report(236))
        XCTAssertEqual(measurement.heightForPresentation(fittingHeight: 188), 236)
        XCTAssertEqual(measurement.reportedHeight, 236)
    }

    func testShowThenSetAnchorPreservesInitialFitBeforePreferenceReport() throws {
        let session = makePanelSession()
        let characterSettings = CharacterSettingsModel()
        let controller = PetPanelController(
            session: session,
            characterSettings: characterSettings
        )
        let hostingController = try XCTUnwrap(
            controller.panel.contentViewController as? NSHostingController<PetRootView>
        )
        // Reproduce startup before the preference callback reaches the controller.
        hostingController.rootView = PetRootView(
            session: session,
            characterSettings: characterSettings,
            onCollapseChanged: { _ in },
            onContentHeightChange: { _ in }
        )
        controller.show()
        let fittedHeight = controller.panel.frame.height
        XCTAssertGreaterThan(fittedHeight, PetSurfaceMetrics.minimumHeight)

        let characterFrame = NSRect(x: 100, y: 300, width: 220, height: 352)
        let visibleFrame = NSRect(x: 0, y: 0, width: 800, height: 700)
        controller.setAnchor(
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(controller.panel.frame.height, fittedHeight, accuracy: 0.5)
        let anchoredFrame = controller.panel.frame
        controller.setAnchor(
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(controller.panel.frame, anchoredFrame)
    }

    func testRefitPolicySkipsSameFrameForDifferentHeightsAboveMaximum() {
        let visible = NSRect(x: 0, y: 0, width: 800, height: 700)
        let character = NSRect(x: 100, y: 300, width: 220, height: 352)
        let currentFrame = CharacterPlacement.conversationPlacement(
            surfaceSize: PetPanelGeometry.size(contentHeight: 421, visibleFrame: visible),
            characterFrame: character,
            visibleFrame: visible
        ).frame

        XCTAssertNil(
            PetPanelRefitPolicy.frameToApply(
                contentHeight: 900,
                currentFrame: currentFrame,
                characterFrame: character,
                visibleFrame: visible
            )
        )
    }

    func testDisclosureStateStartsCollapsedAndKeepsOnlyOneSectionOpen() {
        var state = PetPanelViewState()

        XCTAssertNil(state.expandedSection)

        state.setExpanded(.task, true)
        XCTAssertEqual(state.expandedSection, .task)

        state.setExpanded(.character, true)
        XCTAssertEqual(state.expandedSection, .character)

        state.setExpanded(.task, false)
        XCTAssertEqual(state.expandedSection, .character)

        state.setExpanded(.character, false)
        XCTAssertNil(state.expandedSection)
    }

    func testCollapsedSummariesAreCompactAndDerived() {
        XCTAssertEqual(
            PetPanelSummary.task(folderPath: "/Users/pet/desktop-pet", model: "gpt-5"),
            "desktop-pet · gpt-5"
        )
        XCTAssertEqual(
            PetPanelSummary.task(folderPath: nil, model: nil),
            "No workspace · Default"
        )
        XCTAssertEqual(
            PetPanelSummary.character(avatar: .female, scale: .medium),
            "Female · Medium"
        )
        XCTAssertEqual(PetPanelSummary.activity(itemCount: 0, status: "Ready"), "Ready")
        XCTAssertEqual(PetPanelSummary.activity(itemCount: 1, status: "Ready"), "1 item")
        XCTAssertEqual(PetPanelSummary.activity(itemCount: 3, status: "Ready"), "3 items")
    }

    func testDismissForConversationClosesOrdinarySettings() {
        let session = makePanelSession()
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.open(activate: false)

        XCTAssertTrue(controller.dismissForConversation())
        XCTAssertTrue(session.isCollapsed)
        XCTAssertFalse(controller.isVisible)
    }

    func testDismissForConversationRefusesUnresolvedAttention() async {
        let session = makePanelSession()
        await session.connect()
        session.receive(
            .pendingRequest(
                PendingServerRequest(
                    id: .integer(2),
                    method: "item/commandExecution/requestApproval",
                    params: .object([
                        "threadId": .string("panel-test-thread"),
                        "turnId": .string("attention-turn"),
                        "command": .string("pwd"),
                    ])
                )
            )
        )
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.presentForPendingRequest()

        XCTAssertFalse(controller.dismissForConversation())
        XCTAssertFalse(session.isCollapsed)
        XCTAssertTrue(controller.isVisible)
    }

    func testOrdinarySettingsDismissesOnAppDeactivationAndPersistsCollapsed() {
        let session = makePanelSession()
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.open(activate: false)

        XCTAssertTrue(controller.isVisible)

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )

        XCTAssertTrue(session.isCollapsed)
        XCTAssertFalse(controller.isVisible)
    }

    func testOrdinarySettingsDismissesOnPanelKeyLoss() throws {
        let session = makePanelSession()
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.open(activate: false)

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: try XCTUnwrap(controller.panel)
        )

        XCTAssertTrue(session.isCollapsed)
        XCTAssertFalse(controller.isVisible)
    }

    func testRepeatedOutsideDismissalNotificationsAreIdempotent() {
        let session = makePanelSession()
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.open(activate: false)

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )

        XCTAssertTrue(session.isCollapsed)
        XCTAssertFalse(controller.isVisible)
    }

    func testOutsideDismissalObserversDoNotRetainController() {
        let session = makePanelSession()
        weak var controller: PetPanelController?

        do {
            let retainedController = PetPanelController(
                session: session,
                characterSettings: CharacterSettingsModel()
            )
            controller = retainedController
        }

        XCTAssertNil(controller)
    }

    func testRequiredAttentionPreventsOutsideDismissal() async {
        let session = makePanelSession()
        await session.connect()
        session.receive(
            .pendingRequest(
                PendingServerRequest(
                    id: .integer(1),
                    method: "item/commandExecution/requestApproval",
                    params: .object([
                        "threadId": .string("panel-test-thread"),
                        "turnId": .string("attention-turn"),
                        "command": .string("pwd"),
                    ])
                )
            )
        )
        let controller = PetPanelController(
            session: session,
            characterSettings: CharacterSettingsModel()
        )
        controller.presentForPendingRequest()

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )

        XCTAssertFalse(session.isCollapsed)
        XCTAssertTrue(controller.isVisible)
    }
}

@MainActor
private func makePanelSession() -> PetSession {
    PetSession(
        serviceFactory: { PanelTestService() },
        preferencesStore: PanelTestPreferencesStore(
            preferences: PetPreferences(selectedFolderPath: "/tmp", isCollapsed: false)
        )
    )
}

private actor PanelTestService: CodexServing {
    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        ConnectionInfo(codexVersion: "test", codexHome: nil, userAgent: nil, warning: nil)
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] { [] }

    func listModels() async throws -> [ModelOption] { [] }

    func startThread(cwd: String) async throws -> ThreadInfo {
        ThreadInfo(
            id: "panel-test-thread",
            cwd: cwd,
            runtimeStatus: .idle,
            model: nil,
            sandbox: nil,
            approvalPolicy: nil
        )
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try await startThread(cwd: cwd)
    }

    func unsubscribeThread(threadId: String) async throws {}

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        TurnInfo(id: "turn")
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {}

    func interrupt(threadId: String, turnId: String) async throws {}

    func respond(requestId: RPCID, result: JSONValue) async throws {}

    func disconnect() async {}
}

private final class PanelTestPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}

@MainActor
private final class PetPanelPlacementDelegateSpy: PetPanelPlacementDelegate {
    private(set) var frames: [NSRect?] = []

    func petPanelController(
        _ controller: PetPanelController,
        didUpdateVisibleFrame frame: NSRect?
    ) {
        frames.append(frame)
    }
}
