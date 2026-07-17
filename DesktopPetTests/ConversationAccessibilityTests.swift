import XCTest
@testable import DesktopPet

@MainActor
final class ConversationAccessibilityTests: XCTestCase {
    func testFinalizedAssistantItemIsAnnouncedOnceAndStreamingDeltasAreSilent() {
        let model = makeModel()
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)

        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "A safe reply"))
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " with more"))
        XCTAssertTrue(announcer.messages.isEmpty)
        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))
        model.receive(.turnCompleted(turnID: "turn"))

        XCTAssertEqual(announcer.messages, ["A safe reply with more"])
        withExtendedLifetime(observer) {}
    }

    func testAttentionStatusAnnouncesOnceWhenNewAndAgainAfterResolution() {
        let model = makeModel()
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)
        let approval = presentation(
            health: .needsApproval,
            requests: [PetPresentationRequest(id: .integer(1), kind: .commandApproval)]
        )

        model.update(presentation: approval, isSubmittingInput: false)
        model.update(presentation: approval, isSubmittingInput: false)
        model.update(presentation: presentation(health: .ready), isSubmittingInput: false)
        model.update(presentation: approval, isSubmittingInput: false)

        XCTAssertEqual(
            announcer.messages,
            ["Approval needed — open Activity.", "Approval needed — open Activity."]
        )
        withExtendedLifetime(observer) {}
    }

    func testUnsafeItemAnnouncesOnlyFallbackOnCompletion() {
        let model = makeModel()
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)

        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "Run `git status`."))
        XCTAssertTrue(announcer.messages.isEmpty)
        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))

        XCTAssertEqual(announcer.messages, [ConversationExcerptPolicy.unsafeFallback])
        withExtendedLifetime(observer) {}
    }

    func testUnsafeCompletionReplacesAStaleSafeAnnouncementWithFallback() {
        let model = makeModel()
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)

        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "Open"))
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " /Users/private/file"))
        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))

        XCTAssertEqual(announcer.messages, [ConversationExcerptPolicy.unsafeFallback])
        withExtendedLifetime(observer) {}
    }

    func testAnnouncementTextIsBoundedAndObserverDisposalStopsPosting() {
        let bounded = ConversationAnnouncementText.bounded(String(repeating: "x", count: 3_000))
        XCTAssertLessThanOrEqual(bounded.count, ConversationExcerptPolicy.graphemeLimit)
        XCTAssertLessThanOrEqual(bounded.utf8.count, ConversationExcerptPolicy.utf8ByteLimit)

        let model = makeModel()
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)
        observer.dispose()
        model.update(
            presentation: presentation(
                health: .needsInput,
                requests: [PetPresentationRequest(id: .integer(2), kind: .userInput)]
            ),
            isSubmittingInput: false
        )

        XCTAssertTrue(announcer.messages.isEmpty)
    }

    private func makeModel() -> ConversationSurfaceModel {
        ConversationSurfaceModel(
            initialPresentation: presentation(),
            isSubmittingInput: false,
            scheduler: AccessibilityConversationScheduler()
        )
    }
}

@MainActor
private final class ConversationAnnouncerSpy: ConversationAccessibilityAnnouncing {
    private(set) var messages: [String] = []
    func announce(_ message: String) { messages.append(message) }
}

@MainActor
private final class AccessibilityConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation { func cancel() {} }
    var now = Date(timeIntervalSince1970: 0)
    func schedule(at deadline: Date, action: @escaping @MainActor () -> Void) -> any ConversationScheduledCancellation { Cancellation() }
}

private func presentation(
    health: PetPresentationHealth = .unknown,
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: "task",
        turnID: nil,
        petOwnsTurn: true,
        turnStatus: nil,
        responseRevision: 0,
        activeToolCount: 0,
        pendingAttentionRequests: requests
    )
}
