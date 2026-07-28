import AppKit

enum CharacterInteractionGeometry {
    static let widthRatio: CGFloat = 1.0 / 3.0

    static func normalizedPointer(
        _ screenPoint: NSPoint?,
        in rendererFrame: NSRect
    ) -> NSPoint? {
        screenPoint.flatMap {
            CharacterPointerNormalization.normalized($0, in: rendererFrame)
        }
    }

    static func interactionFrame(for rendererFrame: NSRect) -> NSRect {
        let width = rendererFrame.width * widthRatio
        return NSRect(
            x: rendererFrame.midX - width / 2,
            y: rendererFrame.minY,
            width: width,
            height: rendererFrame.height
        )
    }
}

@MainActor
final class CharacterPanel: NSPanel {
    let interactionOverlay: CharacterInteractionOverlay
    private(set) var rendererView: NSView
    private var rendererConstraints: [NSLayoutConstraint] = []

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect, rendererView: NSView) {
        interactionOverlay = CharacterInteractionOverlay(frame: .zero)
        self.rendererView = rendererView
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
        rendererConstraints = [
            rendererView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rendererView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rendererView.topAnchor.constraint(equalTo: container.topAnchor),
            rendererView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(rendererConstraints + [
            interactionOverlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            interactionOverlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            interactionOverlay.topAnchor.constraint(equalTo: container.topAnchor),
            interactionOverlay.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container
    }

    func installRendererView(_ replacement: NSView) {
        guard replacement !== rendererView, let container = contentView else { return }
        NSLayoutConstraint.deactivate(rendererConstraints)
        rendererView.removeFromSuperview()
        rendererView = replacement
        replacement.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(replacement, positioned: .below, relativeTo: interactionOverlay)
        rendererConstraints = [
            replacement.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            replacement.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            replacement.topAnchor.constraint(equalTo: container.topAnchor),
            replacement.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(rendererConstraints)
    }
}

@MainActor
final class CharacterNativeFallbackView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Desktop Pet character unavailable")

        let imageView = NSImageView()
        imageView.image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "Desktop Pet"
        )
        imageView.contentTintColor = .secondaryLabelColor
        imageView.imageScaling = .scaleProportionallyUpOrDown

        let title = NSTextField(labelWithString: "Desktop Pet")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center

        let detail = NSTextField(labelWithString: "Character unavailable")
        detail.font = .systemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        for subview in [imageView, title, detail] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -25),
            imageView.widthAnchor.constraint(equalToConstant: 52),
            imageView.heightAnchor.constraint(equalToConstant: 52),
            title.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 10),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            detail.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}
