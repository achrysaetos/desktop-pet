import Foundation

struct ConversationDisplayMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
    var finalizedAt: Date?
    var opacity: Double
}

struct ConversationHistoryProjection {
    static let finalizedHoldDuration: TimeInterval = 8
    static let finalizedFadeDuration: TimeInterval = 22
    static let finalizedLifetime: TimeInterval = 30

    private var taskID: String?
    private var responseRevision: UInt64?
    private var responseMessageID: UUID?
    private var statusMessageID: UUID?
    private var trackedTurnID: String?
    private var messages: [ConversationDisplayMessage] = []

    mutating func consume(
        _ state: PetPresentationState,
        responseText: () -> String,
        now: Date
    ) {
        purgeExpired(at: now)

        if taskID != state.taskID {
            taskID = state.taskID
            responseMessageID = nil
            statusMessageID = nil
            trackedTurnID = nil
            messages.removeAll()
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
                    let message = ConversationDisplayMessage(
                        id: UUID(),
                        text: excerpt,
                        createdAt: now,
                        finalizedAt: nil,
                        opacity: 1
                    )
                    responseMessageID = message.id
                    messages.append(message)
                    trimToLimit()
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

    @discardableResult
    mutating func purgeExpired(at now: Date) -> Int {
        let removedIDs = Set(messages.compactMap { message -> UUID? in
            guard let finalizedAt = message.finalizedAt else { return nil }
            return now.timeIntervalSince(finalizedAt) >= Self.finalizedLifetime
                ? message.id
                : nil
        })
        guard !removedIDs.isEmpty else { return 0 }

        messages.removeAll(where: { removedIDs.contains($0.id) })
        if let responseMessageID, removedIDs.contains(responseMessageID) {
            self.responseMessageID = nil
        }
        if let statusMessageID, removedIDs.contains(statusMessageID) {
            self.statusMessageID = nil
        }
        return removedIDs.count
    }

    func visibleMessages(at now: Date) -> [ConversationDisplayMessage] {
        var visible = messages.compactMap { stored -> ConversationDisplayMessage? in
            guard let finalizedAt = stored.finalizedAt else { return stored }
            let age = max(0, now.timeIntervalSince(finalizedAt))
            guard age < Self.finalizedLifetime else { return nil }

            var visible = stored
            if age > Self.finalizedHoldDuration {
                visible.opacity = max(
                    0,
                    1 - (age - Self.finalizedHoldDuration) / Self.finalizedFadeDuration
                )
            }
            return visible
        }
        let sequenceOpacity = [0.28, 0.55, 1.0]
        let offset = sequenceOpacity.count - visible.count
        for index in visible.indices {
            visible[index].opacity *= sequenceOpacity[offset + index]
        }
        return visible
    }

    func nextTransition(after now: Date) -> Date? {
        messages.compactMap { message -> Date? in
            guard let finalizedAt = message.finalizedAt else { return nil }
            let age = max(0, now.timeIntervalSince(finalizedAt))
            if age < Self.finalizedHoldDuration {
                return finalizedAt.addingTimeInterval(Self.finalizedHoldDuration)
            }
            if age < Self.finalizedLifetime {
                return min(
                    now.addingTimeInterval(0.25),
                    finalizedAt.addingTimeInterval(Self.finalizedLifetime)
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
            removeStatusMessage()
            return
        }
        if
            let statusMessageID,
            let index = messages.firstIndex(where: { $0.id == statusMessageID })
        {
            messages[index].text = text
        } else {
            let message = ConversationDisplayMessage(
                id: UUID(),
                text: text,
                createdAt: now,
                finalizedAt: nil,
                opacity: 1
            )
            statusMessageID = message.id
            messages.append(message)
            trimToLimit()
        }
    }

    private mutating func removeStatusMessage() {
        guard let statusMessageID else { return }
        messages.removeAll(where: { $0.id == statusMessageID })
        self.statusMessageID = nil
    }

    private mutating func trimToLimit() {
        if messages.count > 3 {
            let removed = messages.prefix(messages.count - 3).map(\.id)
            messages.removeFirst(messages.count - 3)
            if let responseMessageID, removed.contains(responseMessageID) {
                self.responseMessageID = nil
            }
            if let statusMessageID, removed.contains(statusMessageID) {
                self.statusMessageID = nil
            }
        }
    }
}
