import AppKit
import SwiftUI

enum ConversationSurfaceAnimation {
    static let messageTransitionDuration = 0.25
}

struct ConversationMessageAnimationState: Equatable {
    private struct Entry: Equatable {
        let id: UUID
        let opacity: Double
    }

    private let entries: [Entry]

    init(messages: [ConversationDisplayMessage]) {
        entries = messages.map { Entry(id: $0.id, opacity: $0.opacity) }
    }
}

enum ConversationSurfaceMetrics {
    static let maximumReplyHeight: CGFloat = 120
    static let overflowTolerance: CGFloat = 0.5
}

enum ConversationSurfaceSection: Hashable {
    case replies
    case interaction
    case tail
}

enum ConversationSurfaceLayout {
    static func tailDiameters(for side: CharacterConversationSide) -> [CGFloat] {
        switch side {
        case .above:
            [8, 5]
        case .below:
            [5, 8]
        }
    }

    static func sections(
        for side: CharacterConversationSide,
        hasBubbleContent: Bool
    ) -> [ConversationSurfaceSection] {
        switch side {
        case .above:
            [.replies, .interaction] + (hasBubbleContent ? [.tail] : [])
        case .below:
            (hasBubbleContent ? [.tail] : []) + [.interaction, .replies]
        }
    }
}

@MainActor
final class ConversationPanelViewState: ObservableObject {
    @Published var side: CharacterConversationSide = .above
    @Published var focusRequest = 0
    @Published var canFocusComposer = false
}

struct ConversationSurfaceView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var liveVoice: LiveVoiceCoordinator
    @ObservedObject var model: ConversationSurfaceModel
    @ObservedObject var panelState: ConversationPanelViewState

    let onSubmit: (ConversationSurfaceAction) -> Void
    let onStop: () -> Void
    let onCollapse: () -> Void
    let onContentSizeChange: () -> Void
    let onScrollableContentChange: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerHeight = ConversationBubbleMetrics.appKitLineHeight
    @State private var showsVoiceDisclosure = false

    var body: some View {
        VStack(spacing: 7) {
            ForEach(
                ConversationSurfaceLayout.sections(
                    for: panelState.side,
                    hasBubbleContent: hasBubbleContent
                ),
                id: \.self
            ) { section in
                surfaceSection(section)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: PetSurfaceMetrics.width)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.state)
        .animation(
            reduceMotion
                ? nil
                : .linear(duration: ConversationSurfaceAnimation.messageTransitionDuration),
            value: ConversationMessageAnimationState(messages: model.messages)
        )
        .onChange(of: composerHeight) { _, _ in onContentSizeChange() }
        .onChange(of: model.messages) { _, _ in onContentSizeChange() }
        .onChange(of: model.liveStatus) { _, _ in onContentSizeChange() }
        .onChange(of: model.state) { _, _ in onContentSizeChange() }
        .onChange(of: liveVoice.presentation) { _, _ in onContentSizeChange() }
        .alert(
            "Before Live Voice Starts",
            isPresented: $showsVoiceDisclosure
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Continue") {
                session.acceptVoiceDisclosure()
                _ = session.startVoice()
            }
        } message: {
            Text(
                "Desktop Pet keeps live media and captions in memory. Stock Codex 0.145.0 may save SDP, transcripts, and realtime/output payloads in its diagnostic SQLite database. Delegated turns keep their normal Codex persistence. Cancel does not request microphone access."
            )
        }
        .onPreferenceChange(ConversationReplyHeightPreferenceKey.self) { heights in
            let responseIDs = Set(model.messages.map(\.id))
            let hasOverflow = heights.contains { id, height in
                responseIDs.contains(id)
                    && height > ConversationSurfaceMetrics.maximumReplyHeight
                        + ConversationSurfaceMetrics.overflowTolerance
            }
            onScrollableContentChange(hasOverflow)
        }
    }

    @ViewBuilder
    private func surfaceSection(_ section: ConversationSurfaceSection) -> some View {
        switch section {
        case .replies:
            ForEach(model.messages) { message in
                thought(message)
            }

            if model.state != .waiting, let liveStatus = model.liveStatus {
                thought(liveStatus)
            }

        case .interaction:
            if liveVoice.presentation.blocksTyping {
                liveVoiceSurface
            } else {
                if liveVoiceFailureMessage != nil {
                    liveVoiceFailureSurface
                }
                if model.state == .composing {
                    composer
                } else if model.state == .waiting {
                    waiting
                }
            }

        case .tail:
            thoughtTail
        }
    }

    private func thought(_ message: ConversationDisplayMessage) -> some View {
        HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
            ScrollView(.vertical, showsIndicators: false) {
                replyText(message.text)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: ConversationReplyHeightPreferenceKey.self,
                                value: [message.id: proxy.size.height]
                            )
                        }
                    }
                }
                .frame(
                    maxHeight: ConversationSurfaceMetrics.maximumReplyHeight,
                    alignment: .top
                )
                .fixedSize(horizontal: false, vertical: true)
        }
            .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
            .padding(.vertical, ConversationBubbleMetrics.verticalInset)
            .conversationBubble()
            .opacity(message.opacity)
            .accessibilityLabel("Desktop Pet says")
            .accessibilityValue(message.text)
    }

    private func replyText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(ConversationBubbleMetrics.swiftUIFont)
            .foregroundStyle(.primary)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thoughtTail: some View {
        VStack(spacing: 3) {
            ForEach(ConversationSurfaceLayout.tailDiameters(for: panelState.side), id: \.self) { diameter in
                Circle().frame(width: diameter, height: diameter)
            }
        }
        .foregroundStyle(.primary.opacity(0.1))
        .accessibilityHidden(true)
    }

    private var composer: some View {
        Group {
            switch composerAvailability {
            case let .enabled(action):
                HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                    ConversationComposerTextView(
                        text: $session.composerText,
                        height: $composerHeight,
                        focusRequest: panelState.focusRequest,
                        canFocus: panelState.canFocusComposer,
                        onSubmit: { submit(action) },
                        onCancel: onCollapse
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: composerHeight)

                    Button {
                        submit(action)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .resizable()
                            .scaledToFit()
                            .frame(
                                width: ConversationBubbleMetrics.iconSize,
                                height: ConversationBubbleMetrics.iconSize
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedDraft.isEmpty)
                    .accessibilityLabel("Send message")

                    if showsComposerMicrophone {
                        voiceControlButton(microphoneControl)
                    }
                }
                .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
                .padding(.vertical, ConversationBubbleMetrics.verticalInset)
                .conversationBubble()

            case let .unavailable(explanation):
                HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                    Label(explanation, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if showsComposerMicrophone {
                        voiceControlButton(microphoneControl)
                    }
                }
                .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
                .padding(.vertical, ConversationBubbleMetrics.verticalInset)
                .conversationBubble()
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var liveVoiceSurface: some View {
        VStack(alignment: .leading, spacing: ConversationBubbleMetrics.controlSpacing) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: ConversationBubbleMetrics.controlSpacing) {
                    if let caption = liveVoice.presentation.userCaption {
                        captionRow(caption)
                    }
                    if let caption = liveVoice.presentation.assistantCaption {
                        captionRow(caption)
                    }
                    if
                        liveVoice.presentation.userCaption == nil
                            && liveVoice.presentation.assistantCaption == nil
                    {
                        Text(liveVoiceStatus)
                            .font(ConversationBubbleMetrics.swiftUIFont)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: ConversationLiveVoiceCaptionLayout.maximumViewportHeight)
            HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                ForEach(voiceControls, id: \.label) { control in
                    voiceControlButton(control)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
        .padding(.vertical, ConversationBubbleMetrics.verticalInset)
        .conversationBubble()
        .accessibilityElement(children: .contain)
    }

    private var liveVoiceFailureSurface: some View {
        VStack(alignment: .leading, spacing: ConversationBubbleMetrics.controlSpacing) {
            if let failureMessage = liveVoiceFailureMessage {
                ScrollView(.vertical, showsIndicators: true) {
                    Label(failureMessage, systemImage: "exclamationmark.triangle")
                        .font(ConversationBubbleMetrics.swiftUIFont)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("Live Voice error")
                        .accessibilityValue(failureMessage)
                }
                .frame(maxHeight: ConversationLiveVoiceFailureLayout.maximumViewportHeight)
            }
            HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
                ForEach(voiceControls, id: \.label) { control in
                    voiceControlButton(control)
                }
            }
        }
        .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
        .padding(.vertical, ConversationBubbleMetrics.verticalInset)
        .conversationBubble()
        .accessibilityElement(children: .contain)
    }

    private func captionRow(_ caption: LiveVoiceCaption) -> some View {
        let label = ConversationLiveVoicePresentationFormatting.captionLabel(
            for: caption
        )
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(
                ConversationLiveVoicePresentationFormatting.visibleCaptionText(
                    for: caption
                )
            )
                .font(ConversationBubbleMetrics.swiftUIFont)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(
            ConversationLiveVoicePresentationFormatting.captionAccessibilityValue(
                for: caption
            )
        )
    }

    private func voiceControlButton(_ control: ConversationLiveVoiceControl) -> some View {
        Button { perform(control.action) } label: {
            Label(control.label, systemImage: control.systemImage)
                .labelStyle(.iconOnly)
                .frame(
                    width: ConversationBubbleMetrics.iconSize,
                    height: ConversationBubbleMetrics.iconSize
                )
        }
        .buttonStyle(.plain)
        .disabled(!control.isEnabled)
        .help(control.help)
        .accessibilityLabel(control.label)
        .accessibilityHint(control.help)
    }

    private var waiting: some View {
        HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
            Text("Thinking…")
                .font(ConversationBubbleMetrics.swiftUIFont)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onStop) {
                Image(systemName: "stop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: ConversationBubbleMetrics.iconSize,
                        height: ConversationBubbleMetrics.iconSize
                    )
            }
            .buttonStyle(.plain)
            .disabled(!model.isStopEnabled)
            .accessibilityLabel("Stop current turn")
        }
            .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
            .padding(.vertical, ConversationBubbleMetrics.verticalInset)
            .conversationBubble()
            .accessibilityElement(children: .contain)
    }

    private var hasBubbleContent: Bool {
        !model.messages.isEmpty
            || (model.liveStatus != nil && model.state != .waiting)
            || model.state == .composing
            || model.state == .waiting
            || liveVoice.presentation.blocksTyping
    }

    private var composerAvailability: ConversationComposerAvailability {
        ConversationComposerInputs(
            isConnected: session.connectionState == .connected,
            hasTask: session.threadInfo != nil,
            isSwitchingTask: session.isSwitchingThread,
            isSubmitting: session.isSubmittingInput,
            isTurnActive: session.isTurnActive,
            voiceBlocksTyping: liveVoice.presentation.blocksTyping
        ).availability
    }

    private var microphoneControl: ConversationLiveVoiceControl {
        ConversationLiveVoiceControlPolicy.microphone(
            presentation: liveVoice.presentation,
            eligibility: session.voiceStartEligibility
        )
    }

    private var voiceControls: [ConversationLiveVoiceControl] {
        ConversationLiveVoiceControlPolicy.activeControls(
            presentation: liveVoice.presentation,
            eligibility: session.voiceStartEligibility
        )
    }

    private var liveVoiceFailureMessage: String? {
        ConversationLiveVoicePresentationFormatting.failureMessage(
            in: liveVoice.presentation
        )
    }

    private var showsComposerMicrophone: Bool {
        !voiceControls.contains { $0.action == .retry }
    }

    private var liveVoiceStatus: String {
        switch liveVoice.presentation.state {
        case .requestingPermission: "Requesting microphone permission…"
        case .connecting: "Connecting Live Voice…"
        case .stopping: "Stopping Live Voice…"
        case .listening, .speaking, .unavailable, .idle, .failed: "Live Voice"
        }
    }

    private var trimmedDraft: String {
        session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit(_ action: ConversationSurfaceAction) {
        guard !trimmedDraft.isEmpty else { return }
        onSubmit(action)
    }

    private func perform(_ action: ConversationLiveVoiceAction) {
        switch action {
        case .start, .retry:
            if session.needsVoiceDisclosure {
                showsVoiceDisclosure = true
            } else {
                _ = session.startVoice()
            }
        case .mute, .unmute:
            session.toggleVoiceMute()
        case .end:
            session.endVoice()
        }
    }
}

private struct ConversationReplyHeightPreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]

    static func reduce(
        value: inout [UUID: CGFloat],
        nextValue: () -> [UUID: CGFloat]
    ) {
        value.merge(nextValue(), uniquingKeysWith: max)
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
