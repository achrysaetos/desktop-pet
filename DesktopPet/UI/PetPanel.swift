import AppKit
import SwiftUI

@MainActor
protocol PetPanelWindowing: AnyObject {
    var frame: NSRect { get }
    var isVisible: Bool { get }
    func setFrame(_ frame: NSRect, display: Bool)
    func orderOut(_ sender: Any?)
    func orderFrontRegardless()
    func makeKeyAndOrderFront(_ sender: Any?)
}

@MainActor
final class PetPanel: NSPanel, PetPanelWindowing {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetPanelController: NSObject {
    static let panelSize = PetPanelGeometry.preferredSize

    private let session: PetSession
    private let panel: any PetPanelWindowing
    private let activateApplication: @MainActor () -> Void
    private var proposedOrigin: NSPoint
    private var visibleFrame: NSRect

    init(
        session: PetSession,
        characterSettings: CharacterSettingsModel
    ) {
        let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(
                x: 0,
                y: 0,
                width: PetPanelGeometry.preferredSize.width + PetPanelGeometry.visibleInset * 2,
                height: PetPanelGeometry.preferredSize.height + PetPanelGeometry.visibleInset * 2
            )
        let initialFrame = PetPanelGeometry.frame(origin: visibleFrame.origin, visibleFrame: visibleFrame)
        let panel = PetPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.session = session
        self.panel = panel
        proposedOrigin = initialFrame.origin
        self.visibleFrame = visibleFrame
        activateApplication = {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        super.init()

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
        ensureGeometry()
    }

    init(
        session: PetSession,
        panel: any PetPanelWindowing,
        initialOrigin: NSPoint,
        visibleFrame: NSRect,
        activateApplication: @escaping @MainActor () -> Void
    ) {
        self.session = session
        self.panel = panel
        proposedOrigin = initialOrigin
        self.visibleFrame = visibleFrame
        self.activateApplication = activateApplication
        super.init()
        ensureGeometry()
    }

    func show() {
        ensureGeometry()
        guard !session.isCollapsed else {
            panel.orderOut(nil)
            return
        }
        guard !panel.isVisible else { return }
        panel.orderFrontRegardless()
    }

    func open(activate: Bool) {
        if session.isCollapsed {
            session.setCollapsed(false)
        }
        ensureGeometry()
        if activate {
            activateApplication()
            panel.makeKeyAndOrderFront(nil)
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func presentForPendingRequest() {
        if session.isCollapsed {
            session.setCollapsed(false)
        }
        ensureGeometry()
        guard !panel.isVisible else { return }
        panel.orderFrontRegardless()
    }

    func toggleFromUser() {
        if panel.isVisible {
            session.setCollapsed(true)
            panel.orderOut(nil)
        } else {
            open(activate: true)
        }
    }

    func setFrame(_ frame: NSRect, visibleFrame: NSRect) {
        proposedOrigin = frame.origin
        self.visibleFrame = visibleFrame
        ensureGeometry()
    }

    func screenDidChange(visibleFrame: NSRect) {
        self.visibleFrame = visibleFrame
        ensureGeometry()
    }

    var isVisible: Bool { panel.isVisible }

    private func setVisibility(collapsed: Bool) {
        if collapsed {
            panel.orderOut(nil)
        } else {
            ensureGeometry()
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func ensureGeometry() {
        let frame = PetPanelGeometry.frame(
            origin: proposedOrigin,
            visibleFrame: visibleFrame
        )
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: panel.isVisible)
    }
}
