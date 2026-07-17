import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterInteractionTests: XCTestCase {
    func testDragBeginsAtExactlyFourPointsAndSuppressesClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 20, y: 30))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 23.99, y: 30)))
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 24, y: 30)),
            NSPoint(x: 4, y: 0)
        )
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 27, y: 32)),
            NSPoint(x: 3, y: 2)
        )
        XCTAssertFalse(interaction.end())
    }

    func testReleaseBeforeThresholdIsSingleClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 0, y: 0))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 2, y: 2)))
        XCTAssertTrue(interaction.end())
        XCTAssertFalse(interaction.end())
    }

    func testHoverIsForwardedAtNoMoreThanThirtyHertz() {
        var interaction = CharacterInteractionStateMachine()

        XCTAssertTrue(interaction.shouldForwardHover(at: 10))
        XCTAssertFalse(interaction.shouldForwardHover(at: 10.02))
        XCTAssertTrue(interaction.shouldForwardHover(at: 10 + (1.0 / 30.0)))
        interaction.resetHoverThrottle()
        XCTAssertTrue(interaction.shouldForwardHover(at: 10.001))
    }

    func testCharacterPanelIsTransparentNonactivatingAndAllSpaces() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertFalse(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.frame.size, CharacterScale.medium.windowSize)
        XCTAssertTrue(panel.contentView?.subviews.last === panel.interactionOverlay)
        XCTAssertEqual(PetPanelController.panelSize, CharacterPlacement.panelSize)
    }

    func testCharacterPanelCanSwapToAMeaningfulVisibleFallback() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )
        let fallback = CharacterNativeFallbackView(frame: .zero)

        panel.installRendererView(fallback)

        XCTAssertNil(renderer.superview)
        XCTAssertTrue(panel.rendererView === fallback)
        XCTAssertTrue(panel.contentView?.subviews.last === panel.interactionOverlay)
        XCTAssertEqual(fallback.accessibilityLabel(), "Desktop Pet character unavailable")
        let labels = fallback.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("Desktop Pet"))
        XCTAssertTrue(labels.contains("Character unavailable"))
        XCTAssertTrue(fallback.subviews.contains { $0 is NSImageView })
    }

    func testInteractionOverlayAccessibilityPressActivatesConversation() {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate

        XCTAssertEqual(overlay.accessibilityRole(), .button)
        XCTAssertEqual(overlay.accessibilityLabel(), "Desktop Pet character")
        XCTAssertEqual(overlay.accessibilityHelp(), "Start a conversation with Desktop Pet")
        XCTAssertTrue(overlay.accessibilityPerformPress())
        XCTAssertEqual(delegate.activateConversationCount, 1)
        XCTAssertEqual(delegate.requestOpenCount, 0)
    }

    func testRightClickOpensPanelDirectly() throws {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )

        overlay.rightMouseDown(with: event)

        XCTAssertEqual(delegate.requestOpenCount, 1)
        XCTAssertEqual(delegate.activateConversationCount, 0)
    }

    func testLeftClickActivatesConversationButDragAtFourPointsDoesNot() throws {
        let overlay = CharacterInteractionOverlay(
            frame: NSRect(x: 0, y: 0, width: 100, height: 100)
        )
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate
        let down = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )
        let up = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 2,
                windowNumber: 0,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            )
        )

        overlay.mouseDown(with: down)
        overlay.mouseUp(with: up)
        XCTAssertEqual(delegate.activateConversationCount, 1)

        overlay.mouseDown(with: down)
        let drag = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: NSPoint(x: 14, y: 10),
                modifierFlags: [],
                timestamp: 3,
                windowNumber: 0,
                context: nil,
                eventNumber: 3,
                clickCount: 1,
                pressure: 1
            )
        )
        overlay.mouseDragged(with: drag)
        overlay.mouseUp(with: up)

        XCTAssertEqual(delegate.activateConversationCount, 1)
    }

    func testDirectPressAlsoForwardsPointerActivityToRendererBridge() throws {
        let overlay = CharacterInteractionOverlay(
            frame: NSRect(x: 0, y: 0, width: 100, height: 100)
        )
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate
        let press = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 25, y: 75),
                modifierFlags: [],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )

        overlay.mouseDown(with: press)

        XCTAssertEqual(delegate.directInteractionChanges, [true])
        XCTAssertEqual(delegate.hoverPoints, [NSPoint(x: 0.25, y: 0.25)])
    }

    func testPointerNormalizationUsesRendererTopOriginAndClamps() {
        let bounds = NSRect(x: 10, y: 20, width: 100, height: 200)

        XCTAssertEqual(
            CharacterPointerNormalization.normalized(
                NSPoint(x: 35, y: 170),
                in: bounds
            ),
            NSPoint(x: 0.25, y: 0.25)
        )
        XCTAssertEqual(
            CharacterPointerNormalization.normalized(
                NSPoint(x: -100, y: 500),
                in: bounds
            ),
            NSPoint(x: 0, y: 0)
        )
        XCTAssertNil(
            CharacterPointerNormalization.normalized(.zero, in: .zero)
        )
    }

    func testStatusMenuContainsOnlyOpenAndQuit() {
        XCTAssertEqual(
            CharacterMenuCommand.statusCommands,
            [.openPanel, .quit]
        )
    }

    func testCoordinatorMapsPreferencesToRendererConfiguration() {
        var preferences = CharacterPreferences(
            avatar: .male,
            scale: .large,
            pausedAnimations: true,
            forceReducedMotion: false
        )
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: .left,
                systemReducedMotion: true,
                renderPolicy: .suspended,
                dancing: true
            ),
            CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .suspended,
                avatar: .male,
                scale: .large,
                panelSide: .left,
                dancing: true
            )
        )

        preferences.pausedAnimations = false
        preferences.forceReducedMotion = true
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: nil,
                systemReducedMotion: false,
                renderPolicy: .idle,
                dancing: false
            ).renderPolicy,
            .idle
        )
        XCTAssertTrue(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: nil,
                systemReducedMotion: false,
                renderPolicy: .idle,
                dancing: false
            ).reducedMotion
        )
    }

    func testRendererSurfaceKeepsFallbackUntilSnapshotAcknowledgedReady() {
        XCTAssertEqual(CharacterRendererSurface(status: .loading), .nativeFallback)
        XCTAssertEqual(CharacterRendererSurface(status: .fallback), .nativeFallback)
        XCTAssertEqual(CharacterRendererSurface(status: .ready), .webView)
    }

    func testRenderPolicyPrecedenceCoversLifecycleWorkAndDirectActivity() {
        var inputs = CharacterRenderPolicyInputs(
            isPaused: false,
            isScreenAsleep: false,
            isCharacterOccluded: false,
            hasActiveTool: false,
            hasAttention: false,
            hasDirectInteraction: false,
            health: .ready
        )
        XCTAssertEqual(inputs.policy, .idle)

        inputs.health = .working
        XCTAssertEqual(inputs.policy, .active)
        inputs.health = .ready
        inputs.hasActiveTool = true
        XCTAssertEqual(inputs.policy, .active)
        inputs.hasActiveTool = false
        inputs.hasAttention = true
        XCTAssertEqual(inputs.policy, .active)
        inputs.hasAttention = false
        inputs.hasDirectInteraction = true
        XCTAssertEqual(inputs.policy, .active)

        inputs.isPaused = true
        XCTAssertEqual(inputs.policy, .suspended)
        inputs.isPaused = false
        inputs.isScreenAsleep = true
        XCTAssertEqual(inputs.policy, .suspended)
        inputs.isScreenAsleep = false
        inputs.isCharacterOccluded = true
        XCTAssertEqual(inputs.policy, .suspended)
    }

    func testRenderLifecycleMapsWorkspaceNotificationsAndDeduplicatesTransitions() throws {
        var lifecycle = CharacterRenderLifecycleState()
        XCTAssertEqual(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.screensDidSleepNotification
            ),
            .screenSleep
        )
        XCTAssertEqual(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.screensDidWakeNotification
            ),
            .screenWake
        )
        XCTAssertNil(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.didLaunchApplicationNotification
            )
        )

        XCTAssertTrue(lifecycle.apply(.screenSleep))
        XCTAssertFalse(lifecycle.apply(.screenSleep))
        XCTAssertTrue(lifecycle.isScreenAsleep)
        XCTAssertTrue(lifecycle.apply(.screenWake))
        XCTAssertFalse(lifecycle.isScreenAsleep)
        XCTAssertTrue(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertTrue(lifecycle.isCharacterOccluded)
        XCTAssertFalse(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertTrue(lifecycle.apply(.pointerPresenceChanged(true)))
        XCTAssertTrue(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.pointerPresenceChanged(false)))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.pointerPressChanged(true)))
        XCTAssertTrue(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.screenSleep))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.screenWake))
        XCTAssertTrue(lifecycle.apply(.pointerPressChanged(true)))
        XCTAssertTrue(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
    }

    func testCoordinatorCreatesAnchorsActivatesAndDisposesConversationController() {
        let session = PetSession(
            serviceFactory: { InteractionUnusedCodexService() },
            preferencesStore: InteractionPetPreferencesStore(),
            cwd: ""
        )
        let settings = CharacterSettingsModel()
        let petPanel = PetPanelController(session: session, characterSettings: settings)
        let conversation = CharacterConversationControllerSpy()
        let coordinator = CharacterCoordinator(
            session: session,
            petPanelController: petPanel,
            settingsModel: settings,
            preferencesStore: InteractionCharacterPreferencesStore(),
            legacyPositionStore: InteractionLegacyPositionStore(),
            bundle: Bundle(for: CharacterInteractionTests.self),
            conversationControllerFactory: { _, _, _ in conversation }
        )
        let initialAnchorCount = conversation.anchors.count

        coordinator.characterInteractionOverlayDidActivateConversation(
            CharacterInteractionOverlay(frame: .zero)
        )
        coordinator.characterInteractionOverlay(
            CharacterInteractionOverlay(frame: .zero),
            didDragBy: NSPoint(x: -10, y: -10)
        )
        settings.selectScale(.large)
        settings.resetPosition()
        NotificationCenter.default.post(
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        XCTAssertEqual(conversation.activationCount, 1)
        XCTAssertGreaterThanOrEqual(initialAnchorCount, 1)
        XCTAssertGreaterThanOrEqual(conversation.anchors.count, initialAnchorCount + 4)
        XCTAssertTrue(conversation.anchors.allSatisfy { !$0.visibleFrame.isEmpty })

        coordinator.dispose()
        XCTAssertEqual(conversation.disposeCount, 1)
    }

}

@MainActor
private final class InteractionDelegateSpy: CharacterInteractionOverlayDelegate {
    private(set) var activateConversationCount = 0
    private(set) var requestOpenCount = 0
    private(set) var hoverPoints: [NSPoint?] = []
    private(set) var directInteractionChanges: [Bool] = []

    func characterInteractionOverlayDidActivateConversation(
        _ overlay: CharacterInteractionOverlay
    ) {
        activateConversationCount += 1
    }

    func characterInteractionOverlayDidRequestOpenPanel(_ overlay: CharacterInteractionOverlay) {
        requestOpenCount += 1
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {}

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAt point: NSPoint?
    ) {
        hoverPoints.append(point)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {
        directInteractionChanges.append(isActive)
    }

}

@MainActor
private final class CharacterConversationControllerSpy: CharacterConversationControlling {
    struct Anchor {
        let characterFrame: NSRect
        let visibleFrame: NSRect
    }

    private(set) var anchors: [Anchor] = []
    private(set) var activationCount = 0
    private(set) var disposeCount = 0

    func activateFromCharacter() {
        activationCount += 1
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchors.append(Anchor(characterFrame: characterFrame, visibleFrame: visibleFrame))
    }

    func dispose() {
        disposeCount += 1
    }
}

private final class InteractionUnusedCodexService: CodexServing {
    func connect(eventHandler: @escaping @Sendable (CodexEvent) async -> Void) async throws -> ConnectionInfo { fatalError() }
    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] { fatalError() }
    func listModels() async throws -> [ModelOption] { fatalError() }
    func startThread(cwd: String) async throws -> ThreadInfo { fatalError() }
    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo { fatalError() }
    func unsubscribeThread(threadId: String) async throws { fatalError() }
    func startTurn(threadId: String, text: String, overrides: TurnOverrides) async throws -> TurnInfo { fatalError() }
    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws { fatalError() }
    func interrupt(threadId: String, turnId: String) async throws { fatalError() }
    func respond(requestId: RPCID, result: JSONValue) async throws { fatalError() }
    func disconnect() async {}
}

private final class InteractionPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    func load() -> PetPreferences { PetPreferences() }
    func save(_ preferences: PetPreferences) {}
}

private final class InteractionCharacterPreferencesStore: CharacterPreferencesStoring {
    private var value = CharacterPreferences()

    func load() -> CharacterPreferences { value }
    func save(_ preferences: CharacterPreferences) -> Bool {
        value = preferences
        return true
    }
}

private final class InteractionLegacyPositionStore: CharacterLegacyPositionStoring {
    func loadOrigin() -> NSPoint? { nil }
    func clearOrigin() {}
}
