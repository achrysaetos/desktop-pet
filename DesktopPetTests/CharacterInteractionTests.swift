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

    func testInteractionOverlayAccessibilityActionStartsChat() {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate

        XCTAssertEqual(overlay.accessibilityRole(), .button)
        XCTAssertEqual(overlay.accessibilityLabel(), "Desktop Pet character")
        XCTAssertEqual(overlay.accessibilityHelp(), "Chat with Desktop Pet")
        XCTAssertTrue(overlay.accessibilityPerformPress())
        XCTAssertEqual(delegate.requestOpenCount, 0)
        XCTAssertEqual(delegate.toggleCount, 1)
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

    func testStatusMenuPolicyCoversEveryLiveVoiceStateExactly() {
        let failure = VoiceFailure(message: "Closed", retryGate: .allowed)
        let cases: [(LiveVoiceState, [CharacterMenuCommand])] = [
            (.idle, [.openPanel, .quit]),
            (.unavailable(.notConnected), [.openPanel, .quit]),
            (.failed(failure), [.openPanel, .quit]),
            (.requestingPermission, [.openPanel, .endVoice, .quit]),
            (.connecting, [.openPanel, .endVoice, .quit]),
            (
                .listening(muted: false),
                [.openPanel, .muteVoice, .endVoice, .quit]
            ),
            (
                .speaking(muted: false),
                [.openPanel, .muteVoice, .endVoice, .quit]
            ),
            (
                .listening(muted: true),
                [.openPanel, .unmuteVoice, .endVoice, .quit]
            ),
            (
                .speaking(muted: true),
                [.openPanel, .unmuteVoice, .endVoice, .quit]
            ),
            (.stopping, [.openPanel, .endVoice, .quit]),
        ]

        for (state, expected) in cases {
            XCTAssertEqual(CharacterStatusMenuPolicy.commands(for: state), expected)
        }
        XCTAssertFalse(
            CharacterStatusMenuPolicy.isEnabled(.endVoice, for: .stopping)
        )
        XCTAssertTrue(
            CharacterStatusMenuPolicy.isEnabled(.openPanel, for: .stopping)
        )
        XCTAssertTrue(
            CharacterStatusMenuPolicy.isEnabled(.quit, for: .stopping)
        )
    }

    func testStatusVoiceActionsRouteOnlyToSynchronousMuteAndEndMethods() {
        let session = CharacterVoiceSessionSpy()

        XCTAssertTrue(
            CharacterStatusMenuActionDispatcher.perform(.muteVoice, session: session)
        )
        XCTAssertTrue(
            CharacterStatusMenuActionDispatcher.perform(.unmuteVoice, session: session)
        )
        XCTAssertTrue(
            CharacterStatusMenuActionDispatcher.perform(.endVoice, session: session)
        )
        XCTAssertFalse(
            CharacterStatusMenuActionDispatcher.perform(.openPanel, session: session)
        )
        XCTAssertFalse(
            CharacterStatusMenuActionDispatcher.perform(.quit, session: session)
        )

        XCTAssertEqual(session.actions, ["toggle-mute", "toggle-mute", "end-voice"])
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
                systemReducedMotion: true,
                renderPolicy: .suspended,
                dancing: true
            ),
            CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .suspended,
                avatar: .male,
                scale: .large,
                dancing: true
            )
        )

        preferences.pausedAnimations = false
        preferences.forceReducedMotion = true
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                systemReducedMotion: false,
                renderPolicy: .idle,
                dancing: false
            ).renderPolicy,
            .idle
        )
        XCTAssertTrue(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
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

}

@MainActor
private final class InteractionDelegateSpy: CharacterInteractionOverlayDelegate {
    private(set) var toggleCount = 0
    private(set) var requestOpenCount = 0
    private(set) var hoverPoints: [NSPoint?] = []
    private(set) var directInteractionChanges: [Bool] = []

    func characterInteractionOverlayDidTogglePanel(_ overlay: CharacterInteractionOverlay) {
        toggleCount += 1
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
private final class CharacterVoiceSessionSpy: CharacterVoiceSessionControlling {
    private(set) var actions: [String] = []

    func toggleVoiceMute() {
        actions.append("toggle-mute")
    }

    func endVoice() {
        actions.append("end-voice")
    }
}
