import AppKit
import SwiftUI

enum ConversationBubbleMetrics {
    static let fontSize: CGFloat = 13.5
    static let horizontalInset: CGFloat = 13
    static let verticalInset: CGFloat = 10
    static let controlSpacing: CGFloat = 8
    static let iconSize: CGFloat = 16

    static var swiftUIFont: Font {
        .system(size: fontSize, weight: .regular, design: .rounded)
    }

    static var appKitFont: NSFont {
        let base = NSFont.systemFont(ofSize: fontSize)
        guard
            let descriptor = base.fontDescriptor.withDesign(.rounded),
            let rounded = NSFont(descriptor: descriptor, size: fontSize)
        else {
            return base
        }
        return rounded
    }

    static var appKitLineHeight: CGFloat {
        NSLayoutManager().defaultLineHeight(for: appKitFont)
    }
}

enum ConversationComposerKeyAction: Equatable, Sendable {
    case submit
    case cancel

    static func resolve(
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        hasMarkedText: Bool
    ) -> ConversationComposerKeyAction? {
        guard !hasMarkedText else { return nil }
        if characters == "\u{1b}" {
            return .cancel
        }
        if
            (characters == "\r" || characters == "\u{3}"),
            !modifiers.contains(.shift)
        {
            return .submit
        }
        return nil
    }
}

enum ConversationComposerAvailability: Equatable, Sendable {
    case enabled(ConversationSurfaceAction)
    case unavailable(String)
}

enum ConversationComposerFocusPolicy {
    static func isEligible(
        surfaceState: ConversationSurfaceState,
        panelIsKey: Bool,
        requestedTaskID: String?,
        currentTaskID: String?,
        hasAttention: Bool,
        isDisposed: Bool
    ) -> Bool {
        surfaceState == .composing
            && panelIsKey
            && requestedTaskID != nil
            && requestedTaskID == currentTaskID
            && !hasAttention
            && !isDisposed
    }

    static func shouldFocus(
        focusRequest: Int,
        handledFocusRequest: Int,
        canFocus: Bool,
        windowIsKey: Bool
    ) -> Bool {
        focusRequest != handledFocusRequest && canFocus && windowIsKey
    }
}

enum ConversationComposerHeight {
    static func resolve(text: String, lineHeight: CGFloat) -> CGFloat {
        CGFloat(min(hardLineCount(in: text), 4)) * lineHeight
    }

    private static func hardLineCount(in text: String) -> Int {
        var count = 1
        var previousWasCarriageReturn = false

        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A:
                if !previousWasCarriageReturn {
                    count += 1
                }
                previousWasCarriageReturn = false
            case 0x0D, 0x85, 0x2028, 0x2029:
                count += 1
                previousWasCarriageReturn = scalar.value == 0x0D
            default:
                previousWasCarriageReturn = false
            }

            if count == 4 {
                return count
            }
        }

        return count
    }
}

struct ConversationComposerInputs: Equatable, Sendable {
    var isConnected: Bool
    var hasTask: Bool
    var isSwitchingTask: Bool
    var isSubmitting: Bool
    var isTurnActive: Bool

    var availability: ConversationComposerAvailability {
        guard isConnected else {
            return .unavailable("Desktop Pet is not connected.")
        }
        guard hasTask else {
            return .unavailable("Choose a workspace from the Task menu.")
        }
        guard !isSwitchingTask, !isSubmitting else {
            return .unavailable("Desktop Pet is getting ready…")
        }
        if isTurnActive {
            return .unavailable("This task is active elsewhere.")
        }
        return .enabled(.send)
    }
}

struct ConversationComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let focusRequest: Int
    let canFocus: Bool
    let isEditable: Bool
    let accessibilityLabel: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    init(
        text: Binding<String>,
        height: Binding<CGFloat>,
        focusRequest: Int,
        canFocus: Bool,
        isEditable: Bool = true,
        accessibilityLabel: String = "Message Desktop Pet",
        onSubmit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        _text = text
        _height = height
        self.focusRequest = focusRequest
        self.canFocus = canFocus
        self.isEditable = isEditable
        self.accessibilityLabel = accessibilityLabel
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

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
        textView.font = ConversationBubbleMetrics.appKitFont
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isEditable = isEditable
        textView.isSelectable = isEditable
        textView.setAccessibilityLabel(accessibilityLabel)
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ConversationTextView else { return }
        context.coordinator.parent = self
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.isEditable = isEditable
        textView.isSelectable = isEditable
        textView.setAccessibilityLabel(accessibilityLabel)
        if textView.string != text {
            textView.string = text
        }
        context.coordinator.updateHeight(for: textView)

        let handledFocusRequest = context.coordinator.focusRequest
        context.coordinator.focusRequest = focusRequest
        guard let window = textView.window else { return }
        guard
            ConversationComposerFocusPolicy.shouldFocus(
                focusRequest: focusRequest,
                handledFocusRequest: handledFocusRequest,
                canFocus: canFocus,
                windowIsKey: window.isKeyWindow
            ),
            window.makeFirstResponder(textView)
        else { return }
        textView.setSelectedRange(
            NSRange(location: textView.string.utf16.count, length: 0)
        )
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
            updateHeight(for: textView)
            guard parent.isEditable else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
        }

        func updateHeight(for textView: NSTextView) {
            guard let layoutManager = textView.layoutManager else { return }
            let font = textView.font ?? ConversationBubbleMetrics.appKitFont
            let lineHeight = layoutManager.defaultLineHeight(for: font)
            let resolved = ConversationComposerHeight.resolve(
                text: textView.string,
                lineHeight: lineHeight
            )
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
            modifiers: event.modifierFlags,
            hasMarkedText: hasMarkedText()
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
