import AppKit
import SwiftUI

@main
struct DesktopPetApp: App {
    @NSApplicationDelegateAdaptor(DesktopPetAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class DesktopPetAppDelegate: NSObject, NSApplicationDelegate {
    private let session = PetSession()
    private let characterSettings = CharacterSettingsModel()
    private var panelController: PetPanelController?
    private var characterCoordinator: CharacterCoordinator?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let panelController = PetPanelController(
            session: session,
            characterSettings: characterSettings
        )
        self.panelController = panelController
        panelController.show()
        characterCoordinator = CharacterCoordinator(
            session: session,
            petPanelController: panelController,
            settingsModel: characterSettings
        )
        Task { await session.connect() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        characterCoordinator?.dispose()
        characterCoordinator = nil
        Task {
            await session.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
