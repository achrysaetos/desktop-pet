import AppKit
import SwiftUI

struct PetFolderPickerButton: View {
    @ObservedObject var session: PetSession

    var body: some View {
        Button("Choose…") { chooseFolder() }
            .disabled(!session.canChangeSelection)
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

struct PetPanelSectionContainer<Content: View>: View {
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

enum PetHealthDisplay {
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
