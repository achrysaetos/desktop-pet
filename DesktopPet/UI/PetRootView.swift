import AppKit
import SwiftUI

struct PetRootView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var characterSettings: CharacterSettingsModel
    let onCollapseChanged: (Bool) -> Void

    var body: some View {
        expandedView
            .frame(width: 376, height: 640)
            .onChange(of: session.isCollapsed) { _, value in
                onCollapseChanged(value)
            }
    }

    private var expandedView: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            statusPanel
            Divider().opacity(0.5)
            folderControls
            settingsControls
            characterControls
            Divider().opacity(0.5)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let resumed = session.resumedThreadInfo {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Resumed: \(resumeTitle(resumed))")
                                    .font(.caption.weight(.semibold))
                                Text("Previous conversation is retained by Codex.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 3) {
                                    Text("Last active")
                                    Text(resumed.recencyDate, style: .relative)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                        }

                        if session.selectedFolderPath == nil {
                            ContentUnavailableView(
                                "Choose a folder",
                                systemImage: "folder",
                                description: Text("Desktop Pet keeps one Codex folder and task selected.")
                            )
                            .frame(maxWidth: .infinity, minHeight: 130)
                        } else if session.responseText.isEmpty && session.toolActivity.isEmpty {
                            ContentUnavailableView(
                                "Ready for Codex",
                                systemImage: "sparkles",
                                description: Text("Messages run in the selected folder with your existing Codex configuration.")
                            )
                            .frame(maxWidth: .infinity, minHeight: 130)
                        }

                        if !session.responseText.isEmpty {
                            Text(session.responseText)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                                .id("response-bottom")
                        }

                        ForEach(session.toolActivity) { activity in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: activity.isComplete ? "checkmark.circle.fill" : "gearshape.2.fill")
                                    .foregroundStyle(activity.isComplete ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(activity.title).font(.caption.weight(.semibold))
                                    if let detail = activity.detail {
                                        Text(detail)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                    }
                                }
                            }
                        }

                        ForEach(session.pendingRequests) { request in
                            PendingRequestCard(session: session, request: request)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: session.responseText) {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo("response-bottom", anchor: .bottom)
                    }
                }
            }

            Divider().opacity(0.5)
            composer
        }
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .top, endPoint: .bottom))
                    .frame(width: 36, height: 36)
                    .overlay {
                        Image(systemName: "pawprint.fill")
                            .foregroundStyle(.white)
                    }
                Circle()
                    .fill(statusColor)
                    .frame(width: 13, height: 13)
                    .overlay {
                        Image(systemName: statusIcon)
                            .font(.system(size: 6, weight: .bold))
                            .foregroundStyle(.white)
                    }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Desktop Pet").font(.headline)
                Label(statusText, systemImage: statusIcon)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            Spacer()
            Button {
                session.setCollapsed(true)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(!session.pendingRequests.isEmpty)
            .help(session.pendingRequests.isEmpty ? "Collapse" : "Resolve the pending request first")
            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.borderless)
            .help("Quit Desktop Pet")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusPanel: some View {
        VStack(spacing: 4) {
            statusRow("Codex", session.connectionInfo.map { "v\($0.codexVersion)" } ?? "—")
            statusRow("Model", session.effectiveModel ?? "—")
            statusRow("Sandbox", session.threadInfo?.sandbox ?? "—")
            statusRow("Approval", session.threadInfo?.approvalPolicy ?? "—")
            if let reviewer = session.effectiveReviewer {
                statusRow("Reviewer", reviewer == .user ? "Ask me" : "Auto-review")
            }
            statusRow("cwd", session.threadInfo?.cwd ?? session.selectedFolderPath ?? "—")
            if let home = session.connectionInfo?.codexHome {
                statusRow("CODEX_HOME", home)
            }
            if let warning = session.connectionInfo?.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = session.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(3)
            }
            if let warning = session.discoveryWarning {
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var folderControls: some View {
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

            Button("New Thread") {
                Task { await session.newTask() }
            }
            .disabled(
                session.threadInfo == nil || !session.canChangeSelection
            )
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func recentThreadTitle(_ thread: ThreadSummary) -> String {
        if let name = thread.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let preview = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? thread.id : preview
    }

    private var settingsControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Picker("Model", selection: modelSelection) {
                    Text("Codex Default").tag("")
                    ForEach(session.modelOptions) { option in
                        Text(option.displayName).tag(option.model)
                    }
                }
                .pickerStyle(.menu)

                Picker("Approvals", selection: reviewerSelection) {
                    Text("Codex Default").tag("")
                    Text("Ask me").tag(ApprovalsReviewer.user.rawValue)
                    Text("Auto-review").tag(ApprovalsReviewer.autoReview.rawValue)
                }
                .pickerStyle(.menu)
                .disabled(!session.canOverrideReviewer)
            }
            .disabled(session.threadInfo == nil || session.isSubmittingInput)

            Text("Auto-review: Codex reviews each request and may approve or deny it.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var characterControls: some View {
        GroupBox {
            Grid(horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    Picker("Avatar", selection: avatarSelection) {
                        Text("Female").tag(CharacterAvatar.female)
                        Text("Male").tag(CharacterAvatar.male)
                    }
                    .pickerStyle(.menu)

                    Picker("Size", selection: scaleSelection) {
                        Text("Small").tag(CharacterScale.small)
                        Text("Medium").tag(CharacterScale.medium)
                        Text("Large").tag(CharacterScale.large)
                    }
                    .pickerStyle(.menu)
                }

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
                                ? "Dancing will resume when Reduce Motion is off."
                                : "Alternate the arms and snake dances."
                        )
                }

                GridRow {
                    Button("Reset Position") {
                        characterSettings.resetPosition()
                    }
                    if characterSettings.state.canRetry {
                        Button("Retry Character") {
                            characterSettings.retryCharacter()
                        }
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
        } label: {
            Label("Character", systemImage: "person.crop.circle")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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

    private func statusRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            Text(value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.caption2.monospaced())
    }

    private var composer: some View {
        VStack(spacing: 8) {
            TextEditor(text: $session.composerText)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(height: 58)
                .padding(6)
                .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .disabled(
                    session.connectionState != .connected
                        || session.threadInfo == nil
                        || session.isExternallyActive
                        || session.isSubmittingInput
                )

            HStack {
                Button("Reconnect") { Task { await session.reconnect() } }
                    .disabled(
                        session.connectionState == .connecting
                            || session.isTurnActive
                            || session.isSubmittingInput
                    )
                Spacer()
                if session.canSteer {
                    Button("Stop", role: .destructive) { Task { await session.stop() } }
                    Button("Steer") { Task { await session.steer() } }
                        .keyboardShortcut(.return, modifiers: [.command])
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            session.isSubmittingInput
                                || session.composerText
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .isEmpty
                        )
                } else if session.isExternallyActive {
                    Label("Working", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Send") { Task { await session.send() } }
                        .keyboardShortcut(.return, modifiers: [.command])
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            session.connectionState != .connected
                                || session.threadInfo == nil
                                || session.isSubmittingInput
                                || session.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
            }
            .controlSize(.small)
        }
        .padding(12)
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

    private func resumeTitle(_ info: ThreadInfo) -> String {
        if let name = info.name, !name.isEmpty { return name }
        return info.preview.isEmpty ? info.id : info.preview
    }

    private var statusColor: Color {
        switch session.healthState {
        case .offline, .unknown: .gray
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
        case .needsAttention: "Needs attention"
        case .unknown: "Unknown"
        case let .error(message): "Error: \(message)"
        }
    }

    private var statusIcon: String {
        switch session.healthState {
        case .offline: "wifi.slash"
        case .connecting: "arrow.triangle.2.circlepath"
        case .needsFolder: "folder.badge.questionmark"
        case .ready: "checkmark.circle.fill"
        case .working: "sparkles"
        case .needsApproval: "exclamationmark.shield.fill"
        case .needsInput: "questionmark.bubble.fill"
        case .needsAttention: "exclamationmark.bubble.fill"
        case .unknown: "questionmark.circle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}
