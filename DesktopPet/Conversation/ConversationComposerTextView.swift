import AppKit
import SwiftUI

@MainActor
private final class ConversationComposerEditor: NSTextView {
    var onSubmit: (() -> Void)?
    var onCollapse: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCollapse?()
            return
        }
        if event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
final class ConversationComposerTextView: NSScrollView, NSTextViewDelegate {
    static let maximumVisibleLineCount = 4

    let editor: NSTextView
    var onTextChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onHeightChange: (() -> Void)?

    private let composerEditor: ConversationComposerEditor
    private var measuredHeight: CGFloat = 0

    override init(frame frameRect: NSRect) {
        composerEditor = ConversationComposerEditor(frame: .zero)
        editor = composerEditor
        super.init(frame: frameRect)

        borderType = .noBorder
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true

        composerEditor.delegate = self
        composerEditor.drawsBackground = false
        composerEditor.isRichText = false
        composerEditor.importsGraphics = false
        composerEditor.allowsUndo = true
        composerEditor.isHorizontallyResizable = false
        composerEditor.isVerticallyResizable = true
        composerEditor.minSize = NSSize(width: 0, height: 0)
        composerEditor.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        composerEditor.autoresizingMask = [.width]
        composerEditor.font = .systemFont(ofSize: NSFont.systemFontSize)
        composerEditor.textColor = .labelColor
        composerEditor.insertionPointColor = .controlAccentColor
        composerEditor.textContainerInset = NSSize(width: 2, height: 5)
        composerEditor.textContainer?.widthTracksTextView = true
        composerEditor.textContainer?.heightTracksTextView = false
        composerEditor.textContainer?.lineFragmentPadding = 0
        composerEditor.onSubmit = { [weak self] in self?.onSubmit?() }
        composerEditor.onCollapse = { [weak self] in self?.onCollapse?() }
        documentView = composerEditor
        updateMeasurement(notify: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    var text: String {
        get { composerEditor.string }
        set {
            guard composerEditor.string != newValue else { return }
            composerEditor.string = newValue
            composerEditor.setSelectedRange(NSRange(location: newValue.utf16.count, length: 0))
            updateMeasurement(notify: true)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measuredHeight)
    }

    override func layout() {
        super.layout()
        updateMeasurement(notify: false)
    }

    func textDidChange(_ notification: Notification) {
        updateMeasurement(notify: true)
        onTextChange?(composerEditor.string)
    }

    private func updateMeasurement(notify: Bool) {
        guard
            let font = composerEditor.font,
            let layoutManager = composerEditor.layoutManager,
            let textContainer = composerEditor.textContainer
        else { return }
        let lineHeight = max(layoutManager.defaultLineHeight(for: font), 1)
        let explicitLineCount = max(
            1,
            composerEditor.string.reduce(into: 1) { count, character in
                if character == "\n" { count += 1 }
            }
        )
        let insets = composerEditor.textContainerInset.height * 2
        let editorWidth = max(contentSize.width, 1)
        composerEditor.setFrameSize(
            NSSize(width: editorWidth, height: max(composerEditor.frame.height, lineHeight + insets))
        )
        textContainer.containerSize = NSSize(
            width: editorWidth,
            height: CGFloat.greatestFiniteMagnitude
        )
        let characterRange = NSRange(
            location: 0,
            length: composerEditor.textStorage?.length ?? 0
        )
        layoutManager.ensureGlyphs(forCharacterRange: characterRange)
        layoutManager.ensureLayout(
            forGlyphRange: layoutManager.glyphRange(for: textContainer)
        )
        layoutManager.ensureLayout(for: textContainer)
        let laidOutLineCount = max(
            1,
            Int(ceil(layoutManager.usedRect(for: textContainer).height / lineHeight))
        )
        let lineCount = max(explicitLineCount, laidOutLineCount)
        let visibleLineCount = min(lineCount, Self.maximumVisibleLineCount)
        let nextHeight = ceil(lineHeight * CGFloat(visibleLineCount) + insets)
        hasVerticalScroller = lineCount > Self.maximumVisibleLineCount

        let documentHeight = max(
            nextHeight,
            ceil(lineHeight * CGFloat(lineCount) + insets)
        )
        composerEditor.setFrameSize(
            NSSize(width: max(contentSize.width, 1), height: documentHeight)
        )

        guard abs(nextHeight - measuredHeight) > 0.5 else { return }
        measuredHeight = nextHeight
        invalidateIntrinsicContentSize()
        if notify { onHeightChange?() }
    }
}

@MainActor
struct ConversationComposerTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void
    let onCollapse: () -> Void
    let onHeightChange: () -> Void
    let onEditorReady: (NSTextView) -> Void

    func makeNSView(context: Context) -> ConversationComposerTextView {
        let view = ConversationComposerTextView(frame: .zero)
        configure(view)
        onEditorReady(view.editor)
        return view
    }

    func updateNSView(_ view: ConversationComposerTextView, context: Context) {
        configure(view)
        view.text = text
        onEditorReady(view.editor)
    }

    private func configure(_ view: ConversationComposerTextView) {
        view.onTextChange = { text = $0 }
        view.onSubmit = onSubmit
        view.onCollapse = onCollapse
        view.onHeightChange = onHeightChange
    }
}
