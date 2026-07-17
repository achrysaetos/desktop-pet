import SwiftUI

struct PetActivitySection: View {
    @ObservedObject var session: PetSession
    let details: [PetPanelActivityDetail]
    @State private var isActivityExpanded = false

    var body: some View {
        PetPanelSectionContainer(title: "Activity", systemImage: "waveform.path.ecg") {
            DisclosureGroup(isExpanded: $isActivityExpanded) {
                Group {
                    if details.isEmpty {
                        Text("No detailed activity for this session.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            if details.contains(.response) {
                                activityBlock("Latest response") {
                                    Text(verbatim: session.responseText)
                                        .font(.body)
                                }
                            }

                            if details.contains(.tools) {
                                activityBlock("Tool activity") {
                                    ForEach(session.toolActivity) { activity in
                                        HStack(alignment: .top, spacing: 7) {
                                            Image(
                                                systemName: activity.isComplete
                                                    ? "checkmark.circle.fill" : "gearshape.2.fill"
                                            )
                                            .foregroundStyle(
                                                activity.isComplete ? .green : .secondary)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(activity.title)
                                                    .font(.caption.weight(.semibold))
                                                if let detail = activity.detail {
                                                    Text(verbatim: detail)
                                                        .font(.caption2.monospaced())
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            if let resumed = session.resumedThreadInfo,
                                details.contains(.resumedThread)
                            {
                                activityBlock("Resumed thread") {
                                    Text(resumeTitle(resumed))
                                        .font(.caption.weight(.semibold))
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

                            if details.contains(.warnings) {
                                activityBlock("Warnings") {
                                    if let warning = session.connectionInfo?.warning {
                                        diagnosticText(warning, color: .orange)
                                    }
                                    if let warning = session.discoveryWarning {
                                        diagnosticText(warning, color: .orange)
                                    }
                                }
                            }

                            if details.contains(.errors) {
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

                            if details.contains(.diagnostics) {
                                activityBlock("Diagnostics") {
                                    diagnostics
                                }
                            }
                        }
                    }
                }
                .padding(.top, 8)
                .textSelection(.enabled)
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

    private var activitySummary: String {
        if session.isSubmittingInput { return "Submitting…" }
        if session.isTurnActive {
            let count = session.toolActivity.filter { !$0.isComplete }.count
            return count == 0
                ? "Task is working"
                : "Task is working • \(count) active tool\(count == 1 ? "" : "s")"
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
    }

    private func diagnosticRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: value)
        }
    }

    private func resumeTitle(_ info: ThreadInfo) -> String {
        if let name = info.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return info.preview.isEmpty ? info.id : info.preview
    }
}
