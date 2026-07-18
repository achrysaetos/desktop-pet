import AppKit
import SwiftUI

@MainActor
final class ConversationPanelViewState: ObservableObject {
    @Published var side: CharacterConversationSide = .above
    @Published var focusRequest = 0
}

struct ConversationSurfaceView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var model: ConversationSurfaceModel
    @ObservedObject var panelState: ConversationPanelViewState

    let onSubmit: (ConversationSurfaceAction) -> Void
    let onStop: () -> Void
    let onCollapse: () -> Void
    let onContentSizeChange: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerHeight: CGFloat = 18

    var body: some View {
        VStack(spacing: 7) {
            if panelState.side == .below, hasBubbleContent {
                thoughtTail
            }

            ForEach(model.messages) { message in
                thought(message)
            }

            if model.state != .waiting, let liveStatus = model.liveStatus {
                thought(liveStatus)
            }

            if model.state == .composing {
                composer
            } else if model.state == .waiting {
                waiting
            }

            if panelState.side == .above, hasBubbleContent {
                thoughtTail
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: 300)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.state)
        .animation(reduceMotion ? nil : .linear(duration: 0.25), value: model.messages)
        .onChange(of: composerHeight) { _, _ in onContentSizeChange() }
        .onChange(of: model.messages) { _, _ in onContentSizeChange() }
        .onChange(of: model.liveStatus) { _, _ in onContentSizeChange() }
        .onChange(of: model.state) { _, _ in onContentSizeChange() }
    }

    private func thought(_ message: ConversationDisplayMessage) -> some View {
        Text(verbatim: message.text)
            .font(.system(size: 13.5, weight: .regular, design: .rounded))
            .foregroundStyle(.primary)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .conversationBubble()
            .opacity(message.opacity)
            .accessibilityLabel("Desktop Pet says: \(message.text)")
    }

    private var thoughtTail: some View {
        VStack(spacing: 3) {
            Circle().frame(width: 8, height: 8)
            Circle().frame(width: 5, height: 5)
        }
        .foregroundStyle(.primary.opacity(0.1))
        .accessibilityHidden(true)
    }

    private var composer: some View {
        Group {
            switch composerAvailability {
            case let .enabled(action):
                ConversationComposerTextView(
                    text: $session.composerText,
                    height: $composerHeight,
                    focusRequest: panelState.focusRequest,
                    onSubmit: { submit(action) },
                    onCancel: onCollapse
                )
                .frame(height: composerHeight)
                .padding(.leading, 13)
                .padding(.trailing, 45)
                .padding(.vertical, 10)
                .conversationBubble()
                .overlay(alignment: .trailing) {
                    Button {
                        submit(action)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 23))
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedDraft.isEmpty)
                    .padding(.trailing, 12)
                    .accessibilityLabel("Send message")
                }

            case let .unavailable(explanation):
                Label(explanation, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .conversationBubble()
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var waiting: some View {
        Text("Thinking…")
            .font(.system(size: 13.5, weight: .regular, design: .rounded))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 13)
            .padding(.trailing, 45)
            .padding(.vertical, 10)
            .conversationBubble()
            .overlay(alignment: .trailing) {
                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 23))
                }
                .buttonStyle(.plain)
                .disabled(!model.isStopEnabled)
                .padding(.trailing, 12)
                .accessibilityLabel("Stop current turn")
            }
            .accessibilityElement(children: .contain)
    }

    private var hasBubbleContent: Bool {
        !model.messages.isEmpty
            || (model.liveStatus != nil && model.state != .waiting)
            || model.state == .composing
            || model.state == .waiting
    }

    private var composerAvailability: ConversationComposerAvailability {
        ConversationComposerInputs(
            isConnected: session.connectionState == .connected,
            hasTask: session.threadInfo != nil,
            isSwitchingTask: session.isSwitchingThread,
            isSubmitting: session.isSubmittingInput,
            isTurnActive: session.isTurnActive
        ).availability
    }

    private var trimmedDraft: String {
        session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit(_ action: ConversationSurfaceAction) {
        guard !trimmedDraft.isEmpty else { return }
        onSubmit(action)
    }
}

private struct ConversationBubbleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                    shape.fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
    }
}

private extension View {
    func conversationBubble() -> some View {
        modifier(ConversationBubbleModifier())
    }
}
