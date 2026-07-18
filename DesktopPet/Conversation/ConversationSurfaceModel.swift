import Combine
import Foundation

enum ConversationSurfaceState: Equatable, Sendable {
    case hidden
    case passive
    case composing
}

enum ConversationSurfaceAction: Equatable, Sendable {
    case send
    case steer
}

@MainActor
protocol ConversationScheduleCancellation: AnyObject {
    func cancel()
}

@MainActor
protocol ConversationScheduling: AnyObject {
    var now: Date { get }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation
}

@MainActor
final class ConversationSurfaceModel: ObservableObject {
    @Published private(set) var state: ConversationSurfaceState = .hidden
    @Published private(set) var messages: [ConversationDisplayMessage] = []
    @Published private(set) var liveStatus: ConversationDisplayMessage?

    private let scheduler: any ConversationScheduling
    private var projection = ConversationHistoryProjection()
    private var scheduledTransition: (any ConversationScheduleCancellation)?

    init(scheduler: any ConversationScheduling = MainConversationScheduler()) {
        self.scheduler = scheduler
    }

    func consume(
        _ presentation: PetPresentationState,
        responseText: () -> String
    ) {
        projection.consume(
            presentation,
            responseText: responseText,
            now: scheduler.now
        )
        refresh()
    }

    func activate() {
        state = .composing
    }

    func collapse() {
        state = hasVisibleContent ? .passive : .hidden
    }

    func dispose() {
        scheduledTransition?.cancel()
        scheduledTransition = nil
        messages = []
        liveStatus = nil
        state = .hidden
    }

    private func refresh() {
        messages = projection.visibleMessages(at: scheduler.now)
        liveStatus = projection.liveStatus
        if state != .composing {
            state = hasVisibleContent ? .passive : .hidden
        }

        scheduledTransition?.cancel()
        scheduledTransition = nil
        if let date = projection.nextTransition(after: scheduler.now) {
            scheduledTransition = scheduler.schedule(at: date) { [weak self] in
                self?.refresh()
            }
        }
    }

    private var hasVisibleContent: Bool {
        !messages.isEmpty || liveStatus != nil
    }
}

@MainActor
private final class MainConversationScheduler: ConversationScheduling {
    var now: Date { Date() }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        let delay = max(0, date.timeIntervalSinceNow)
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return ConversationTaskCancellation(task: task)
    }
}

@MainActor
private final class ConversationTaskCancellation: ConversationScheduleCancellation {
    private var task: Task<Void, Never>?

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
