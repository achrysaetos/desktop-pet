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
    static func size(contentHeight: CGFloat, visibleFrame: NSRect) -> NSSize {
        let usable = visibleFrame.insetBy(
            dx: PetSurfaceMetrics.visibleInset,
            dy: PetSurfaceMetrics.visibleInset
        )
        return NSSize(
            width: min(PetSurfaceMetrics.width, max(usable.width, 0)),
            height: min(
                max(contentHeight, PetSurfaceMetrics.minimumHeight),
                min(PetSurfaceMetrics.maximumHeight, max(usable.height, 0))
            )
        )
    }
}

@MainActor
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetPanelController: NSObject {
    private let session: PetSession
    private(set) var panel: PetPanel!
    private var desiredContentHeight = PetSurfaceMetrics.minimumHeight
    private var anchor: (characterFrame: NSRect, visibleFrame: NSRect)?
    private var hostingController: NSHostingController<PetRootView>!
    private var cancellables: Set<AnyCancellable> = []

    init(
        session: PetSession,
        characterSettings: CharacterSettingsModel
    ) {
        self.session = session
        super.init()

        panel = PetPanel(
            contentRect: NSRect(
                origin: .zero,
                size: NSSize(
                    width: PetSurfaceMetrics.width,
                    height: PetSurfaceMetrics.minimumHeight
                )
            ),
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
        hostingController = NSHostingController(
            rootView: PetRootView(
                session: session,
                characterSettings: characterSettings,
                onCollapseChanged: { [weak self] collapsed in
                    self?.setVisibility(collapsed: collapsed)
                },
                onContentHeightChange: { [weak self] height in
                    self?.updateContentHeight(height)
                }
            )
        )
        panel.contentViewController = hostingController
        observeOutsideDismissal()
    }

    func show() {
        guard !session.isCollapsed else {
            panel.orderOut(nil)
            return
        }
        measureInitialContentIfNeeded()
        refitAndPosition()
        panel.orderFrontRegardless()
    }

    func open(activate: Bool) {
        if session.isCollapsed {
            session.setCollapsed(false)
        }
        measureInitialContentIfNeeded()
        refitAndPosition()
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

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchor = (characterFrame, visibleFrame)
        refitAndPosition()
    }

    var isVisible: Bool { panel.isVisible }

    private func setVisibility(collapsed: Bool) {
        if collapsed {
            panel.orderOut(nil)
        } else {
            measureInitialContentIfNeeded()
            refitAndPosition()
            panel.orderFrontRegardless()
        }
    }

    private func updateContentHeight(_ height: CGFloat) {
        guard height.isFinite, height > 0, desiredContentHeight != height else { return }
        desiredContentHeight = height
        refitAndPosition()
    }

    private func measureInitialContentIfNeeded() {
        guard desiredContentHeight == PetSurfaceMetrics.minimumHeight else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.sizeThatFits(
            in: NSSize(
                width: PetSurfaceMetrics.width,
                height: .greatestFiniteMagnitude
            )
        )
        guard fitting.height.isFinite, fitting.height > 0 else { return }
        desiredContentHeight = fitting.height
    }

    private func refitAndPosition() {
        let fallbackVisibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 324, height: 444)
        let visibleFrame = anchor?.visibleFrame ?? fallbackVisibleFrame
        let size = PetPanelGeometry.size(
            contentHeight: desiredContentHeight,
            visibleFrame: visibleFrame
        )
        guard let anchor else {
            panel.setContentSize(size)
            return
        }
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: size,
            characterFrame: anchor.characterFrame,
            visibleFrame: anchor.visibleFrame
        )
        panel.setFrame(placement.frame, display: panel.isVisible)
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
