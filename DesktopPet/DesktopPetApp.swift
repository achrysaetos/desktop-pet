import AppKit
import SwiftUI

@main
struct DesktopPetApp: App {
    @NSApplicationDelegateAdaptor(DesktopPetAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

@MainActor
final class DesktopPetAppDelegate: NSObject, NSApplicationDelegate {
    private let session = PetSession()
    private var characterCoordinator: CharacterCoordinator?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let attentionPanelController = AttentionPanelController(session: session)
        characterCoordinator = CharacterCoordinator(
            session: session,
            attentionPanelController: attentionPanelController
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
