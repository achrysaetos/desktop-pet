import AppKit
import Combine
import SwiftUI
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSurfaceModelTests: XCTestCase {
    func testActivationAndCollapseMoveBetweenHiddenPassiveAndComposing() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 5_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        XCTAssertEqual(model.state, .hidden)

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            responseText: { "A quiet thought." }
        )
        XCTAssertEqual(model.state, .passive)

        model.activate()
        XCTAssertEqual(model.state, .composing)
        model.activate()
        XCTAssertEqual(model.state, .composing)

        model.collapse()
        XCTAssertEqual(model.state, .passive)
    }

    func testOnlySupersededPreviousResponseSchedulesAndDisposalCancelsTransition() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 6_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "A final thought." }
        )
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "" }
        )
        XCTAssertEqual(scheduler.activeCount, 0)

        model.consume(
            presentation(health: .working, turnID: "next-turn", responseRevision: 2),
            responseText: { "A newer thought." }
        )
        XCTAssertEqual(scheduler.activeCount, 1)

        model.consume(
            presentation(
                health: .needsApproval,
                turnID: "next-turn",
                responseRevision: 2
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.liveStatus?.text, "Approval needed — open Settings.")
        XCTAssertEqual(scheduler.activeCount, 1)
        XCTAssertEqual(scheduler.cancelCount, 1)

        model.dispose()
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.cancelCount, 2)
    }

    func testTerminalFirstResponseDoesNotScheduleExpiration() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 7_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "A terminal response." }
        )

        XCTAssertEqual(scheduler.activeCount, 0)
    }

    func testWaitingPersistsAcrossProjectionRefreshAndResumesNarrowly() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 8_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.activate()
        model.beginWaiting()
        XCTAssertEqual(model.state, .waiting)

        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 0),
            responseText: { "" }
        )
        XCTAssertEqual(model.state, .waiting)

        XCTAssertTrue(model.resumeFromWaiting())
        XCTAssertEqual(model.state, .composing)
        XCTAssertFalse(model.resumeFromWaiting())
    }

    func testActivationWhileWaitingPreservesStopStateAndInterruptLatch() {
        let model = ConversationSurfaceModel()
        model.activate()
        XCTAssertEqual(model.state, .composing)
        model.beginWaiting()
        model.setStopAvailable(true)

        model.activate()

        XCTAssertEqual(model.state, .waiting)
        XCTAssertTrue(model.isStopEnabled)

        model.markStopSubmitted()
        model.activate()

        XCTAssertEqual(model.state, .waiting)
        XCTAssertFalse(model.isStopEnabled)
        model.restoreStopAfterFailure()
        XCTAssertTrue(model.isStopEnabled)
    }

    func testCollapseWhileWaitingSuppressesLaterResume() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        model.collapse()

        XCTAssertFalse(model.resumeFromWaiting())
        XCTAssertEqual(model.state, .hidden)
    }

    func testStopAvailabilityTracksOwnershipSubmissionAndFailureOnlyWhileWaiting() {
        let model = ConversationSurfaceModel()
        model.activate()
        model.beginWaiting()

        model.setStopAvailable(true)
        XCTAssertTrue(model.isStopEnabled)

        model.markStopSubmitted()
        XCTAssertFalse(model.isStopEnabled)

        model.restoreStopAfterFailure()
        XCTAssertTrue(model.isStopEnabled)

        XCTAssertTrue(model.resumeFromWaiting())
        XCTAssertFalse(model.isStopEnabled)
    }

    func testLiveStatusTemporarilyShowsOnlyLatestStoredResponse() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(health: .working, turnID: "a", responseRevision: 1),
            responseText: { "Response A." }
        )
        model.consume(
            presentation(health: .ready, turnID: nil, responseRevision: 1, turnStatus: .completed),
            responseText: { "" }
        )
        model.consume(
            presentation(health: .working, turnID: "b", responseRevision: 2),
            responseText: { "Response B." }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response A.", "Response B."])

        var bubbleCountsWhenStatusPublishes: [Int] = []
        let statusObservation = model.$liveStatus
            .dropFirst()
            .sink { status in
                bubbleCountsWhenStatusPublishes.append(
                    model.messages.count + (status == nil ? 0 : 1)
                )
            }

        model.consume(
            presentation(health: .needsApproval, turnID: "b", responseRevision: 2),
            responseText: { "" }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response B."])
        XCTAssertEqual(model.liveStatus?.text, "Approval needed — open Settings.")

        model.consume(
            presentation(health: .ready, turnID: nil, responseRevision: 2, turnStatus: .completed),
            responseText: { "" }
        )
        XCTAssertEqual(model.messages.map(\.text), ["Response A.", "Response B."])
        XCTAssertNil(model.liveStatus)
        XCTAssertTrue(bubbleCountsWhenStatusPublishes.allSatisfy { $0 <= 2 })
        withExtendedLifetime(statusObservation) {}
    }

    func testLongReplyUsesACompactBoundedSurfaceHeight() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_500)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { String(repeating: "A reply line that must scroll.\n", count: 200) }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        var hasOverflow = false
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { hasOverflow = $0 }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 420)
        hostingView.layoutSubtreeIfNeeded()

        guard let scrollView = firstDescendant(of: NSScrollView.self, in: hostingView) else {
            return XCTFail("A long reply must use a native vertical scroller.")
        }

        XCTAssertLessThanOrEqual(hostingView.fittingSize.height, 180)
        XCTAssertFalse(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertTrue(hasOverflow)

        hostingView.frame.size.height = hostingView.fittingSize.height
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(
            scrollView.contentView.bounds.height,
            ConversationSurfaceMetrics.maximumReplyHeight,
            "The native scroll viewport itself must be capped, not merely clipped by an outer frame."
        )
    }

    func testShortReplyRetainsIntrinsicHeightWithoutIndicator() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_600)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "A short reply." }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        var hasOverflow = false
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { hasOverflow = $0 }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 420)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertLessThan(hostingView.fittingSize.height, 100)
        XCTAssertEqual(
            firstDescendant(of: NSScrollView.self, in: hostingView)?.hasVerticalScroller,
            false
        )
        XCTAssertFalse(hasOverflow)
    }

    func testCompactMultilineReplyDoesNotExposeTransientVerticalScroller() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 9_650)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)
        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "First\nSecond\nThird\nFourth" }
        )
        let session = PetSession(
            serviceFactory: { fatalError("The surface test does not connect.") },
            preferencesStore: ConversationSurfaceTestPreferencesStore()
        )
        let hostingView = NSHostingView(
            rootView: ConversationSurfaceView(
                session: session,
                model: model,
                panelState: ConversationPanelViewState(),
                onSubmit: { _ in },
                onStop: {},
                onCollapse: {},
                onContentSizeChange: {},
                onScrollableContentChange: { _ in }
            )
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 80)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertNotEqual(
            firstDescendant(of: NSScrollView.self, in: hostingView)?.hasVerticalScroller,
            true,
            "A reply below the 120-point cap must not briefly expose a scroller."
        )

        hostingView.frame.size.height = hostingView.fittingSize.height
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(
            firstDescendant(of: NSScrollView.self, in: hostingView)?.hasVerticalScroller,
            true
        )
    }

    func testMessageAnimationStateIgnoresStreamedTextButTracksVisualChanges() {
        let id = UUID()
        var message = ConversationDisplayMessage(
            id: id,
            text: "Partial",
            createdAt: Date(timeIntervalSinceReferenceDate: 9_700),
            finalizedAt: nil,
            opacity: 1
        )
        let initial = ConversationMessageAnimationState(messages: [message])

        message.text = "Partial response with another streamed delta"
        XCTAssertEqual(
            ConversationMessageAnimationState(messages: [message]),
            initial
        )

        message.opacity = 0.55
        XCTAssertNotEqual(
            ConversationMessageAnimationState(messages: [message]),
            initial
        )

        let replacement = ConversationDisplayMessage(
            id: UUID(),
            text: message.text,
            createdAt: message.createdAt,
            finalizedAt: nil,
            opacity: 1
        )
        XCTAssertNotEqual(
            ConversationMessageAnimationState(messages: [replacement]),
            initial
        )
    }

    private func presentation(
        health: PetPresentationHealth,
        turnID: String?,
        responseRevision: UInt64,
        turnStatus: PetPresentationTurnStatus? = nil
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: "task",
            turnID: turnID,
            petOwnsTurn: turnID != nil,
            turnStatus: turnStatus,
            responseRevision: responseRevision,
            activeToolCount: 0,
            pendingAttentionRequests: []
        )
    }
}

private final class ConversationSurfaceTestPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    func load() -> PetPreferences { PetPreferences() }
    func save(_ preferences: PetPreferences) {}
}

@MainActor
private func firstDescendant<View: NSView>(of type: View.Type, in root: NSView) -> View? {
    if let match = root as? View { return match }
    for subview in root.subviews {
        if let match = firstDescendant(of: type, in: subview) { return match }
    }
    return nil
}

@MainActor
private final class TestConversationScheduler: ConversationScheduling {
    var now: Date
    private(set) var activeCount = 0
    private(set) var cancelCount = 0

    init(now: Date) {
        self.now = now
    }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        activeCount += 1
        return TestConversationCancellation { [weak self] in
            guard let self else { return }
            activeCount -= 1
            cancelCount += 1
        }
    }
}

@MainActor
private final class TestConversationCancellation: ConversationScheduleCancellation {
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        onCancel?()
        onCancel = nil
    }
}
