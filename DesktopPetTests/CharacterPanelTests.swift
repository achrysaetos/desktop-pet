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

    func testCoordinatorMediaMountSurvivesActualConversationCollapseAndSettingsClose() async
        throws
    {
        let fixture = CharacterPanelCoordinatorFixture()
        defer { fixture.dispose() }
        XCTAssertTrue(
            fixture.voice.start(
                context: LiveVoiceStartContext(
                    connectionIsReady: true,
                    availability: .available,
                    threadID: "task",
                    isSwitchingThread: false,
                    isSubmittingInput: false,
                    isTurnActive: false
                ),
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
            hostFactory: { generation, mount, _ in
                let host = CharacterPanelVoiceHost(
                    generation: generation,
                    mount: mount
                )
                recorder.hosts.append(host)
                return host
            }
        )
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
    func openRealtime(
        threadID _: String,
        offerSDP _: String
    ) async throws -> any LiveVoiceRemoteSession {
        CharacterPanelVoiceRemoteSession()
    }
}

private struct CharacterPanelVoiceRemoteSession: LiveVoiceRemoteSession {
    func waitUntilStarted() async throws {}
    func admitStop() async throws {}
}

@MainActor
private final class CharacterPanelVoiceHost: VoiceMediaHosting {
    let generation: UInt64
    let mediaView = NSView()
    private weak var mount: (any VoiceMediaViewMounting)?
    private var cleanupTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?

    init(generation: UInt64, mount: any VoiceMediaViewMounting) {
        self.generation = generation
        self.mount = mount
        mount.mountVoiceMediaView(mediaView)
    }

    func requestOffer() async throws -> String {
        try await Task.sleep(for: .seconds(3_600))
        return "unused"
    }

    func applyAnswer(_: String) async throws {}
    func setMuted(_: Bool) async throws {}

    func stopAndDispose()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        if let cleanupTask { return cleanupTask }
        mount?.unmountVoiceMediaView(mediaView)
        let task = Task<Result<Void, VoiceMediaHostError>, Never> {
            .success(())
        }
        cleanupTask = task
        return task
    }
}
