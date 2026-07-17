import SwiftUI

struct PetRootView: View {
    @ObservedObject var session: PetSession
    @ObservedObject var characterSettings: CharacterSettingsModel
    let onCollapseChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            PetPanelHeader(session: session)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if viewState.sections.contains(.attention) {
                        PetAttentionSection(
                            session: session,
                            characterSettings: characterSettings,
                            reasons: viewState.attentionReasons
                        )
                        Divider().padding(.horizontal, 16)
                    }

                    PetTaskSection(session: session)
                    Divider().padding(.horizontal, 16)
                    PetCharacterSection(characterSettings: characterSettings)
                    Divider().padding(.horizontal, 16)
                    PetActivitySection(session: session)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            PetPanelFooter(session: session, viewState: viewState)
        }
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .onChange(of: session.isCollapsed) { _, value in
            onCollapseChanged(value)
        }
    }

    private var viewState: PetPanelViewState {
        PetPanelViewState(
            health: session.healthState,
            hasPendingRequests: !session.pendingRequests.isEmpty,
            hasSelectedFolder: session.selectedFolderPath != nil,
            canRetryCharacter: characterSettings.state.canRetry,
            hasResponse: !session.responseText.isEmpty,
            hasToolActivity: !session.toolActivity.isEmpty,
            hasResumedThread: session.resumedThreadInfo != nil,
            hasWarning: session.connectionInfo?.warning != nil || session.discoveryWarning != nil,
            hasError: session.lastError != nil || session.operationalError != nil,
            hasDiagnostics: session.connectionInfo != nil || session.threadInfo != nil
        )
    }
}
