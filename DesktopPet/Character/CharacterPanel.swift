import AppKit

@MainActor
final class CharacterPanel: NSPanel {
    let interactionOverlay: CharacterInteractionOverlay

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect, rendererView: NSView) {
        interactionOverlay = CharacterInteractionOverlay(frame: .zero)
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        rendererView.translatesAutoresizingMaskIntoConstraints = false
        interactionOverlay.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rendererView)
        container.addSubview(interactionOverlay)
        NSLayoutConstraint.activate([
            rendererView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rendererView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rendererView.topAnchor.constraint(equalTo: container.topAnchor),
            rendererView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            interactionOverlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            interactionOverlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            interactionOverlay.topAnchor.constraint(equalTo: container.topAnchor),
            interactionOverlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container
    }
}
