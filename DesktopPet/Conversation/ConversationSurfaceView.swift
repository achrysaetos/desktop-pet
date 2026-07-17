import AppKit
import SwiftUI

struct ConversationConnectedSurfaceLayout: Layout {
    let side: CharacterConversationSide
    let spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let childProposal = ProposedViewSize(width: proposal.width, height: nil)
        let bubbleSize = subviews[0].sizeThatFits(childProposal)
        let connectorSize = subviews[1].sizeThatFits(childProposal)
        return CGSize(
            width: proposal.width ?? max(bubbleSize.width, connectorSize.width),
            height: bubbleSize.height + spacing + connectorSize.height
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 2 else { return }
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        let bubbleSize = subviews[0].sizeThatFits(childProposal)
        let connectorSize = subviews[1].sizeThatFits(childProposal)
        let bubbleY = side == .above
            ? bounds.minY
            : bounds.minY + connectorSize.height + spacing
        let connectorY = side == .above
            ? bounds.minY + bubbleSize.height + spacing
            : bounds.minY

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bubbleY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bubbleSize.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: connectorY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: connectorSize.height)
        )
    }
}

@MainActor
struct ConversationSurfaceView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var model: ConversationSurfaceModel
    @ObservedObject var characterSettings: CharacterSettingsModel
    @ObservedObject var renderSignal: ConversationPanelRenderSignal
    @ObservedObject var presentation: ConversationPanelPresentation

    let onSubmit: () -> Void
    let onStop: () -> Void
    let onCollapse: () -> Void
    let onRefit: () -> Void
    let onComposerLayoutReady: () -> Void
    let onEditorReady: (NSTextView) -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var reduceMotion: Bool {
        systemReducedMotion || characterSettings.state.effectiveReducedMotion
    }

    private var side: CharacterConversationSide { presentation.side }

    var body: some View {
        connectedSurface {
            ZStack(alignment: .topLeading) {
                passiveMessages
                    .opacity(model.surfaceState == .passive ? 1 : 0)
                    .frame(height: model.surfaceState == .passive ? nil : 0)
                    .clipped()
                    .accessibilityHidden(true)

                composer
                    .opacity(model.surfaceState == .composing ? 1 : 0)
                    .frame(height: model.surfaceState == .composing ? nil : 0)
                    .clipped()
                    .allowsHitTesting(model.surfaceState == .composing)
                    .accessibilityHidden(model.surfaceState != .composing)
            }
        }
        .opacity(model.surfaceState == .hidden ? 0 : 1)
        .frame(height: model.surfaceState == .hidden ? 1 : nil)
        .clipped()
        .accessibilityHidden(model.surfaceState != .composing)
        .frame(width: ConversationPanelController.contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: renderSignal.revision) { _, _ in
            if model.surfaceState == .composing {
                onComposerLayoutReady()
            }
        }
    }

    @ViewBuilder
    private func connectedSurface<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        ConversationConnectedSurfaceLayout(side: side, spacing: 3) {
            bubble(content: content)
            connector
        }
    }

    private func bubble<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(.regularMaterial)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private var passiveMessages: some View {
        let messages = side == .above
            ? model.displayMessages
            : Array(model.displayMessages.reversed())
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(messages) { message in
                Text(verbatim: message.text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(lineLimit(for: message))
                    .opacity(renderedOpacity(for: message))
                    .animation(fadeAnimation(for: message), value: message.fadeState)
                    .transition(messageTransition)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            ConversationComposerTextViewRepresentable(
                text: Binding(
                    get: { session.composerText },
                    set: { session.composerText = $0 }
                ),
                onSubmit: onSubmit,
                onCollapse: onCollapse,
                onHeightChange: onRefit,
                onEditorReady: onEditorReady
            )
            .accessibilityLabel("Message Desktop Pet")

            HStack(spacing: 8) {
                if model.eligibleAction == .steer {
                    Button(action: onStop) {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop the current task")
                    .accessibilityLabel("Stop current task")
                }
                Spacer(minLength: 0)
                Text(model.eligibleAction == .steer ? "Steer" : "Send")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(session.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send with Command–Return")
                .accessibilityLabel(model.eligibleAction == .steer ? "Send steering message" : "Send message")
            }
        }
    }

    private var connector: some View {
        VStack(spacing: 2) {
            Circle()
                .fill(Color(nsColor: .secondaryLabelColor).opacity(0.45))
                .frame(width: 6, height: 6)
            Circle()
                .fill(Color(nsColor: .secondaryLabelColor).opacity(0.3))
                .frame(width: 3, height: 3)
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var messageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .opacity
            .combined(with: .scale(scale: 0.98))
            .combined(with: .offset(y: side == .above ? 3 : -3))
    }

    private func lineLimit(for message: ConversationDisplayMessage) -> Int {
        message.id == model.displayMessages.last?.id ? 2 : 1
    }

    private func renderedOpacity(for message: ConversationDisplayMessage) -> Double {
        guard let index = model.displayMessages.firstIndex(where: { $0.id == message.id }) else {
            return 0
        }
        let newestOffset = model.displayMessages.count - 1 - index
        guard newestOffset < ConversationSurfaceModel.sequenceOpacityMultipliers.count else {
            return 0
        }
        let multiplier = ConversationSurfaceModel.sequenceOpacityMultipliers[newestOffset]
        switch message.fadeState {
        case .steady:
            return multiplier
        case let .fading(targetOpacity, _):
            return multiplier * targetOpacity
        }
    }

    private func fadeAnimation(
        for message: ConversationDisplayMessage
    ) -> Animation? {
        guard case let .fading(_, duration) = message.fadeState else { return nil }
        return .linear(duration: duration)
    }
}
