import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterPanelTests: XCTestCase {
    func testStatusMenuStartsEmptyAndPopulatesOnlyWhenDelegateRequestsUpdate() throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let menu = try statusMenu(of: fixture.coordinator)

        XCTAssertEqual(menu.numberOfItems, 0)

        fixture.coordinator.menuNeedsUpdate(menu)

        XCTAssertEqual(menu.items.map(\.title), ["Open Panel", "Quit"])
    }

    func testStatusMenuRendersAndPerformsLiveVoiceActionsDirectly() async throws {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let menu = try statusMenu(of: fixture.coordinator)
        let remote = CharacterPanelVoiceRemote()

        XCTAssertTrue(fixture.voice.start(threadID: "task", remote: remote))
        let host = try XCTUnwrap(fixture.hosts.first)

        fixture.coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(fixture.voice.state, .requestingPermission)
        XCTAssertEqual(menu.items.map(\.title), ["Open Panel", "End Voice", "Quit"])
        XCTAssertTrue(menu.items[1].isEnabled)

        host.emit(.captureStarted(generation: host.generation))
        fixture.coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(fixture.voice.state, .connecting)
        XCTAssertEqual(menu.items.map(\.title), ["Open Panel", "End Voice", "Quit"])
        XCTAssertTrue(menu.items[1].isEnabled)

        fixture.voice.consume(
            .started(threadID: "task", sessionID: "task", version: .v3),
            selectedThreadID: "task"
        )
        fixture.voice.consume(
            .sdp(threadID: "task", value: "answer"),
            selectedThreadID: "task"
        )
        host.emit(.peerState(generation: host.generation, state: .connected))
        await eventually {
            fixture.voice.state == .listening(muted: false)
        }

        fixture.coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(
            menu.items.map(\.title),
            ["Open Panel", "Mute", "End Voice", "Quit"]
        )
        menu.performActionForItem(at: 1)
        await eventually {
            fixture.voice.state == .listening(muted: true)
        }

        fixture.coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(
            menu.items.map(\.title),
            ["Open Panel", "Unmute", "End Voice", "Quit"]
        )
        menu.performActionForItem(at: 2)
        XCTAssertEqual(fixture.voice.state, .stopping)

        fixture.coordinator.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.map(\.title), ["Open Panel", "End Voice", "Quit"])
        XCTAssertFalse(menu.items[1].isEnabled)

        fixture.voice.consume(
            .closed(threadID: "task", reason: .requested),
            selectedThreadID: "task"
        )
        await fixture.voice.waitForTerminalHostDisposal()
    }

    func testWorkspaceSleepAndSessionLockEndVoiceWithoutWakeRestart() async {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        let notifications = NSWorkspace.shared.notificationCenter

        for endNotification in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            XCTAssertTrue(
                fixture.voice.start(
                    threadID: "task",
                    remote: CharacterPanelVoiceRemote()
                )
            )
            notifications.post(name: NSWorkspace.didWakeNotification, object: nil)
            XCTAssertEqual(fixture.voice.state, .requestingPermission)

            notifications.post(name: endNotification, object: nil)
            XCTAssertEqual(fixture.voice.state, .stopping)
            await fixture.voice.waitForTerminalHostDisposal()
            XCTAssertEqual(fixture.voice.state, .idle)
        }
    }

    func testCoordinatorMediaMountSurvivesActualConversationCollapseAndSettingsClose() async
        throws
    {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        XCTAssertTrue(
            fixture.voice.start(
                threadID: "task",
                remote: CharacterPanelVoiceRemote()
            )
        )
        let host = try XCTUnwrap(fixture.hosts.first)
        let mountedSuperview = try XCTUnwrap(host.mediaView.superview)
        XCTAssertTrue(host.mediaView.window is CharacterPanel)

        fixture.coordinator.characterInteractionOverlayDidRequestOpenPanel(
            CharacterInteractionOverlay(frame: .zero)
        )
        XCTAssertTrue(host.mediaView.superview === mountedSuperview)
        XCTAssertTrue(host.mediaView.window is CharacterPanel)

        fixture.session.setCollapsed(true)
        XCTAssertTrue(host.mediaView.superview === mountedSuperview)
        XCTAssertTrue(host.mediaView.window is CharacterPanel)

        fixture.voice.end(reason: .user)
        await fixture.voice.waitForTerminalHostDisposal()
    }

    func testVoiceMediaMountIsOnePointTransparentInertAndBelowInteractionOverlay() throws {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()

        panel.mountVoiceMediaView(mediaView)
        panel.contentView?.layoutSubtreeIfNeeded()

        let contentView = try XCTUnwrap(panel.contentView)
        XCTAssertTrue(mediaView.superview === contentView)
        XCTAssertEqual(mediaView.frame.size, NSSize(width: 1, height: 1))
        XCTAssertEqual(mediaView.alphaValue, 0)
        XCTAssertTrue(mediaView.isAccessibilityHidden())
        XCTAssertLessThan(
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === mediaView }),
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === panel.interactionOverlay })
        )
        XCTAssertTrue(
            contentView.hitTest(NSPoint(x: contentView.bounds.maxX - 0.5, y: 0.5))
                === panel.interactionOverlay
        )

        let constraints = contentView.constraints + mediaView.constraints
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .width
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .height
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .trailing
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .trailing
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .bottom
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .bottom
        })
    }

    func testVoiceMediaMountSurvivesRendererReplacementAndPanelVisibilityChanges() {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.installRendererView(NSView())
        panel.orderOut(nil)
        panel.orderFrontRegardless()

        XCTAssertTrue(mediaView.superview === panel.contentView)
        XCTAssertTrue(panel.contentView?.subviews.contains { $0 === mediaView } == true)
    }

    func testSecondMountReplacesFirstByIdentityAndUnmountIsIdempotent() {
        let panel = makePanel()
        defer { panel.close() }
        let first = NSView()
        let second = NSView()

        panel.mountVoiceMediaView(first)
        panel.mountVoiceMediaView(second)

        XCTAssertNil(first.superview)
        XCTAssertTrue(second.superview === panel.contentView)

        panel.unmountVoiceMediaView(first)
        XCTAssertTrue(second.superview === panel.contentView)
        panel.unmountVoiceMediaView(second)
        panel.unmountVoiceMediaView(second)
        XCTAssertNil(second.superview)
    }

    func testPanelTeardownRemovesMountedMediaView() {
        let panel = makePanel()
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.close()

        XCTAssertNil(mediaView.superview)
    }

    private func makePanel() -> CharacterPanel {
        CharacterPanel(
            frame: NSRect(x: 0, y: 0, width: 120, height: 120),
            rendererView: NSView()
        )
    }

    private func statusMenu(of coordinator: CharacterCoordinator) throws -> NSMenu {
        let statusItem = try XCTUnwrap(
            Mirror(reflecting: coordinator).children.first {
                $0.label == "statusItem"
            }?.value as? NSStatusItem
        )
        return try XCTUnwrap(statusItem.menu)
    }

    private func eventually(
        attempts: Int = 200,
        _ condition: () -> Bool
    ) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Condition did not become true")
    }
}

@MainActor
private final class CharacterPanelCoordinatorFixture {
    let recorder = CharacterPanelVoiceHostRecorder()
    let voice: LiveVoiceCoordinator
    let session: PetSession
    let petPanelController: PetPanelController
    let coordinator: CharacterCoordinator
    private var disposed = false

    var hosts: [CharacterPanelVoiceHost] {
        recorder.hosts
    }

    init() {
        let recorder = recorder
        voice = LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                let host = CharacterPanelVoiceHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: eventHandler
                )
                recorder.hosts.append(host)
                return host
            }
        )
        voice.connectionDidReset(availability: .available)
        session = PetSession(
            serviceFactory: { fatalError("Unused service factory") },
            preferencesStore: CharacterPanelPetPreferencesStore(),
            liveVoice: voice
        )
        let settingsModel = CharacterSettingsModel()
        petPanelController = PetPanelController(
            session: session,
            characterSettings: settingsModel
        )
        coordinator = CharacterCoordinator(
            session: session,
            petPanelController: petPanelController,
            settingsModel: settingsModel,
            preferencesStore: CharacterPanelPreferencesStore(),
            legacyPositionStore: CharacterPanelLegacyPositionStore(),
            bundle: Bundle(for: CharacterPanelTests.self)
        )
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        coordinator.dispose()
        petPanelController.panel.orderOut(nil)
    }
}

@MainActor
private final class CharacterPanelVoiceHostRecorder {
    var hosts: [CharacterPanelVoiceHost] = []
}

private final class CharacterPanelPetPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences = PetPreferences(isCollapsed: false)

    func load() -> PetPreferences {
        preferences
    }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}

private final class CharacterPanelPreferencesStore: CharacterPreferencesStoring {
    func load() -> CharacterPreferences {
        CharacterPreferences()
    }

    func save(_: CharacterPreferences) -> Bool {
        true
    }
}

private final class CharacterPanelLegacyPositionStore: CharacterLegacyPositionStoring {
    func loadOrigin() -> NSPoint? {
        nil
    }

    func clearOrigin() {}
}

private struct CharacterPanelVoiceRemote: LiveVoiceRemoteServing {
    func startRealtime(threadID _: String, offerSDP _: String) async throws {}
    func stopRealtime(threadID _: String) async throws {}
}

@MainActor
private final class CharacterPanelVoiceHost: VoiceMediaHosting {
    let generation: UInt64
    let mediaView = NSView()
    private weak var mount: (any VoiceMediaViewMounting)?
    private let eventHandler: VoiceWebViewHost.EventHandler

    init(
        generation: UInt64,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) {
        self.generation = generation
        self.mount = mount
        self.eventHandler = eventHandler
        mount.mountVoiceMediaView(mediaView)
    }

    func requestOffer() async throws -> String {
        "offer"
    }

    func applyAnswer(_: String) async throws {}
    func setMuted(_: Bool) async throws {}

    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        Task { .success(()) }
    }

    func closeTransport() -> Task<Void, Never> {
        Task {}
    }

    func dispose() {
        mount?.unmountVoiceMediaView(mediaView)
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }
}
