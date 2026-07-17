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
    private let preferencesController = PetPreferencesController()
    private lazy var session = PetSession(preferencesController: preferencesController)
    private var windowController: CompanionWindowController?
    private var terminationTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        windowController = CompanionWindowController(
            session: session,
            preferencesController: preferencesController
        )
        windowController?.show()
        Task { await session.connect() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard terminationTask == nil else { return .terminateLater }
        terminationTask = Task { [weak self, weak sender] in
            guard let self else {
                sender?.reply(toApplicationShouldTerminate: true)
                return
            }
            await windowController?.shutdown()
            await session.shutdown()
            sender?.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
