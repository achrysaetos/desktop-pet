import SwiftUI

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
                    PetFolderPickerButton(session: session)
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
}
