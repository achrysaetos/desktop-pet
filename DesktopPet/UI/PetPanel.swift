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

    init(session: PetSession) {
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
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.contentViewController = NSHostingController(
            rootView: PetRootView(session: session) { [weak self] collapsed in
                self?.setVisibility(collapsed: collapsed)
            }
        )

        restorePosition(size: Self.panelSize)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowMoved(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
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

    private func restorePosition(size: NSSize) {
        if let saved = session.savedWindowPosition {
            panel.setFrameOrigin(NSPoint(x: saved.x, y: saved.y))
            return
        }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        panel.setFrameOrigin(
            NSPoint(
                x: visible.maxX - size.width - 24,
                y: visible.maxY - size.height - 48
            )
        )
    }

    private func setVisibility(collapsed: Bool) {
        if collapsed {
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    @objc private func windowMoved(_ notification: Notification) {
        let origin = panel.frame.origin
        session.saveWindowPosition(x: origin.x, y: origin.y)
    }
}
