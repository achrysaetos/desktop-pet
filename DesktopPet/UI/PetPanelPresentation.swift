import AppKit

enum PetPanelGeometry {
    static let preferredSize = NSSize(width: 420, height: 640)
    static let visibleInset: CGFloat = 12

    static func frame(origin: NSPoint, visibleFrame: NSRect) -> NSRect {
        let visibleFrame = visibleFrame.standardized
        let horizontal = axis(
            proposedOrigin: origin.x,
            visibleMinimum: visibleFrame.minX,
            visibleLength: visibleFrame.width,
            preferredLength: preferredSize.width
        )
        let vertical = axis(
            proposedOrigin: origin.y,
            visibleMinimum: visibleFrame.minY,
            visibleLength: visibleFrame.height,
            preferredLength: preferredSize.height
        )
        return NSRect(
            x: horizontal.origin,
            y: vertical.origin,
            width: horizontal.length,
            height: vertical.length
        )
    }

    private static func axis(
        proposedOrigin: CGFloat,
        visibleMinimum: CGFloat,
        visibleLength: CGFloat,
        preferredLength: CGFloat
    ) -> (origin: CGFloat, length: CGFloat) {
        guard visibleLength >= visibleInset * 2 else {
            return (visibleMinimum + visibleLength / 2, 0)
        }

        let length = min(preferredLength, visibleLength - visibleInset * 2)
        let minimum = visibleMinimum + visibleInset
        let maximum = visibleMinimum + visibleLength - visibleInset - length
        let finiteOrigin = proposedOrigin.isFinite ? proposedOrigin : minimum
        return (min(max(finiteOrigin, minimum), maximum), length)
    }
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
    let reconnectProminence: PetPanelReconnectProminence

    init(
        connectionState: PetConnectionState,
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

        switch connectionState {
        case .disconnected, .failed:
            reconnectProminence = .prominent
        case .connecting, .connected:
            reconnectProminence = .quiet
        }
    }
}
