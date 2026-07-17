import Combine
import Foundation

@MainActor
protocol ConversationScheduledCancellation: AnyObject {
    func cancel()
}

@MainActor
protocol ConversationScheduling: AnyObject {
    var now: Date { get }

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation
}

@MainActor
final class ConversationTaskScheduler: ConversationScheduling {
    var now: Date { Date() }

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation {
        let delay = max(0, deadline.timeIntervalSinceNow)
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return ConversationTaskCancellation(task: task)
    }
}

@MainActor
private final class ConversationTaskCancellation: ConversationScheduledCancellation {
    private let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

enum ConversationSurfaceState: Equatable {
    case hidden
    case passive
    case composing
}

enum ConversationSurfaceAction: Equatable {
    case send
    case steer
}

struct ConversationDisplayMessage: Identifiable, Equatable {
    enum Kind: Equatable {
        case response
        case status
    }

    enum FadeState: Equatable {
        case steady
        case fading(targetOpacity: Double, duration: TimeInterval)
    }

    let id: UUID
    var text: String
    let kind: Kind
    var finalizedAt: Date?
    var fadeState: FadeState = .steady
}

@MainActor
final class ConversationSurfaceModel: ObservableObject {
    static let streamProjectionInterval: TimeInterval = 0.25
    static let fullOpacityDuration: TimeInterval = 8
    static let fadeDuration: TimeInterval = 22
    static let removalAge: TimeInterval = 30
    static let maximumMessageCount = 3
    static let sequenceOpacityMultipliers = [1.0, 0.55, 0.28]

    @Published private(set) var surfaceState: ConversationSurfaceState = .hidden
    @Published private(set) var displayMessages: [ConversationDisplayMessage] = []
    @Published private(set) var eligibleAction: ConversationSurfaceAction?
    private(set) var attentionRevision: UInt64 = 0

    private let scheduler: any ConversationScheduling
    private var cancellables: Set<AnyCancellable> = []
    private var latestPresentation: PetPresentationState
    private var latestIsSubmittingInput: Bool
    private var lastNonNilTaskID: String?
    private var trackedTurnID: String?
    private var trackedTurnSawResponseActivity = false
    private var activeResponseID: UUID?
    private var activeResponseTurnID: String?
    private var lastStreamProjectionAt: Date?
    private var pendingStreamText: String?
    private var pendingStreamDeadline: Date?
    private var scheduledWake: (any ConversationScheduledCancellation)?
    private var scheduledWakeDeadline: Date?
    private var wakeGeneration: UInt64 = 0
    private var disposed = false

    init(
        session: PetSession,
        scheduler: any ConversationScheduling = ConversationTaskScheduler()
    ) {
        self.scheduler = scheduler
        latestPresentation = session.presentationState
        latestIsSubmittingInput = session.isSubmittingInput
        lastNonNilTaskID = session.presentationState.taskID
        trackedTurnID = session.presentationState.turnID
        eligibleAction = Self.action(
            for: session.presentationState,
            isSubmittingInput: session.isSubmittingInput
        )

        session.$presentationState
            .combineLatest(session.$isSubmittingInput)
            .dropFirst()
            .sink { [weak self, weak session] presentation, isSubmittingInput in
                guard let self, let session, !self.disposed else { return }
                let responseText = presentation.responseRevision
                    == self.latestPresentation.responseRevision
                    ? nil
                    : session.responseText
                self.update(
                    presentation: presentation,
                    isSubmittingInput: isSubmittingInput,
                    responseText: responseText
                )
            }
            .store(in: &cancellables)
    }

    init(
        initialPresentation: PetPresentationState,
        isSubmittingInput: Bool,
        scheduler: any ConversationScheduling
    ) {
        self.scheduler = scheduler
        latestPresentation = initialPresentation
        latestIsSubmittingInput = isSubmittingInput
        lastNonNilTaskID = initialPresentation.taskID
        trackedTurnID = initialPresentation.turnID
        eligibleAction = Self.action(
            for: initialPresentation,
            isSubmittingInput: isSubmittingInput
        )
    }

    func activate() {
        guard !disposed else { return }
        if eligibleAction != nil {
            surfaceState = .composing
            return
        }
        if let status = Self.statusText(
            for: latestPresentation,
            isSubmittingInput: latestIsSubmittingInput
        ) {
            upsertStatus(status)
        }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
        rescheduleWake()
    }

    func collapse() {
        guard !disposed else { return }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
    }

    func beginSubmission() {
        guard !disposed, eligibleAction != nil else { return }
        upsertStatus("Thinking…")
        surfaceState = .passive
        rescheduleWake()
    }

    func update(
        presentation: PetPresentationState,
        isSubmittingInput: Bool,
        responseText: String? = nil
    ) {
        guard !disposed else { return }
        let previous = latestPresentation
        let taskWasReplaced = presentation.taskID != nil
            && lastNonNilTaskID != nil
            && presentation.taskID != lastNonNilTaskID
        if let taskID = presentation.taskID {
            lastNonNilTaskID = taskID
        }

        latestPresentation = presentation
        latestIsSubmittingInput = isSubmittingInput
        eligibleAction = Self.action(
            for: presentation,
            isSubmittingInput: isSubmittingInput
        )
        if Self.hasAttention(presentation), !Self.hasAttention(previous) {
            attentionRevision &+= 1
        }

        if taskWasReplaced {
            clearForTaskReplacement(with: presentation)
            return
        }

        updateTrackedTurn(from: previous, to: presentation)

        if let status = Self.statusText(
            for: presentation,
            isSubmittingInput: isSubmittingInput
        ) {
            upsertStatus(status)
        } else {
            removeStatus()
        }

        if presentation.responseRevision != previous.responseRevision {
            trackedTurnSawResponseActivity = true
            projectResponseRevision(responseText ?? "")
        }

        finalizeTrackedTurnIfNeeded(previous: previous, current: presentation)

        if Self.hasAttention(presentation), surfaceState == .composing {
            surfaceState = .passive
        }
        reconcileSurfaceState()
        rescheduleWake()
    }

    func opacity(for message: ConversationDisplayMessage) -> Double {
        guard let index = displayMessages.firstIndex(where: { $0.id == message.id }) else {
            return 0
        }
        let newestOffset = displayMessages.count - 1 - index
        guard newestOffset < Self.sequenceOpacityMultipliers.count else { return 0 }
        let sequenceOpacity = Self.sequenceOpacityMultipliers[newestOffset]
        guard let finalizedAt = message.finalizedAt else { return sequenceOpacity }
        let age = max(0, scheduler.now.timeIntervalSince(finalizedAt))
        if age <= Self.fullOpacityDuration { return sequenceOpacity }
        if age >= Self.removalAge { return 0 }
        let fadeProgress = (age - Self.fullOpacityDuration) / Self.fadeDuration
        return sequenceOpacity * (1 - fadeProgress)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        cancelScheduledWake()
        pendingStreamText = nil
        pendingStreamDeadline = nil
    }

    private func updateTrackedTurn(
        from previous: PetPresentationState,
        to current: PetPresentationState
    ) {
        guard let turnID = current.turnID else { return }
        guard turnID != trackedTurnID || current.taskID != previous.taskID else { return }
        trackedTurnID = turnID
        trackedTurnSawResponseActivity = false
        pendingStreamText = nil
        pendingStreamDeadline = nil
        lastStreamProjectionAt = nil
        activeResponseID = nil
        activeResponseTurnID = nil
    }

    private func projectResponseRevision(_ responseText: String) {
        guard let excerpt = ConversationExcerptPolicy.excerpt(from: responseText) else {
            return
        }
        removeThinkingStatus()
        let now = scheduler.now
        if
            let lastStreamProjectionAt,
            now < lastStreamProjectionAt.addingTimeInterval(Self.streamProjectionInterval)
        {
            pendingStreamText = excerpt
            pendingStreamDeadline = lastStreamProjectionAt.addingTimeInterval(
                Self.streamProjectionInterval
            )
            return
        }
        applyStreamText(excerpt, at: now)
    }

    private func applyStreamText(_ text: String, at date: Date) {
        if
            let activeResponseID,
            let index = displayMessages.firstIndex(where: { $0.id == activeResponseID })
        {
            displayMessages[index].text = text
        } else {
            let id = UUID()
            activeResponseID = id
            activeResponseTurnID = trackedTurnID
            append(
                ConversationDisplayMessage(
                    id: id,
                    text: text,
                    kind: .response,
                    finalizedAt: nil
                )
            )
        }
        lastStreamProjectionAt = date
        pendingStreamText = nil
        pendingStreamDeadline = nil
        reconcileSurfaceState()
    }

    private func finalizeTrackedTurnIfNeeded(
        previous: PetPresentationState,
        current: PetPresentationState
    ) {
        guard
            current.turnID == nil,
            let trackedTurnID,
            previous.turnID == trackedTurnID,
            let terminalStatus = current.turnStatus
        else { return }

        if let pendingStreamText {
            applyStreamText(pendingStreamText, at: scheduler.now)
        }

        if
            terminalStatus == .completed,
            activeResponseID == nil,
            trackedTurnSawResponseActivity
        {
            let id = UUID()
            activeResponseID = id
            activeResponseTurnID = trackedTurnID
            append(
                ConversationDisplayMessage(
                    id: id,
                    text: ConversationExcerptPolicy.unsafeFallback,
                    kind: .response,
                    finalizedAt: nil
                )
            )
        }

        if
            let activeResponseID,
            activeResponseTurnID == trackedTurnID,
            let index = displayMessages.firstIndex(where: { $0.id == activeResponseID })
        {
            displayMessages[index].finalizedAt = scheduler.now
        }

        self.trackedTurnID = nil
        trackedTurnSawResponseActivity = false
        activeResponseID = nil
        activeResponseTurnID = nil
        lastStreamProjectionAt = nil
        pendingStreamText = nil
        pendingStreamDeadline = nil
    }

    private func upsertStatus(_ text: String) {
        if let index = displayMessages.firstIndex(where: { $0.kind == .status }) {
            displayMessages[index].text = text
            displayMessages[index].finalizedAt = latestPresentation.health == .ready
                ? scheduler.now
                : nil
            displayMessages[index].fadeState = .steady
        } else {
            append(
                ConversationDisplayMessage(
                    id: UUID(),
                    text: text,
                    kind: .status,
                    finalizedAt: latestPresentation.health == .ready ? scheduler.now : nil
                )
            )
        }
    }

    private func removeStatus() {
        displayMessages.removeAll { $0.kind == .status }
    }

    private func removeThinkingStatus() {
        displayMessages.removeAll {
            $0.kind == .status && $0.text == "Thinking…"
        }
    }

    private func append(_ message: ConversationDisplayMessage) {
        displayMessages.append(message)
        if displayMessages.count > Self.maximumMessageCount {
            let overflow = displayMessages.count - Self.maximumMessageCount
            let removed = displayMessages.prefix(overflow)
            displayMessages.removeFirst(overflow)
            if removed.contains(where: { $0.id == activeResponseID }) {
                activeResponseID = nil
                activeResponseTurnID = nil
            }
        }
    }

    private func clearForTaskReplacement(with presentation: PetPresentationState) {
        displayMessages.removeAll()
        surfaceState = .hidden
        pendingStreamText = nil
        pendingStreamDeadline = nil
        lastStreamProjectionAt = nil
        activeResponseID = nil
        activeResponseTurnID = nil
        trackedTurnID = presentation.turnID
        trackedTurnSawResponseActivity = false
        cancelScheduledWake()
    }

    private func reconcileSurfaceState() {
        guard surfaceState != .composing else { return }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
    }

    private func rescheduleWake() {
        guard !disposed else { return }
        let now = scheduler.now
        pruneExpiredMessages(at: now)
        let deadline = nextMeaningfulDeadline(after: now)

        if deadline == scheduledWakeDeadline, scheduledWake != nil { return }
        cancelScheduledWake()
        guard let deadline else { return }

        wakeGeneration &+= 1
        let generation = wakeGeneration
        scheduledWakeDeadline = deadline
        scheduledWake = scheduler.schedule(at: deadline) { [weak self] in
            guard
                let self,
                !self.disposed,
                self.wakeGeneration == generation
            else { return }
            self.scheduledWake = nil
            self.scheduledWakeDeadline = nil
            self.handleScheduledWake()
        }
    }

    private func handleScheduledWake() {
        let now = scheduler.now
        if let pendingStreamDeadline, pendingStreamDeadline <= now, let pendingStreamText {
            applyStreamText(pendingStreamText, at: now)
        }
        transitionMessagesToFading(at: now)
        pruneExpiredMessages(at: now)
        reconcileSurfaceState()
        rescheduleWake()
    }

    private func transitionMessagesToFading(at date: Date) {
        for index in displayMessages.indices {
            guard
                let finalizedAt = displayMessages[index].finalizedAt,
                date.timeIntervalSince(finalizedAt) >= Self.fullOpacityDuration,
                date.timeIntervalSince(finalizedAt) < Self.removalAge,
                displayMessages[index].fadeState == .steady
            else { continue }
            displayMessages[index].fadeState = .fading(
                targetOpacity: 0,
                duration: Self.fadeDuration
            )
        }
    }

    private func pruneExpiredMessages(at date: Date) {
        displayMessages.removeAll { message in
            guard let finalizedAt = message.finalizedAt else { return false }
            return date.timeIntervalSince(finalizedAt) >= Self.removalAge
        }
        reconcileSurfaceState()
    }

    private func nextMeaningfulDeadline(after date: Date) -> Date? {
        var deadlines: [Date] = []
        if let pendingStreamDeadline, pendingStreamDeadline > date {
            deadlines.append(pendingStreamDeadline)
        }
        for message in displayMessages {
            guard let finalizedAt = message.finalizedAt else { continue }
            let fadeStart = finalizedAt.addingTimeInterval(Self.fullOpacityDuration)
            let removal = finalizedAt.addingTimeInterval(Self.removalAge)
            if fadeStart > date {
                deadlines.append(fadeStart)
            } else if removal > date {
                deadlines.append(removal)
            }
        }
        return deadlines.min()
    }

    private func cancelScheduledWake() {
        scheduledWake?.cancel()
        scheduledWake = nil
        scheduledWakeDeadline = nil
        wakeGeneration &+= 1
    }

    private static func action(
        for presentation: PetPresentationState,
        isSubmittingInput: Bool
    ) -> ConversationSurfaceAction? {
        guard !isSubmittingInput else { return nil }
        if presentation.turnID != nil, presentation.petOwnsTurn {
            return .steer
        }
        if
            presentation.health == .ready,
            presentation.taskID != nil,
            presentation.turnID == nil
        {
            return .send
        }
        return nil
    }

    private static func hasAttention(_ presentation: PetPresentationState) -> Bool {
        if !presentation.pendingAttentionRequests.isEmpty { return true }
        switch presentation.health {
        case .needsApproval, .needsInput, .needsAttention:
            return true
        default:
            return false
        }
    }

    private static func statusText(
        for presentation: PetPresentationState,
        isSubmittingInput: Bool
    ) -> String? {
        if isSubmittingInput { return "Thinking…" }
        switch presentation.health {
        case .connecting:
            return "Connecting…"
        case .working:
            return presentation.petOwnsTurn
                ? "Thinking…"
                : "Work in progress — open Activity."
        case .ready:
            return "Ready."
        case .needsApproval:
            return "Approval needed — open Activity."
        case .needsInput:
            return "Input needed — open Activity."
        case .needsAttention:
            return "Attention needed — open Activity."
        case .needsFolder:
            return "Choose a folder in Activity."
        case .offline:
            return "Reconnect in Activity."
        case .error:
            return "Something went wrong — open Activity."
        case .unknown:
            return nil
        }
    }
}
