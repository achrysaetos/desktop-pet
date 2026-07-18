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
    @State private var composerHeight: CGFloat = 38

    var body: some View {
        VStack(spacing: 7) {
            if panelState.side == .below, !model.messages.isEmpty {
                thoughtTail
            }

            ForEach(model.messages) { message in
                thought(message)
            }

            if model.state == .composing {
                composer
            }

            if panelState.side == .above, !model.messages.isEmpty {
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
            .background {
                bubbleBackground(cornerRadius: 14)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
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
        VStack(alignment: .leading, spacing: 8) {
            switch composerAvailability {
            case let .enabled(action):
                HStack(alignment: .bottom, spacing: 7) {
                    ConversationComposerTextView(
                        text: $session.composerText,
                        height: $composerHeight,
                        focusRequest: panelState.focusRequest,
                        onSubmit: { submit(action) },
                        onCancel: onCollapse
                    )
                    .frame(height: composerHeight)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))

                    Button {
                        submit(action)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 23))
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedDraft.isEmpty)
                    .accessibilityLabel(action == .steer ? "Steer turn" : "Send message")
                }

                HStack(spacing: 8) {
                    Text(action == .steer ? "⌘↩ Steer" : "⌘↩ Send")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    if action == .steer {
                        Button("Stop", systemImage: "stop.fill", action: onStop)
                            .labelStyle(.titleAndIcon)
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Stop current turn")
                    }
                }

            case let .unavailable(explanation):
                Label(explanation, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background {
            bubbleBackground(cornerRadius: 16)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.primary.opacity(0.1), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.09), radius: 12, y: 5)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func bubbleBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }

    private var composerAvailability: ConversationComposerAvailability {
        ConversationComposerInputs(
            isConnected: session.connectionState == .connected,
            hasTask: session.threadInfo != nil,
            isSwitchingTask: session.isSwitchingThread,
            isSubmitting: session.isSubmittingInput,
            isTurnActive: session.isTurnActive,
            petOwnsTurn: session.petOwnedTurnID != nil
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
