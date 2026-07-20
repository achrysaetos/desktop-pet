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

struct PetPanelContentMeasurement {
    private(set) var reportedHeight: CGFloat?

    mutating func report(_ height: CGFloat) -> Bool {
        guard height.isFinite, height > 0, reportedHeight != height else { return false }
        reportedHeight = height
        return true
    }

    func heightForPresentation(fittingHeight: CGFloat?) -> CGFloat {
        if let reportedHeight { return reportedHeight }
        guard let fittingHeight, fittingHeight.isFinite, fittingHeight > 0 else {
            return PetSurfaceMetrics.minimumHeight
        }
        return fittingHeight
    }
}

enum PetPanelRefitPolicy {
    static func frameToApply(
        contentHeight: CGFloat,
        currentFrame: NSRect,
        characterFrame: NSRect,
        visibleFrame: NSRect
    ) -> NSRect? {
        let size = PetPanelGeometry.size(
            contentHeight: contentHeight,
            visibleFrame: visibleFrame
        )
        let targetFrame = CharacterPlacement.conversationPlacement(
            surfaceSize: size,
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        ).frame
        return targetFrame == currentFrame ? nil : targetFrame
    }
}

@MainActor
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
protocol PetPanelPlacementDelegate: AnyObject {
    func petPanelController(
        _ controller: PetPanelController,
        didUpdateVisibleFrame frame: NSRect?
    )
}

@MainActor
final class PetPanelController: NSObject {
    private let session: PetSession
    weak var placementDelegate: (any PetPanelPlacementDelegate)?
    private(set) var panel: PetPanel!
    private var contentMeasurement = PetPanelContentMeasurement()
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
            hidePanel()
            return
        }
        refitAndPosition(contentHeight: contentHeightForPresentation())
        panel.orderFrontRegardless()
        reportVisibleFrame()
    }

    func open(activate: Bool) {
        if session.isCollapsed {
            session.setCollapsed(false)
        }
        refitAndPosition(contentHeight: contentHeightForPresentation())
        if activate {
            NSApplication.shared.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        reportVisibleFrame()
    }

    func presentForPendingRequest() {
        open(activate: false)
    }

    @discardableResult
    func dismissForConversation() -> Bool {
        guard session.presentationState.pendingAttentionRequests.isEmpty else { return false }
        guard panel.isVisible else { return true }
        session.setCollapsed(true)
        hidePanel()
        return true
    }

    func toggleFromUser() {
        if panel.isVisible {
            session.setCollapsed(true)
            hidePanel()
        } else {
            open(activate: true)
        }
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchor = (characterFrame, visibleFrame)
        refitAndPosition(contentHeight: contentHeightForPresentation())
    }

    var isVisible: Bool { panel.isVisible }

    private func setVisibility(collapsed: Bool) {
        if collapsed {
            hidePanel()
        } else {
            refitAndPosition(contentHeight: contentHeightForPresentation())
            panel.orderFrontRegardless()
            reportVisibleFrame()
        }
    }

    private func updateContentHeight(_ height: CGFloat) {
        guard contentMeasurement.report(height) else { return }
        refitAndPosition(contentHeight: height)
    }

    private func contentHeightForPresentation() -> CGFloat {
        if contentMeasurement.reportedHeight != nil {
            return contentMeasurement.heightForPresentation(fittingHeight: nil)
        }
        let fitting = hostingController.sizeThatFits(
            in: NSSize(
                width: PetSurfaceMetrics.width,
                height: .greatestFiniteMagnitude
            )
        )
        return contentMeasurement.heightForPresentation(fittingHeight: fitting.height)
    }

    private func refitAndPosition(contentHeight: CGFloat) {
        defer { reportVisibleFrame() }
        let fallbackVisibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 324, height: 444)
        let visibleFrame = anchor?.visibleFrame ?? fallbackVisibleFrame
        let size = PetPanelGeometry.size(
            contentHeight: contentHeight,
            visibleFrame: visibleFrame
        )
        guard let anchor else {
            guard panel.contentLayoutRect.size != size else { return }
            panel.setContentSize(size)
            return
        }
        guard let frame = PetPanelRefitPolicy.frameToApply(
            contentHeight: contentHeight,
            currentFrame: panel.frame,
            characterFrame: anchor.characterFrame,
            visibleFrame: anchor.visibleFrame
        ) else { return }
        panel.setFrame(frame, display: panel.isVisible)
    }

    private func hidePanel() {
        panel.orderOut(nil)
        reportVisibleFrame()
    }

    private func reportVisibleFrame() {
        placementDelegate?.petPanelController(
            self,
            didUpdateVisibleFrame: panel.isVisible ? panel.frame : nil
        )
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
        hidePanel()
    }
}
