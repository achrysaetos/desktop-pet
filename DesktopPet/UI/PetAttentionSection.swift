import SwiftUI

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
                        PetFolderPickerButton(session: session)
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
}
