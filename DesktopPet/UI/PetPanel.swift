import AppKit
import Combine
import SwiftUI

enum PetPanelDisclosure: Equatable, Sendable {
    case task
    case character
    case activity
}

struct PetPanelViewState: Equatable, Sendable {
    private(set) var expandedSection: PetPanelDisclosure? = nil

    mutating func setExpanded(_ section: PetPanelDisclosure, _ expanded: Bool) {
        if expanded {
            expandedSection = section
        } else if expandedSection == section {
            expandedSection = nil
        }
    }

    func isExpanded(_ section: PetPanelDisclosure) -> Bool {
        expandedSection == section
    }
}

enum PetPanelSummary {
    static func task(folderPath: String?, model: String?) -> String {
        let workspace: String
        if let folderPath, !folderPath.isEmpty {
            let component = URL(fileURLWithPath: folderPath).lastPathComponent
            workspace = component.isEmpty ? folderPath : component
        } else {
            workspace = "No workspace"
        }
        let modelName = model.flatMap { $0.isEmpty ? nil : $0 } ?? "Default"
        return "\(workspace) · \(modelName)"
    }

    static func character(avatar: CharacterAvatar, scale: CharacterScale) -> String {
        "\(avatar.rawValue.capitalized) · \(scale.rawValue.capitalized)"
    }

    static func activity(itemCount: Int, status: String) -> String {
        guard itemCount > 0 else { return status }
        return itemCount == 1 ? "1 item" : "\(itemCount) items"
    }
}

enum PetPanelGeometry {
    static let visibleInset = PetSurfaceMetrics.visibleInset

    static func frame(
        preferredSize: NSSize,
        proposedOrigin: NSPoint,
        visibleFrame: NSRect
    ) -> NSRect {
        let usable = visibleFrame.insetBy(dx: visibleInset, dy: visibleInset)
        let size = NSSize(
            width: min(max(preferredSize.width, 0), max(usable.width, 0)),
            height: min(max(preferredSize.height, 0), max(usable.height, 0))
        )
        let maximumX = max(usable.minX, usable.maxX - size.width)
        let maximumY = max(usable.minY, usable.maxY - size.height)
        let origin = NSPoint(
            x: min(max(proposedOrigin.x, usable.minX), maximumX),
            y: min(max(proposedOrigin.y, usable.minY), maximumY)
        )
        return NSRect(origin: origin, size: size)
    }
}

@MainActor
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetPanelController: NSObject {
    static let panelSize = NSSize(width: 420, height: 640)

    private let session: PetSession
    private(set) var panel: PetPanel!
    private var cancellables: Set<AnyCancellable> = []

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
        observeOutsideDismissal()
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

    func setFrame(_ frame: NSRect, visibleFrame: NSRect) {
        panel.setFrame(
            PetPanelGeometry.frame(
                preferredSize: Self.panelSize,
                proposedOrigin: frame.origin,
                visibleFrame: visibleFrame
            ),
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

    private func observeOutsideDismissal() {
        NotificationCenter.default.publisher(
            for: NSWindow.didResignKeyNotification,
            object: panel
        )
        .sink { [weak self] _ in
            self?.dismissForOutsideInteraction()
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                self?.dismissForOutsideInteraction()
            }
            .store(in: &cancellables)
    }

    private func dismissForOutsideInteraction() {
        guard panel.isVisible else { return }
        guard session.presentationState.pendingAttentionRequests.isEmpty else {
            open(activate: false)
            return
        }
        session.setCollapsed(true)
        panel.orderOut(nil)
    }
}
