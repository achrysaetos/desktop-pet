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
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            action()
        }
        return ConversationTaskCancellation(task: task)
    }
}

@MainActor
private final class ConversationTaskCancellation: ConversationScheduledCancellation {
    private let task: Task<Void, Never>
    init(task: Task<Void, Never>) { self.task = task }
    func cancel() { task.cancel() }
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
    enum Kind: Equatable { case response, status }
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
    static let maximumMessageCount = 3
    static let sequenceOpacityMultipliers = [1.0, 0.55, 0.28]

    @Published private(set) var surfaceState: ConversationSurfaceState = .hidden
    @Published private(set) var displayMessages: [ConversationDisplayMessage] = []
    @Published private(set) var eligibleAction: ConversationSurfaceAction?
    private(set) var attentionRevision: UInt64 = 0

    private struct ItemKey: Hashable {
        let turnID: String
        let itemID: String
    }

    private struct ItemProjection {
        let displayID: UUID
        var inspectedText = ""
        var pendingText: String?
        var lastProjectionAt: Date?
        var isFinalized = false
    }

    private let scheduler: any ConversationScheduling
    private var cancellables: Set<AnyCancellable> = []
    private var latestPresentation: PetPresentationState
    private var latestIsSubmittingInput: Bool
    private var lastNonNilTaskID: String?
    private var projections: [ItemKey: ItemProjection] = [:]
    private var scheduledCoalescer: (any ConversationScheduledCancellation)?
    private var scheduledCoalescerDeadline: Date?
    private var coalescerGeneration: UInt64 = 0
    private var disposed = false

    init(
        session: PetSession,
        scheduler: any ConversationScheduling = ConversationTaskScheduler()
    ) {
        self.scheduler = scheduler
        latestPresentation = session.presentationState
        latestIsSubmittingInput = session.isSubmittingInput
        lastNonNilTaskID = session.presentationState.taskID
        eligibleAction = Self.action(for: session.presentationState, isSubmittingInput: session.isSubmittingInput)

        session.$presentationState
            .combineLatest(session.$isSubmittingInput)
            .dropFirst()
            .sink { [weak self] presentation, isSubmittingInput in
                self?.update(presentation: presentation, isSubmittingInput: isSubmittingInput)
            }
            .store(in: &cancellables)
        session.conversationProjectionEvents
            .receive(on: RunLoop.main)
            .sink { [weak self] event in self?.receive(event) }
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
        eligibleAction = Self.action(for: initialPresentation, isSubmittingInput: isSubmittingInput)
    }

    func activate() {
        guard !disposed else { return }
        surfaceState = eligibleAction == nil
            ? (displayMessages.isEmpty ? .hidden : .passive)
            : .composing
    }

    func collapse() {
        guard !disposed else { return }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
    }

    func beginSubmission() {
        guard !disposed, eligibleAction != nil else { return }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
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
        if let taskID = presentation.taskID { lastNonNilTaskID = taskID }
        latestPresentation = presentation
        latestIsSubmittingInput = isSubmittingInput
        eligibleAction = Self.action(for: presentation, isSubmittingInput: isSubmittingInput)
        if Self.hasAttention(presentation), !Self.hasAttention(previous) { attentionRevision &+= 1 }

        if taskWasReplaced {
            clearForReplacement()
            return
        }
        if let status = Self.statusText(for: presentation) {
            upsertStatus(status)
        } else {
            removeStatus()
        }
        if Self.hasAttention(presentation), surfaceState == .composing { surfaceState = .passive }
        reconcileSurfaceState()
    }

    func receive(_ event: ConversationProjectionEvent) {
        guard !disposed else { return }
        switch event {
        case let .assistantDelta(turnID, itemID, delta):
            receiveDelta(turnID: turnID, itemID: itemID, delta: delta)
        case let .assistantCompleted(turnID, itemID):
            finalize(ItemKey(turnID: turnID, itemID: itemID))
        case let .turnCompleted(turnID):
            for key in projections.keys.filter({ $0.turnID == turnID }) { finalize(key) }
        }
    }

    func opacity(for message: ConversationDisplayMessage) -> Double {
        guard let index = displayMessages.firstIndex(where: { $0.id == message.id }) else { return 0 }
        let newestOffset = displayMessages.count - 1 - index
        guard newestOffset < Self.sequenceOpacityMultipliers.count else { return 0 }
        return Self.sequenceOpacityMultipliers[newestOffset]
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        cancelCoalescer()
        projections.removeAll()
    }

    private func receiveDelta(turnID: String, itemID: String, delta: String) {
        let key = ItemKey(turnID: turnID, itemID: itemID)
        var projection = projections[key] ?? ItemProjection(displayID: UUID())
        guard !projection.isFinalized else { return }
        projection.inspectedText = Self.appendedWithinInspectionLimit(projection.inspectedText, delta)
        let text = ConversationExcerptPolicy.excerpt(from: projection.inspectedText)
            ?? ConversationExcerptPolicy.unsafeFallback
        if projection.lastProjectionAt == nil {
            projections[key] = projection
            append(ConversationDisplayMessage(id: projection.displayID, text: text, kind: .response, finalizedAt: nil))
            projection.lastProjectionAt = scheduler.now
            projections[key] = projection
        } else if let lastProjectionAt = projection.lastProjectionAt,
                  scheduler.now < lastProjectionAt.addingTimeInterval(Self.streamProjectionInterval) {
            projection.pendingText = text
            projections[key] = projection
            scheduleCoalescer()
        } else {
            projections[key] = projection
            apply(text, to: key, at: scheduler.now)
        }
        removeThinkingStatus()
        reconcileSurfaceState()
    }

    private func finalize(_ key: ItemKey) {
        guard var projection = projections[key], !projection.isFinalized else { return }
        if let pendingText = projection.pendingText {
            projections[key] = projection
            apply(pendingText, to: key, at: scheduler.now)
            projection = projections[key] ?? projection
        }
        if let index = displayMessages.firstIndex(where: { $0.id == projection.displayID }) {
            displayMessages[index].finalizedAt = scheduler.now
        }
        projection.pendingText = nil
        projection.inspectedText = ""
        projection.isFinalized = true
        projections[key] = projection
        scheduleCoalescer()
        reconcileSurfaceState()
    }

    private func apply(_ text: String, to key: ItemKey, at date: Date) {
        guard var projection = projections[key] else { return }
        if let index = displayMessages.firstIndex(where: { $0.id == projection.displayID }) {
            displayMessages[index].text = text
        }
        projection.pendingText = nil
        projection.lastProjectionAt = date
        projections[key] = projection
    }

    private func scheduleCoalescer() {
        guard !disposed else { return }
        let deadline = projections.values.compactMap { projection -> Date? in
            guard let last = projection.lastProjectionAt, projection.pendingText != nil else { return nil }
            return last.addingTimeInterval(Self.streamProjectionInterval)
        }.min()
        guard deadline != scheduledCoalescerDeadline || scheduledCoalescer == nil else { return }
        cancelCoalescer()
        guard let deadline else { return }
        coalescerGeneration &+= 1
        let generation = coalescerGeneration
        scheduledCoalescerDeadline = deadline
        scheduledCoalescer = scheduler.schedule(at: deadline) { [weak self] in
            guard let self, !self.disposed, self.coalescerGeneration == generation else { return }
            self.scheduledCoalescer = nil
            self.scheduledCoalescerDeadline = nil
            self.flushCoalescedDeltas()
        }
    }

    private func flushCoalescedDeltas() {
        let now = scheduler.now
        for key in projections.keys {
            guard let projection = projections[key], let pending = projection.pendingText,
                  let last = projection.lastProjectionAt,
                  last.addingTimeInterval(Self.streamProjectionInterval) <= now else { continue }
            apply(pending, to: key, at: now)
        }
        scheduleCoalescer()
    }

    private func cancelCoalescer() {
        scheduledCoalescer?.cancel()
        scheduledCoalescer = nil
        scheduledCoalescerDeadline = nil
        coalescerGeneration &+= 1
    }

    private func append(_ message: ConversationDisplayMessage) {
        displayMessages.append(message)
        if displayMessages.count > Self.maximumMessageCount {
            let removed = displayMessages.removeFirst()
            if let key = projections.first(where: { $0.value.displayID == removed.id })?.key {
                projections.removeValue(forKey: key)
            }
        }
    }

    private func upsertStatus(_ text: String) {
        if let index = displayMessages.firstIndex(where: { $0.kind == .status }) {
            displayMessages[index].text = text
        } else {
            append(ConversationDisplayMessage(id: UUID(), text: text, kind: .status, finalizedAt: nil))
        }
    }

    private func removeStatus() { displayMessages.removeAll { $0.kind == .status } }
    private func removeThinkingStatus() { displayMessages.removeAll { $0.kind == .status && $0.text == "Thinking…" } }

    private func clearForReplacement() {
        displayMessages.removeAll()
        projections.removeAll()
        cancelCoalescer()
        surfaceState = .hidden
    }

    private func reconcileSurfaceState() {
        guard surfaceState != .composing else { return }
        surfaceState = displayMessages.isEmpty ? .hidden : .passive
    }

    private static func appendedWithinInspectionLimit(_ value: String, _ delta: String) -> String {
        let remaining = ConversationExcerptPolicy.inspectionByteLimit - value.utf8.count
        guard remaining > 0 else { return value }
        let data = Data(delta.utf8)
        guard data.count > remaining else { return value + delta }
        var length = remaining
        while length > 0 {
            if let prefix = String(data: data.prefix(length), encoding: .utf8) { return value + prefix }
            length -= 1
        }
        return value
    }

    private static func action(for presentation: PetPresentationState, isSubmittingInput: Bool) -> ConversationSurfaceAction? {
        guard !isSubmittingInput else { return nil }
        if presentation.health == .ready { return .send }
        if presentation.health == .working, presentation.petOwnsTurn, presentation.turnID != nil { return .steer }
        return nil
    }

    private static func hasAttention(_ presentation: PetPresentationState) -> Bool {
        [.needsApproval, .needsInput, .needsAttention].contains(presentation.health)
    }

    private static func statusText(for presentation: PetPresentationState) -> String? {
        switch presentation.health {
        case .needsApproval: "Approval needed — open Activity."
        case .needsInput: "Input needed — open Activity."
        case .needsAttention: "Attention needed — open Activity."
        case .offline: "Reconnect in Activity."
        case .error: "Something went wrong — open Activity."
        case .connecting, .needsFolder, .ready, .working, .unknown: nil
        }
    }
}
