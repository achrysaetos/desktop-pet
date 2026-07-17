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
                Label(
                    PetHealthDisplay.text(for: session.healthState),
                    systemImage: PetHealthDisplay.icon(for: session.healthState)
                )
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
