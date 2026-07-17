import AppKit
import SwiftUI

@MainActor
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetPanelController: NSObject {
    static let panelSize = NSSize(width: 376, height: 640)

    private let session: PetSession
    private var panel: PetPanel!

    init(
        session: PetSession,
        characterSettings: CharacterSettingsModel
    ) {
        self.session = session
        super.init()

        panel = PetPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.contentViewController = NSHostingController(
            rootView: PetRootView(
                session: session,
                characterSettings: characterSettings
            ) { [weak self] collapsed in
                self?.setVisibility(collapsed: collapsed)
            }
        )
    }

    func show() {
        guard !session.isCollapsed else {
            panel.orderOut(nil)
            return
        }
        panel.orderFrontRegardless()
    }

    func open(activate: Bool) {
        if session.isCollapsed {
            session.setCollapsed(false)
        }
        if activate {
            NSApplication.shared.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    func presentForPendingRequest() {
        open(activate: false)
    }

    func toggleFromUser() {
        if panel.isVisible {
            session.setCollapsed(true)
            panel.orderOut(nil)
        } else {
            open(activate: true)
        }
    }

    func setFrame(_ frame: NSRect) {
        panel.setFrame(
            NSRect(origin: frame.origin, size: Self.panelSize),
            display: panel.isVisible
        )
    }

    var isVisible: Bool { panel.isVisible }

    private func setVisibility(collapsed: Bool) {
        if collapsed {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }
}
