import AppKit
import SwiftUI

@MainActor
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetPanelController: NSObject {
    private static let collapsedSize = NSSize(width: 64, height: 64)
    private static let expandedSize = NSSize(width: 376, height: 640)

    private let session: PetSession
    private var panel: PetPanel!

    init(session: PetSession) {
        self.session = session
        super.init()

        let initialSize = session.isCollapsed ? Self.collapsedSize : Self.expandedSize
        panel = PetPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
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
                self?.resize(collapsed: collapsed, animated: true)
            }
        )

        restorePosition(size: initialSize)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowMoved(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
        )
    }

    func show() {
        panel.orderFrontRegardless()
    }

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

    private func resize(collapsed: Bool, animated: Bool) {
        let size = collapsed ? Self.collapsedSize : Self.expandedSize
        guard panel.frame.size != size else { return }
        let oldFrame = panel.frame
        let target = NSRect(
            x: oldFrame.maxX - size.width,
            y: oldFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(target, display: true, animate: animated)
    }

    @objc private func windowMoved(_ notification: Notification) {
        let origin = panel.frame.origin
        session.saveWindowPosition(x: origin.x, y: origin.y)
    }
}
