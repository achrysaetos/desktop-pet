import XCTest
@testable import DesktopPet

@MainActor
final class ConversationAccessibilityTests: XCTestCase {
    func testFinalizedReplyIsAnnouncedExactlyOnceAndStreamingDeltasAreSilent() {
        let scheduler = AccessibilityConversationScheduler()
        let model = ConversationSurfaceModel(
            initialPresentation: presentation(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)

        model.update(
            presentation: presentation(health: .working, turnID: "turn", revision: 1),
            isSubmittingInput: false,
            responseText: "A safe reply"
        )
        model.update(
            presentation: presentation(health: .working, turnID: "turn", revision: 2),
            isSubmittingInput: false,
            responseText: "A safe reply with more"
        )
        XCTAssertTrue(announcer.messages.isEmpty)

        scheduler.now = Date(timeIntervalSince1970: 1)
        model.update(
            presentation: presentation(health: .unknown, status: .completed, revision: 2),
            isSubmittingInput: false
        )
        model.update(
            presentation: presentation(health: .unknown, status: .completed, revision: 2),
            isSubmittingInput: false
        )

        XCTAssertEqual(announcer.messages, ["A safe reply with more"])
        withExtendedLifetime(observer) {}
    }

    func testNewAttentionStatesAreAnnouncedOnceAndCanReappearAfterClearing() {
        let scheduler = AccessibilityConversationScheduler()
        let model = ConversationSurfaceModel(
            initialPresentation: presentation(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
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
            [
                "Approval needed — open Activity.",
                "Approval needed — open Activity.",
            ]
        )
        withExtendedLifetime(observer) {}
    }

    func testInlineCommandResponseAnnouncesOnlyBoundedFallbackOnce() {
        let scheduler = AccessibilityConversationScheduler()
        let model = ConversationSurfaceModel(
            initialPresentation: presentation(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
        let announcer = ConversationAnnouncerSpy()
        let observer = ConversationAccessibilityObserver(model: model, announcer: announcer)

        model.update(
            presentation: presentation(health: .working, turnID: "turn", revision: 1),
            isSubmittingInput: false,
            responseText: "Ran `git status` with bash."
        )
        XCTAssertTrue(model.displayMessages.allSatisfy { $0.kind != .response })
        XCTAssertTrue(announcer.messages.isEmpty)

        model.update(
            presentation: presentation(health: .unknown, status: .completed, revision: 1),
            isSubmittingInput: false
        )
        model.update(
            presentation: presentation(health: .unknown, status: .completed, revision: 1),
            isSubmittingInput: false
        )

        XCTAssertEqual(announcer.messages, [ConversationExcerptPolicy.unsafeFallback])
        XCTAssertFalse(announcer.messages.joined().contains("git status"))
        XCTAssertFalse(announcer.messages.joined().contains("bash"))
        withExtendedLifetime(observer) {}
    }

    func testAnnouncementTextIsBoundedSanitizedAndObserverDisposalStopsPosting() {
        let unsafe = "  Reply\n\n" + String(repeating: "x", count: 2_000)
        let bounded = ConversationAnnouncementText.bounded(unsafe)
        XCTAssertLessThanOrEqual(bounded.count, ConversationExcerptPolicy.graphemeLimit)
        XCTAssertLessThanOrEqual(bounded.utf8.count, ConversationExcerptPolicy.utf8ByteLimit)
        XCTAssertFalse(bounded.contains("\n"))

        let scheduler = AccessibilityConversationScheduler()
        let model = ConversationSurfaceModel(
            initialPresentation: presentation(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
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
}

@MainActor
private final class ConversationAnnouncerSpy: ConversationAccessibilityAnnouncing {
    private(set) var messages: [String] = []

    func announce(_ message: String) {
        messages.append(message)
    }
}

@MainActor
private final class AccessibilityConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation {
        func cancel() {}
    }

    var now = Date(timeIntervalSince1970: 0)

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation {
        Cancellation()
    }
}

private func presentation(
    health: PetPresentationHealth = .unknown,
    turnID: String? = nil,
    status: PetPresentationTurnStatus? = nil,
    revision: UInt64 = 0,
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: "task",
        turnID: turnID,
        petOwnsTurn: true,
        turnStatus: status,
        responseRevision: revision,
        activeToolCount: 0,
        pendingAttentionRequests: requests
    )
}
