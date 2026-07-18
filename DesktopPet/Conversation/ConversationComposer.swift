import AppKit
import SwiftUI

enum ConversationComposerKeyAction: Equatable, Sendable {
    case submit
    case cancel

    static func resolve(
        characters: String?,
        modifiers: NSEvent.ModifierFlags
    ) -> ConversationComposerKeyAction? {
        if characters == "\u{1b}" {
            return .cancel
        }
        if characters == "\r", modifiers.contains(.command) {
            return .submit
        }
        return nil
    }
}

enum ConversationComposerAvailability: Equatable, Sendable {
    case enabled(ConversationSurfaceAction)
    case unavailable(String)
}

struct ConversationComposerInputs: Equatable, Sendable {
    var isConnected: Bool
    var hasTask: Bool
    var isSwitchingTask: Bool
    var isSubmitting: Bool
    var isTurnActive: Bool
    var petOwnsTurn: Bool

    var availability: ConversationComposerAvailability {
        guard isConnected else {
            return .unavailable("Connect in Settings to chat.")
        }
        guard hasTask else {
            return .unavailable("Choose a workspace and task in Settings.")
        }
        guard !isSwitchingTask, !isSubmitting else {
            return .unavailable("Desktop Pet is getting ready…")
        }
        if isTurnActive {
            return petOwnsTurn
                ? .enabled(.steer)
                : .unavailable("This task is active elsewhere. Open Activity for details.")
        }
        return .enabled(.send)
    }
}

struct ConversationComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let focusRequest: Int
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false

        let textView = ConversationTextView()
        textView.delegate = context.coordinator
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 7)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.setAccessibilityLabel("Message Desktop Pet")
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ConversationTextView else { return }
        context.coordinator.parent = self
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        if textView.string != text {
            textView.string = text
        }
        context.coordinator.updateHeight(for: textView)

        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ConversationComposerTextView
        var focusRequest = -1

        init(parent: ConversationComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            updateHeight(for: textView)
        }

        func updateHeight(for textView: NSTextView) {
            guard let layoutManager = textView.layoutManager else { return }
            layoutManager.ensureLayout(for: textView.textContainer!)
            let font = textView.font ?? .preferredFont(forTextStyle: .body)
            let lineHeight = layoutManager.defaultLineHeight(for: font)
            let contentHeight = layoutManager.usedRect(for: textView.textContainer!).height + 14
            let resolved = min(max(contentHeight, lineHeight + 14), lineHeight * 4 + 14)
            if abs(parent.height - resolved) > 0.5 {
                parent.height = resolved
            }
        }
    }
}

@MainActor
private final class ConversationTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch ConversationComposerKeyAction.resolve(
            characters: event.charactersIgnoringModifiers,
            modifiers: event.modifierFlags
        ) {
        case .submit:
            onSubmit?()
        case .cancel:
            onCancel?()
        case nil:
            super.keyDown(with: event)
        }
    }
}
