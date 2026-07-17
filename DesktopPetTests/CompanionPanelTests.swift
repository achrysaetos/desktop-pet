import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CompanionPanelTests: XCTestCase {
    func testCharacterPanelIsAlwaysPresentButNeverKey() {
        let panel = CharacterPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 360)
        )

        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.canHide)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.stationary))
    }

    func testControlsPanelAloneCanBecomeKey() {
        let panel = ControlsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 640)
        )

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testCompanionControllerAlwaysShowsCharacterAndRestoresHiddenControls() async {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let store = CompanionPreferencesStore(
            PetPreferences(
                characterOriginX: 100,
                characterOriginY: 400,
                controlsHidden: true,
                characterSize: .medium
            )
        )
        let preferences = PetPreferencesController(store: store)
        let session = PetSession(preferencesController: preferences)
        let controller = CompanionWindowController(
            session: session,
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )

        XCTAssertEqual(
            controller.characterPanel.frame,
            NSRect(x: 100, y: 400, width: 240, height: 360)
        )
        XCTAssertEqual(
            controller.controlsPanel.frame,
            NSRect(x: 348, y: 120, width: 376, height: 640)
        )

        controller.show()
        XCTAssertTrue(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)

        controller.handleCharacterClick()
        XCTAssertFalse(preferences.preferences.controlsHidden)
        XCTAssertTrue(controller.controlsPanel.isVisible)
        XCTAssertFalse(controller.characterPanel.isKeyWindow)

        controller.handleCharacterClick()
        XCTAssertTrue(preferences.preferences.controlsHidden)
        XCTAssertFalse(controller.controlsPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isKeyWindow)
        XCTAssertTrue(controller.characterPanel.isVisible)

        await controller.shutdown()
        XCTAssertFalse(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)
    }

    func testCompanionControllerShutdownIsIdempotent() async {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let store = CompanionPreferencesStore(PetPreferences())
        let preferences = PetPreferencesController(store: store)
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )
        controller.show()

        await controller.shutdown()
        await controller.shutdown()

        XCTAssertFalse(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)
    }

    func testClickThroughOnlyAffectsCharacterPanelAndExpires() async {
        let now = Date(timeIntervalSinceReferenceDate: 2_000)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences())
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )

        preferences.setClickThrough(true, now: now)
        controller.refreshEphemeralState(at: now)
        XCTAssertTrue(controller.characterPanel.ignoresMouseEvents)
        XCTAssertFalse(controller.controlsPanel.ignoresMouseEvents)

        controller.refreshEphemeralState(
            at: CharacterClickThroughPolicy.deadline(startingAt: now)
        )
        XCTAssertFalse(controller.characterPanel.ignoresMouseEvents)
        XCTAssertFalse(preferences.isClickThrough)
        await controller.shutdown()
    }

    func testCharacterPressButtonNotifiesOwnerAtMouseDownBoundary() {
        let button = CharacterPressButton()
        var pressCount = 0
        button.onPress = { pressCount += 1 }

        button.notifyPress()

        XCTAssertEqual(pressCount, 1)
    }

    func testShutdownIsTerminalForShowAndInteraction() async {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences(controlsHidden: true))
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )

        await controller.shutdown()
        controller.show()
        controller.handleCharacterClick()

        XCTAssertFalse(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)
        XCTAssertTrue(preferences.preferences.controlsHidden)
    }

    func testShutdownDoesNotWaitForSuspendedVisibilityCommand() async throws {
        let fixture = try SuspendingVisibilityRuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences())
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { host },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )
        controller.show()
        try await waitUntil { host.state == .ready }
        _ = try await host.webView.evaluateJavaScript("globalThis.suspendVisibility = true")

        let shutdown = Task { await controller.shutdown() }
        try await Task.sleep(for: .milliseconds(350))
        let disposedWithoutVisibilityReply = host.state == .disposed
        if !disposedWithoutVisibilityReply {
            _ = try? await host.webView.evaluateJavaScript("globalThis.resumeVisibility?.()")
        }
        await shutdown.value

        XCTAssertTrue(disposedWithoutVisibilityReply)
        XCTAssertNil(host.webView)
    }

    func testDisplayRemovalRehomesCharacterAndPersistsRecoveredOrigin() async {
        let removedDisplay = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let remainingDisplay = NSRect(x: -900, y: 0, width: 900, height: 700)
        let displayState = MutableVisibleFrames([removedDisplay])
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences(
                characterOriginX: 900,
                characterOriginY: 400
            ))
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { displayState.frames },
            fallbackVisibleFrame: { remainingDisplay }
        )

        let originalFrame = controller.characterPanel.frame
        let originalX = preferences.preferences.characterOriginX
        let originalY = preferences.preferences.characterOriginY
        displayState.frames = []
        controller.recoverLayoutAfterDisplayChange()
        XCTAssertEqual(controller.characterPanel.frame, originalFrame)
        XCTAssertEqual(preferences.preferences.characterOriginX, originalX)
        XCTAssertEqual(preferences.preferences.characterOriginY, originalY)

        displayState.frames = [remainingDisplay]
        controller.recoverLayoutAfterDisplayChange()

        XCTAssertTrue(remainingDisplay.contains(controller.characterPanel.frame))
        XCTAssertTrue(remainingDisplay.contains(controller.controlsPanel.frame))
        XCTAssertEqual(
            preferences.preferences.characterOriginX,
            controller.characterPanel.frame.minX
        )
        XCTAssertEqual(
            preferences.preferences.characterOriginY,
            controller.characterPanel.frame.minY
        )
        await controller.shutdown()
    }

    func testWakeExpiresClickThroughAndRestoresMouseInteraction() async {
        let start = Date(timeIntervalSinceReferenceDate: 5_000)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences())
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )
        preferences.setClickThrough(true, now: start)
        controller.refreshEphemeralState(at: start)
        XCTAssertTrue(controller.characterPanel.ignoresMouseEvents)

        controller.handleScreenWake(
            at: CharacterClickThroughPolicy.deadline(startingAt: start)
        )

        XCTAssertFalse(preferences.isClickThrough)
        XCTAssertFalse(controller.characterPanel.ignoresMouseEvents)
        await controller.shutdown()
    }

    func testCharacterAccessibilityExposesLabelAndPressAction() {
        let view = CharacterInteractionView()
        var clickCount = 0
        view.onClick = { clickCount += 1 }

        XCTAssertTrue(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityRole(), .button)
        XCTAssertEqual(view.accessibilityLabel(), "Desktop Pet character")
        XCTAssertTrue(view.accessibilityPerformPress())
        XCTAssertEqual(clickCount, 1)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await condition()), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let completed = await condition()
        XCTAssertTrue(completed)
    }
}

private final class CompanionPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(_ preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}

@MainActor
private final class MutableVisibleFrames {
    var frames: [NSRect]

    init(_ frames: [NSRect]) {
        self.frames = frames
    }
}

private struct SuspendingVisibilityRuntimeFixture {
    let rootURL: URL

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "SuspendingVisibilityRuntime-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let csp = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self' blob: desktop-pet-asset:; object-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'; worker-src 'none'"
        try """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <script src="./runtime.js"></script>
        """.write(
            to: rootURL.appendingPathComponent("index.html"),
            atomically: true,
            encoding: .utf8
        )
        try """
        globalThis.desktopPetCharacter = {
          receive: async (operation) => {
            if (operation === "setVisibility" && globalThis.suspendVisibility) {
              globalThis.visibilitySuspended = true;
              await new Promise((resolve) => { globalThis.resumeVisibility = resolve; });
            }
          }
        };
        globalThis.webkit.messageHandlers.desktopPetRenderer.postMessage({
          type: "ready",
          protocolVersion: 1,
          capabilities: [
            "configure", "setIntent", "react", "setAttentionTarget", "setVisibility", "dispose"
          ]
        });
        """.write(
            to: rootURL.appendingPathComponent("runtime.js"),
            atomically: true,
            encoding: .utf8
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
