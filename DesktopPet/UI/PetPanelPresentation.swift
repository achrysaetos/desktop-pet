import AppKit

enum PetPanelGeometry {
    static let preferredSize = NSSize(width: 420, height: 640)
    static let visibleInset: CGFloat = 12

    static func frame(origin: NSPoint, visibleFrame: NSRect) -> NSRect {
        let availableWidth = max(visibleFrame.width - visibleInset * 2, 0)
        let availableHeight = max(visibleFrame.height - visibleInset * 2, 0)
        let size = NSSize(
            width: min(preferredSize.width, availableWidth),
            height: min(preferredSize.height, availableHeight)
        )
        let minimumX = visibleFrame.minX + visibleInset
        let minimumY = visibleFrame.minY + visibleInset
        let maximumX = max(minimumX, visibleFrame.maxX - visibleInset - size.width)
        let maximumY = max(minimumY, visibleFrame.maxY - visibleInset - size.height)
        return NSRect(
            origin: NSPoint(
                x: min(max(origin.x, minimumX), maximumX),
                y: min(max(origin.y, minimumY), maximumY)
            ),
            size: size
        )
    }
}

enum PetPanelRegion: Equatable {
    case fixedHeader
    case scrollingForm
    case fixedFooter
}

enum PetPanelLayoutContract {
    static let regions: [PetPanelRegion] = [.fixedHeader, .scrollingForm, .fixedFooter]
}

enum PetPanelSection: Equatable {
    case attention
    case task
    case character
    case activity
}

enum PetPanelAttentionReason: Equatable {
    case pendingRequest
    case missingFolder
    case connectionRecovery
    case rendererRecovery
}

enum PetPanelActivityDetail: Equatable {
    case response
    case tools
    case resumedThread
    case warnings
    case errors
    case diagnostics
}

enum PetPanelReconnectProminence: Equatable {
    case quiet
    case prominent
}

struct PetPanelViewState: Equatable {
    let sections: [PetPanelSection]
    let attentionReasons: [PetPanelAttentionReason]
    let activityDetails: [PetPanelActivityDetail]
    let showsReconnect: Bool
    let reconnectProminence: PetPanelReconnectProminence

    init(
        health: PetHealthState,
        hasPendingRequests: Bool,
        hasSelectedFolder: Bool,
        canRetryCharacter: Bool,
        hasResponse: Bool,
        hasToolActivity: Bool,
        hasResumedThread: Bool,
        hasWarning: Bool,
        hasError: Bool,
        hasDiagnostics: Bool
    ) {
        var attentionReasons: [PetPanelAttentionReason] = []
        if hasPendingRequests { attentionReasons.append(.pendingRequest) }
        if !hasSelectedFolder { attentionReasons.append(.missingFolder) }
        switch health {
        case .offline, .error:
            attentionReasons.append(.connectionRecovery)
        default:
            break
        }
        if canRetryCharacter { attentionReasons.append(.rendererRecovery) }
        self.attentionReasons = attentionReasons

        var sections: [PetPanelSection] = []
        if !attentionReasons.isEmpty { sections.append(.attention) }
        sections.append(contentsOf: [.task, .character, .activity])
        self.sections = sections

        var activityDetails: [PetPanelActivityDetail] = []
        if hasResponse { activityDetails.append(.response) }
        if hasToolActivity { activityDetails.append(.tools) }
        if hasResumedThread { activityDetails.append(.resumedThread) }
        if hasWarning { activityDetails.append(.warnings) }
        if hasError { activityDetails.append(.errors) }
        if hasDiagnostics { activityDetails.append(.diagnostics) }
        self.activityDetails = activityDetails

        showsReconnect = true
        switch health {
        case .offline, .error:
            reconnectProminence = .prominent
        default:
            reconnectProminence = .quiet
        }
    }
}
