import Foundation

struct CharacterSpeechEvaluationDeadlines: Equatable, Sendable {
    private(set) var inactivity: TimeInterval?
    private(set) var bubbleExpiry: TimeInterval?

    mutating func update(
        diff: CharacterSnapshotDiff?,
        directive: CharacterSpeechDirective,
        now: TimeInterval
    ) {
        if diff?.selectionChanged == true || diff?.responseReset == true {
            inactivity = nil
        }
        if let append = diff?.responseAppend, !append.isEmpty {
            inactivity = containsBoundary(append)
                ? nil
                : now + CharacterSpeechPolicy.conversationInactivityDelay
        }

        switch directive {
        case let .present(bubble):
            bubbleExpiry = bubble.isPersistent ? nil : now + bubble.dwell
        case .dismiss:
            bubbleExpiry = nil
        case .none:
            break
        }
    }

    mutating func clearInactivity() {
        inactivity = nil
    }

    mutating func clearBubbleExpiry() {
        bubbleExpiry = nil
    }

    mutating func reset() {
        inactivity = nil
        bubbleExpiry = nil
    }

    private func containsBoundary(_ text: String) -> Bool {
        text.contains("\n") || text.contains(where: { ".!?".contains($0) })
    }
}

@MainActor
final class CharacterBehaviorCoordinator {
    var onIntent: ((CharacterIntent) -> Void)?
    var onReaction: ((CharacterReactionRequest) -> Void)?
    var onSpeech: ((CharacterSpeechDirective) -> Void)?

    private let automaticScheduling: Bool
    private let clock: () -> TimeInterval
    private var previousSnapshot: CharacterSourceSnapshot?
    private var latestSnapshot: CharacterSourceSnapshot?
    private var speechState = CharacterSpeechPolicyState.initial
    private var lastIntent: CharacterIntent?
    private var nextReactionSequence: Int64 = 1
    private var rendererFailed = false
    private var deadlines = CharacterSpeechEvaluationDeadlines()
    private var inactivityEvaluation: Task<Void, Never>?
    private var bubbleEvaluation: Task<Void, Never>?

    init(
        automaticScheduling: Bool = true,
        clock: @escaping () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime
        }
    ) {
        self.automaticScheduling = automaticScheduling
        self.clock = clock
    }

    func update(
        snapshot: CharacterSourceSnapshot,
        now: TimeInterval? = nil,
        ambient: CharacterAmbientSpeech? = nil
    ) {
        let moment = now ?? clock()
        let diff = previousSnapshot.map {
            CharacterSourceSnapshot.diff(from: $0, to: snapshot)
        }
        previousSnapshot = snapshot
        latestSnapshot = snapshot

        if diff?.selectionChanged == true {
            cancelScheduledEvaluation()
            deadlines.reset()
        }
        evaluate(snapshot: snapshot, diff: diff, ambient: ambient, now: moment)
    }

    func setRendererFailed(_ failed: Bool, now: TimeInterval? = nil) {
        guard rendererFailed != failed else { return }
        rendererFailed = failed
        guard let latestSnapshot else { return }
        evaluate(
            snapshot: latestSnapshot,
            diff: nil,
            ambient: nil,
            now: now ?? clock()
        )
    }

    func react(_ reaction: CharacterReaction) {
        guard
            !rendererFailed,
            lastIntent?.base.blocksDirectReactions != true
        else { return }
        guard nextReactionSequence <= CharacterProtocolV1.maximumSafeInteger else { return }
        onReaction?(
            CharacterReactionRequest(
                reaction: reaction,
                sequence: nextReactionSequence
            )
        )
        nextReactionSequence += 1
    }

    func shutdown() {
        cancelScheduledEvaluation()
        onIntent = nil
        onReaction = nil
        onSpeech = nil
    }

    private func evaluate(
        snapshot: CharacterSourceSnapshot,
        diff: CharacterSnapshotDiff?,
        ambient: CharacterAmbientSpeech?,
        now: TimeInterval
    ) {
        let behavior = CharacterBehaviorPolicy.evaluate(
            snapshot: snapshot,
            diff: diff,
            rendererFailed: rendererFailed
        )
        if behavior.intent != lastIntent {
            lastIntent = behavior.intent
            onIntent?(behavior.intent)
        }
        if case let .replace(reaction) = behavior.reaction {
            react(reaction)
        }

        let speech = CharacterSpeechPolicy.reduce(
            state: speechState,
            input: CharacterSpeechInput(
                snapshot: snapshot,
                diff: diff,
                ambient: ambient,
                rendererFailed: rendererFailed
            ),
            now: now
        )
        speechState = speech.state
        if speech.directive != .none {
            onSpeech?(speech.directive)
        }
        let previousDeadlines = deadlines
        deadlines.update(diff: diff, directive: speech.directive, now: now)
        rescheduleEvaluations(from: previousDeadlines)
    }

    private func rescheduleEvaluations(
        from previous: CharacterSpeechEvaluationDeadlines
    ) {
        guard automaticScheduling else { return }
        if previous.inactivity != deadlines.inactivity {
            inactivityEvaluation?.cancel()
            inactivityEvaluation = task(for: deadlines.inactivity) { coordinator in
                coordinator.deadlines.clearInactivity()
                coordinator.inactivityEvaluation = nil
            }
        }
        if previous.bubbleExpiry != deadlines.bubbleExpiry {
            bubbleEvaluation?.cancel()
            bubbleEvaluation = task(for: deadlines.bubbleExpiry) { coordinator in
                coordinator.deadlines.clearBubbleExpiry()
                coordinator.bubbleEvaluation = nil
            }
        }
    }

    private func task(
        for deadline: TimeInterval?,
        beforeEvaluation: @escaping @MainActor (CharacterBehaviorCoordinator) -> Void
    ) -> Task<Void, Never>? {
        guard let deadline else { return nil }
        let delay = max(0, deadline - clock())
        return Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            beforeEvaluation(self)
            guard let snapshot = self.latestSnapshot else { return }
            self.evaluate(
                snapshot: snapshot,
                diff: nil,
                ambient: nil,
                now: self.clock()
            )
        }
    }

    private func cancelScheduledEvaluation() {
        inactivityEvaluation?.cancel()
        inactivityEvaluation = nil
        bubbleEvaluation?.cancel()
        bubbleEvaluation = nil
    }
}

private extension CharacterBaseState {
    var blocksDirectReactions: Bool {
        self == .error || self == .waitingForApproval || self == .waitingForInput
    }
}
