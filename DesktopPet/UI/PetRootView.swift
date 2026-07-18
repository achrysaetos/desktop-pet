import AppKit
import SwiftUI

struct PetRootView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var characterSettings: CharacterSettingsModel
    let onCollapseChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var activityExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.55)

            ScrollView {
                VStack(spacing: 12) {
                    if !session.pendingRequests.isEmpty {
                        attentionSection
                    }
                    taskSection
                    characterSection
                    activitySection
                }
                .padding(14)
            }

            Divider().opacity(0.55)
            footer
        }
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    reduceTransparency
                        ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                        : AnyShapeStyle(.ultraThickMaterial)
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.primary.opacity(0.1), lineWidth: 0.5)
        }
        .onChange(of: session.isCollapsed) { _, value in
            onCollapseChanged(value)
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.indigo, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 42, height: 42)
                    .overlay {
                        Image(systemName: "pawprint.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                Circle()
                    .fill(statusColor)
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Desktop Pet")
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                session.setCollapsed(true)
            } label: {
                Image(systemName: "chevron.down")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .disabled(!session.pendingRequests.isEmpty)
            .help(session.pendingRequests.isEmpty ? "Collapse" : "Resolve attention first")
            .accessibilityLabel("Collapse settings")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Quit Desktop Pet")
            .accessibilityLabel("Quit Desktop Pet")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var attentionSection: some View {
        ControlCenterSection(title: "Attention", systemImage: "exclamationmark.bubble.fill") {
            VStack(spacing: 10) {
                ForEach(session.pendingRequests) { request in
                    PendingRequestCard(session: session, request: request)
                }
            }
        }
        .accessibilityLabel("Attention required")
    }

    private var taskSection: some View {
        ControlCenterSection(title: "Task", systemImage: "bubble.left.and.bubble.right") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        chooseFolder()
                    } label: {
                        Label("Folder", systemImage: "folder")
                    }
                    .disabled(!session.canChangeSelection)

                    Menu("Recent") {
                        ForEach(session.recentThreads) { thread in
                            Button(recentThreadTitle(thread)) {
                                Task { await session.resumeRecentThread(thread) }
                            }
                        }
                    }
                    .disabled(session.recentThreads.isEmpty || !session.canChangeSelection)

                    Spacer()

                    Button {
                        Task { await session.newTask() }
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .disabled(session.threadInfo == nil || !session.canChangeSelection)
                }
                .controlSize(.small)

                if let folder = session.selectedFolderPath {
                    Label(folder, systemImage: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                } else {
                    Label("Choose a workspace to begin", systemImage: "arrow.up.left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Model")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Model", selection: modelSelection) {
                            Text("Codex Default").tag("")
                            ForEach(session.modelOptions) { option in
                                Text(option.displayName).tag(option.model)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    GridRow {
                        Text("Approvals")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Approvals", selection: reviewerSelection) {
                            Text("Codex Default").tag("")
                            Text("Ask me").tag(ApprovalsReviewer.user.rawValue)
                            Text("Auto-review").tag(ApprovalsReviewer.autoReview.rawValue)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .disabled(!session.canOverrideReviewer)
                    }
                }
                .disabled(session.threadInfo == nil || session.isSubmittingInput)

                Text("Auto-review lets Codex review each request and approve or deny it.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let resumed = session.resumedThreadInfo {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Resumed: \(resumeTitle(resumed))")
                                .font(.caption.weight(.medium))
                            Text("Previous conversation is retained by Codex.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()

                Toggle("Keep Latest Reply Visible", isOn: latestReplyPersistenceSelection)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Keep the completed reply visible after leaving the conversation.")
            }
        }
    }

    private var characterSection: some View {
        ControlCenterSection(title: "Character", systemImage: "person.crop.circle") {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        Text("Avatar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Avatar", selection: avatarSelection) {
                            Text("Female").tag(CharacterAvatar.female)
                            Text("Male").tag(CharacterAvatar.male)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }

                    GridRow {
                        Text("Size")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Size", selection: scaleSelection) {
                            Text("Small").tag(CharacterScale.small)
                            Text("Medium").tag(CharacterScale.medium)
                            Text("Large").tag(CharacterScale.large)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                }

                Divider()

                Grid(horizontalSpacing: 18, verticalSpacing: 9) {
                    GridRow {
                        Toggle("Click Through", isOn: clickThroughSelection)
                        Toggle("Pause Animations", isOn: pausedAnimationsSelection)
                    }
                    GridRow {
                        Toggle("Reduce Motion", isOn: reducedMotionSelection)
                        Toggle("Dancing", isOn: dancingSelection)
                            .disabled(characterSettings.state.effectiveReducedMotion)
                            .help(
                                characterSettings.state.isDancingSuppressed
                                    ? "Dancing resumes when Reduce Motion is off."
                                    : "Alternate the arms and snake dances."
                            )
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                HStack(spacing: 8) {
                    Button {
                        characterSettings.resetPosition()
                    } label: {
                        Label("Reset Position", systemImage: "scope")
                    }
                    if characterSettings.state.canRetry {
                        Button {
                            characterSettings.retryCharacter()
                        } label: {
                            Label("Retry Character", systemImage: "arrow.clockwise")
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var activitySection: some View {
        DisclosureGroup(isExpanded: $activityExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let resumed = session.resumedThreadInfo {
                    activityRow(
                        icon: "clock",
                        title: "Last active",
                        detail: resumed.recencyDate.formatted(.relative(presentation: .named))
                    )
                }

                if !session.responseText.isEmpty {
                    Text(session.responseText)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                }

                ForEach(session.toolActivity) { activity in
                    activityRow(
                        icon: activity.isComplete ? "checkmark.circle.fill" : "gearshape.2.fill",
                        title: activity.title,
                        detail: activity.detail
                    )
                }

                diagnostics

                if session.responseText.isEmpty,
                   session.toolActivity.isEmpty,
                   session.lastError == nil,
                   session.discoveryWarning == nil
                {
                    Text("Task details and responses appear here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 7) {
                Label("Activity", systemImage: "waveform.path.ecg")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if activityCount > 0 {
                    Text("\(activityCount)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityLabel("Activity")
        .accessibilityHint("Shows full responses, tool activity, and diagnostics")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(connectionLabel)
                .font(.caption)
                .foregroundStyle(statusColor)

            Divider().frame(height: 14)

            Text(session.connectionInfo.map { "Codex v\($0.codexVersion)" } ?? "Codex")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                Task { await session.reconnect() }
            } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(
                session.connectionState == .connecting
                    || session.isTurnActive
                    || session.isSubmittingInput
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 5) {
            diagnosticRow("Model", session.effectiveModel ?? "Codex Default")
            diagnosticRow("Sandbox", session.threadInfo?.sandbox ?? "—")
            diagnosticRow("Approval", session.threadInfo?.approvalPolicy ?? "—")
            if let reviewer = session.effectiveReviewer {
                diagnosticRow("Reviewer", reviewer == .user ? "Ask me" : "Auto-review")
            }
            diagnosticRow(
                "cwd",
                session.threadInfo?.cwd ?? session.selectedFolderPath ?? "—"
            )
            if let home = session.connectionInfo?.codexHome {
                diagnosticRow("Codex Home", home)
            }
            if let warning = session.connectionInfo?.warning {
                notice(warning, color: .orange)
            }
            if let warning = session.discoveryWarning {
                notice(warning, color: .orange)
            }
            if let error = session.lastError {
                notice(error, color: .red)
            }
        }
    }

    private func activityRow(icon: String, title: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func diagnosticRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.caption2.monospaced())
    }

    private func notice(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private var activityCount: Int {
        session.toolActivity.count + (session.responseText.isEmpty ? 0 : 1)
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

    var latestReplyPersistenceSelection: Binding<Bool> {
        Binding(
            get: { session.keepsLatestReplyVisible },
            set: { session.setKeepsLatestReplyVisible($0) }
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

    private func recentThreadTitle(_ thread: ThreadSummary) -> String {
        if let name = thread.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let preview = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? thread.id : preview
    }

    private func resumeTitle(_ info: ThreadInfo) -> String {
        if let name = info.name, !name.isEmpty { return name }
        return info.preview.isEmpty ? info.id : info.preview
    }

    private var connectionLabel: String {
        switch session.connectionState {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .disconnected: "Offline"
        case .failed: "Disconnected"
        }
    }

    private var statusColor: Color {
        switch session.healthState {
        case .offline, .unknown: .secondary
        case .connecting: .yellow
        case .needsFolder, .needsApproval: .orange
        case .ready: .green
        case .working: .blue
        case .needsInput: .purple
        case .needsAttention, .error: .red
        }
    }

    private var statusText: String {
        switch session.healthState {
        case .offline: "Offline"
        case .connecting: "Connecting…"
        case .needsFolder: "Choose a folder"
        case .ready: "Ready"
        case .working: "Working"
        case .needsApproval: "Needs approval"
        case .needsInput: "Needs input"
        case .needsAttention, .error: "Needs attention"
        case .unknown: "Unknown"
        }
    }
}

private struct ControlCenterSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}
