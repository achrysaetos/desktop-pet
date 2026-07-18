import Foundation

struct ConversationDisplayMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
    var finalizedAt: Date?
    var supersededAt: Date? = nil
    var opacity: Double
}

struct ConversationHistoryProjection {
    static let finalizedHoldDuration: TimeInterval = 8
    static let finalizedFadeDuration: TimeInterval = 22
    static let finalizedLifetime: TimeInterval = 30

    private var taskID: String?
    private var responseRevision: UInt64?
    private var responseMessageID: UUID?
    private var trackedTurnID: String?
    private var messages: [ConversationDisplayMessage] = []
    private(set) var liveStatus: ConversationDisplayMessage?

    mutating func consume(
        _ state: PetPresentationState,
        responseText: () -> String,
        now: Date
    ) {
        if taskID != state.taskID {
            taskID = state.taskID
            responseMessageID = nil
            trackedTurnID = nil
            messages.removeAll()
            liveStatus = nil
        }

        let isTerminal = !state.petOwnsTurn
            && state.turnStatus != nil
        let isTrackedTurnTerminal = isTerminal && trackedTurnID != nil
        var materializedNonemptyResponse = false

        if state.petOwnsTurn, let turnID = state.turnID {
            trackedTurnID = turnID
        }

        if responseRevision != state.responseRevision {
            responseRevision = state.responseRevision
            let response = responseText()
            if response.isEmpty {
                responseMessageID = nil
            } else {
                materializedNonemptyResponse = true
                let excerpt = ConversationExcerptPolicy.excerpt(from: response)
                    ?? "Reply ready — open Activity."
                if
                    let responseMessageID,
                    let index = messages.firstIndex(where: { $0.id == responseMessageID })
                {
                    messages[index].text = excerpt
                } else {
                    if let index = messages.indices.last,
                       messages[index].supersededAt == nil
                    {
                        messages[index].supersededAt = now
                    }
                    let message = ConversationDisplayMessage(
                        id: UUID(),
                        text: excerpt,
                        createdAt: now,
                        finalizedAt: nil,
                        supersededAt: nil,
                        opacity: 1
                    )
                    responseMessageID = message.id
                    messages.append(message)
                    trimToResponseLimit()
                }
            }
        }

        if isTrackedTurnTerminal || (isTerminal && materializedNonemptyResponse) {
            if
                let responseMessageID,
                let index = messages.firstIndex(where: { $0.id == responseMessageID }),
                messages[index].finalizedAt == nil
            {
                messages[index].finalizedAt = now
            }
            trackedTurnID = nil
            responseMessageID = nil
        }

        updateStatus(for: state, now: now)
    }

    mutating func visibleMessages(at now: Date) -> [ConversationDisplayMessage] {
        purgeExpiredResponses(at: now)
        return messages.compactMap { stored -> ConversationDisplayMessage? in
            guard let supersededAt = stored.supersededAt else { return stored }
            let age = max(0, now.timeIntervalSince(supersededAt))

            var visible = stored
            visible.opacity = 0.55
            if age > Self.finalizedHoldDuration {
                visible.opacity *= max(
                    0,
                    1 - (age - Self.finalizedHoldDuration) / Self.finalizedFadeDuration
                )
            }
            return visible
        }
    }

    mutating func nextTransition(after now: Date) -> Date? {
        purgeExpiredResponses(at: now)
        return messages.compactMap { message -> Date? in
            guard let supersededAt = message.supersededAt else { return nil }
            let age = max(0, now.timeIntervalSince(supersededAt))
            if age < Self.finalizedHoldDuration {
                return supersededAt.addingTimeInterval(Self.finalizedHoldDuration)
            }
            if age < Self.finalizedLifetime {
                return min(
                    now.addingTimeInterval(0.25),
                    supersededAt.addingTimeInterval(Self.finalizedLifetime)
                )
            }
            return nil
        }.min()
    }

    private mutating func updateStatus(for state: PetPresentationState, now: Date) {
        let text: String?
        switch state.health {
        case .connecting:
            text = "Connecting…"
        case .working where responseMessageID == nil:
            text = state.activeToolCount > 0 ? "Working…" : "Thinking…"
        case .needsApproval:
            text = "Approval needed — open Settings."
        case .needsInput:
            text = "Input needed — open Settings."
        case .needsAttention, .error:
            text = "Attention needed — open Activity."
        case .offline, .needsFolder, .ready, .working, .unknown:
            text = nil
        }

        guard let text else {
            liveStatus = nil
            return
        }
        if liveStatus != nil {
            liveStatus?.text = text
        } else {
            liveStatus = ConversationDisplayMessage(
                id: UUID(),
                text: text,
                createdAt: now,
                finalizedAt: nil,
                supersededAt: nil,
                opacity: 1
            )
        }
    }

    private mutating func trimToResponseLimit() {
        if messages.count > 2 {
            messages.removeFirst(messages.count - 2)
        }
    }

    private mutating func purgeExpiredResponses(at now: Date) {
        messages.removeAll { message in
            guard let supersededAt = message.supersededAt else { return false }
            return now.timeIntervalSince(supersededAt) >= Self.finalizedLifetime
        }
    }
}
