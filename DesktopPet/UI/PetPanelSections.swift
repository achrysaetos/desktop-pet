import AppKit
import SwiftUI

struct PetPanelHeader: View {
    @ObservedObject var session: PetSession

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pawprint.fill")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("Desktop Pet")
                    .font(.headline)
                Label(PetHealthDisplay.text(for: session.healthState), systemImage: PetHealthDisplay.icon(for: session.healthState))
                    .font(.caption)
                    .foregroundStyle(PetHealthDisplay.color(for: session.healthState))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                session.setCollapsed(true)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(!session.pendingRequests.isEmpty)
            .help(session.pendingRequests.isEmpty ? "Close panel" : "Resolve the pending request first")
            .accessibilityLabel("Close settings panel")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.borderless)
            .help("Quit Desktop Pet")
            .accessibilityLabel("Quit Desktop Pet")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct PetAttentionSection: View {
    @ObservedObject var session: PetSession
    @ObservedObject var characterSettings: CharacterSettingsModel
    let reasons: [PetPanelAttentionReason]

    var body: some View {
        PetPanelSectionContainer(title: "Attention", systemImage: "exclamationmark.circle.fill") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(session.pendingRequests) { request in
                    PendingRequestCard(session: session, request: request)
                }

                if reasons.contains(.missingFolder) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "folder.badge.questionmark")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Choose a workspace folder")
                                .font(.subheadline.weight(.semibold))
                            Text("Desktop Pet needs a folder before it can select or start a task.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Choose…") { chooseFolder() }
                            .disabled(!session.canChangeSelection)
                    }
                }

                if reasons.contains(.connectionRecovery) {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PetHealthDisplay.text(for: session.healthState))
                                .font(.subheadline.weight(.semibold))
                            Text("Use Reconnect in the footer when Codex is ready to reconnect.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: PetHealthDisplay.icon(for: session.healthState))
                            .foregroundStyle(PetHealthDisplay.color(for: session.healthState))
                    }
                }

                if reasons.contains(.rendererRecovery) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Character renderer unavailable")
                                .font(.subheadline.weight(.semibold))
                            Text("Settings and conversation drafts remain available while the character recovers.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Retry Character") {
                            characterSettings.retryCharacter()
                        }
                    }
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.selectFolder(url) }
    }
}

struct PetTaskSection: View {
    @ObservedObject var session: PetSession

    var body: some View {
        PetPanelSectionContainer(title: "Task", systemImage: "checklist") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Workspace")
                        .foregroundStyle(.secondary)
                        .frame(width: 76, alignment: .leading)
                    Text(session.selectedFolderPath ?? "No folder selected")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button("Choose…") { chooseFolder() }
                        .disabled(!session.canChangeSelection)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Thread")
                        .foregroundStyle(.secondary)
                        .frame(width: 76, alignment: .leading)
                    Text(currentThreadTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                    Spacer(minLength: 6)
                    Menu("Recent") {
                        ForEach(session.recentThreads) { thread in
                            Button(recentThreadTitle(thread)) {
                                Task { await session.resumeRecentThread(thread) }
                            }
                        }
                    }
                    .disabled(session.recentThreads.isEmpty || !session.canChangeSelection)
                    Button("New Thread") {
                        Task { await session.newTask() }
                    }
                    .disabled(session.threadInfo == nil || !session.canChangeSelection)
                }

                Picker("Model", selection: modelSelection) {
                    Text("Codex Default").tag("")
                    ForEach(session.modelOptions) { option in
                        Text(option.displayName).tag(option.model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(session.threadInfo == nil || session.isSubmittingInput)

                Picker("Approval reviewer", selection: reviewerSelection) {
                    Text("Codex Default").tag("")
                    Text("Ask me").tag(ApprovalsReviewer.user.rawValue)
                    Text("Auto-review").tag(ApprovalsReviewer.autoReview.rawValue)
                }
                .pickerStyle(.menu)
                .disabled(
                    session.threadInfo == nil
                        || session.isSubmittingInput
                        || !session.canOverrideReviewer
                )

                Text("Auto-review lets Codex approve or deny each request; it is not unconditional approval.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
    }

    private var currentThreadTitle: String {
        guard let thread = session.threadInfo else { return "No thread selected" }
        if let name = thread.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let preview = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? thread.id : preview
    }

    private func recentThreadTitle(_ thread: ThreadSummary) -> String {
        if let name = thread.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let preview = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? thread.id : preview
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { session.pendingOverrides.model ?? "" },
            set: { session.selectModel($0.isEmpty ? nil : $0) }
        )
    }

    private var reviewerSelection: Binding<String> {
        Binding(
            get: { session.pendingOverrides.approvalsReviewer?.rawValue ?? "" },
            set: { session.selectReviewer(ApprovalsReviewer(rawValue: $0)) }
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.selectFolder(url) }
    }
}

struct PetCharacterSection: View {
    @ObservedObject var characterSettings: CharacterSettingsModel

    var body: some View {
        PetPanelSectionContainer(title: "Character", systemImage: "person.crop.circle") {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Avatar", selection: avatarSelection) {
                    Text("Female").tag(CharacterAvatar.female)
                    Text("Male").tag(CharacterAvatar.male)
                }
                .pickerStyle(.segmented)

                Picker("Size", selection: scaleSelection) {
                    Text("Small").tag(CharacterScale.small)
                    Text("Medium").tag(CharacterScale.medium)
                    Text("Large").tag(CharacterScale.large)
                }
                .pickerStyle(.segmented)

                characterSwitch("Click Through", isOn: clickThroughSelection)
                characterSwitch("Pause Animations", isOn: pausedAnimationsSelection)
                characterSwitch("Reduce Motion", isOn: reducedMotionSelection)
                characterSwitch(
                    "Dancing",
                    isOn: dancingSelection,
                    isDisabled: characterSettings.state.effectiveReducedMotion
                )

                if characterSettings.state.isDancingSuppressed {
                    Text("Dancing resumes when Reduce Motion is off.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("Reset Position") {
                    characterSettings.resetPosition()
                }
            }
            .controlSize(.small)
        }
    }

    private func characterSwitch(
        _ title: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(isDisabled)
                .accessibilityLabel(title)
        }
    }

    private var avatarSelection: Binding<CharacterAvatar> {
        Binding(
            get: { characterSettings.state.avatar },
            set: { characterSettings.selectAvatar($0) }
        )
    }

    private var scaleSelection: Binding<CharacterScale> {
        Binding(
            get: { characterSettings.state.scale },
            set: { characterSettings.selectScale($0) }
        )
    }

    private var clickThroughSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.clickThrough },
            set: { characterSettings.setClickThrough($0) }
        )
    }

    private var pausedAnimationsSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.pausedAnimations },
            set: { characterSettings.setPausedAnimations($0) }
        )
    }

    private var reducedMotionSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.forceReducedMotion },
            set: { characterSettings.setReducedMotion($0) }
        )
    }

    private var dancingSelection: Binding<Bool> {
        Binding(
            get: { characterSettings.state.dancing },
            set: { characterSettings.setDancing($0) }
        )
    }
}

struct PetActivitySection: View {
    @ObservedObject var session: PetSession
    @State private var isActivityExpanded = false

    var body: some View {
        PetPanelSectionContainer(title: "Activity", systemImage: "waveform.path.ecg") {
            DisclosureGroup(isExpanded: $isActivityExpanded) {
                if activityDetails.isEmpty {
                    Text("No detailed activity for this session.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        if activityDetails.contains(.response) {
                            activityBlock("Latest response") {
                                Text(verbatim: session.responseText)
                                    .font(.body)
                                    .textSelection(.enabled)
                            }
                        }

                        if activityDetails.contains(.tools) {
                            activityBlock("Tool activity") {
                                ForEach(session.toolActivity) { activity in
                                    HStack(alignment: .top, spacing: 7) {
                                        Image(systemName: activity.isComplete ? "checkmark.circle.fill" : "gearshape.2.fill")
                                            .foregroundStyle(activity.isComplete ? .green : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(activity.title)
                                                .font(.caption.weight(.semibold))
                                            if let detail = activity.detail {
                                                Text(verbatim: detail)
                                                    .font(.caption2.monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if let resumed = session.resumedThreadInfo,
                           activityDetails.contains(.resumedThread)
                        {
                            activityBlock("Resumed thread") {
                                Text(resumeTitle(resumed))
                                    .font(.caption.weight(.semibold))
                                    .textSelection(.enabled)
                                HStack(spacing: 3) {
                                    Text("Last active")
                                    Text(resumed.recencyDate, style: .relative)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                Text("Previous conversation history remains retained by Codex.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if activityDetails.contains(.warnings) {
                            activityBlock("Warnings") {
                                if let warning = session.connectionInfo?.warning {
                                    diagnosticText(warning, color: .orange)
                                }
                                if let warning = session.discoveryWarning {
                                    diagnosticText(warning, color: .orange)
                                }
                            }
                        }

                        if activityDetails.contains(.errors) {
                            activityBlock("Errors") {
                                if let error = session.lastError {
                                    diagnosticText(error, color: .red)
                                }
                                if let error = session.operationalError,
                                   error != session.lastError
                                {
                                    diagnosticText(error, color: .red)
                                }
                            }
                        }

                        if activityDetails.contains(.diagnostics) {
                            activityBlock("Diagnostics") {
                                diagnostics
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            } label: {
                HStack {
                    Text(activitySummary)
                        .font(.subheadline)
                    Spacer()
                    Text(isActivityExpanded ? "Hide details" : "Show details")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("Activity details")
        }
    }

    private var activityDetails: [PetPanelActivityDetail] {
        PetPanelViewState(
            health: session.healthState,
            hasPendingRequests: !session.pendingRequests.isEmpty,
            hasSelectedFolder: session.selectedFolderPath != nil,
            canRetryCharacter: false,
            hasResponse: !session.responseText.isEmpty,
            hasToolActivity: !session.toolActivity.isEmpty,
            hasResumedThread: session.resumedThreadInfo != nil,
            hasWarning: session.connectionInfo?.warning != nil || session.discoveryWarning != nil,
            hasError: session.lastError != nil || session.operationalError != nil,
            hasDiagnostics: session.connectionInfo != nil || session.threadInfo != nil
        ).activityDetails
    }

    private var activitySummary: String {
        if session.isSubmittingInput { return "Submitting…" }
        if session.isTurnActive {
            let count = session.toolActivity.filter { !$0.isComplete }.count
            return count == 0 ? "Task is working" : "Task is working • \(count) active tool\(count == 1 ? "" : "s")"
        }
        if !session.responseText.isEmpty { return "Latest response is available" }
        if !session.toolActivity.isEmpty { return "Recent tool activity is available" }
        return PetHealthDisplay.text(for: session.healthState)
    }

    @ViewBuilder
    private func activityBlock<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func diagnosticText(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.caption2)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diagnostics: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            if let version = session.connectionInfo?.codexVersion {
                diagnosticRow("Codex", "v\(version)")
            }
            if let model = session.effectiveModel {
                diagnosticRow("Model", model)
            }
            if let sandbox = session.threadInfo?.sandbox {
                diagnosticRow("Sandbox", sandbox)
            }
            if let approval = session.threadInfo?.approvalPolicy {
                diagnosticRow("Approval", approval)
            }
            if let reviewer = session.effectiveReviewer {
                diagnosticRow("Reviewer", reviewer == .user ? "Ask me" : "Auto-review")
            }
            if let cwd = session.threadInfo?.cwd ?? session.selectedFolderPath {
                diagnosticRow("cwd", cwd)
            }
            if let home = session.connectionInfo?.codexHome {
                diagnosticRow("CODEX_HOME", home)
            }
        }
        .font(.caption2.monospaced())
        .textSelection(.enabled)
    }

    private func diagnosticRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: value)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private func resumeTitle(_ info: ThreadInfo) -> String {
        if let name = info.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return info.preview.isEmpty ? info.id : info.preview
    }
}

struct PetPanelFooter: View {
    @ObservedObject var session: PetSession
    let viewState: PetPanelViewState

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(PetHealthDisplay.color(for: session.healthState))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(connectionText)
                    .font(.caption.weight(.medium))
                Text(versionText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            reconnectButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var reconnectButton: some View {
        if viewState.reconnectProminence == .prominent {
            Button("Reconnect") { Task { await session.reconnect() } }
                .buttonStyle(.borderedProminent)
                .disabled(reconnectDisabled)
                .accessibilityLabel("Reconnect to Codex")
        } else {
            Button("Reconnect") { Task { await session.reconnect() } }
                .buttonStyle(.bordered)
                .disabled(reconnectDisabled)
                .accessibilityLabel("Reconnect to Codex")
        }
    }

    private var reconnectDisabled: Bool {
        session.connectionState == .connecting
            || session.isTurnActive
            || session.isSubmittingInput
    }

    private var connectionText: String {
        switch session.connectionState {
        case .disconnected: "Codex offline"
        case .connecting: "Connecting to Codex…"
        case .connected: "Codex connected"
        case .failed: "Codex connection failed"
        }
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let codex = session.connectionInfo.map { " • Codex v\($0.codexVersion)" } ?? ""
        return "Desktop Pet \(version) (\(build))\(codex)"
    }
}

private struct PetPanelSectionContainer<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    init(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

private enum PetHealthDisplay {
    static func text(for health: PetHealthState) -> String {
        switch health {
        case .offline: "Offline"
        case .connecting: "Connecting…"
        case .needsFolder: "Choose a folder"
        case .ready: "Ready"
        case .working: "Working"
        case .needsApproval: "Needs approval"
        case .needsInput: "Needs input"
        case .needsAttention: "Needs attention"
        case .unknown: "Status unavailable"
        case let .error(message): "Error: \(message)"
        }
    }

    static func icon(for health: PetHealthState) -> String {
        switch health {
        case .offline: "wifi.slash"
        case .connecting: "arrow.triangle.2.circlepath"
        case .needsFolder: "folder.badge.questionmark"
        case .ready: "checkmark.circle.fill"
        case .working: "sparkles"
        case .needsApproval: "exclamationmark.shield.fill"
        case .needsInput: "questionmark.bubble.fill"
        case .needsAttention: "exclamationmark.bubble.fill"
        case .unknown: "questionmark.circle"
        case .error: "xmark.octagon.fill"
        }
    }

    static func color(for health: PetHealthState) -> Color {
        switch health {
        case .offline, .unknown: .secondary
        case .connecting: .yellow
        case .needsFolder, .needsApproval: .orange
        case .ready: .green
        case .working: .blue
        case .needsInput: .purple
        case .needsAttention, .error: .red
        }
    }
}
