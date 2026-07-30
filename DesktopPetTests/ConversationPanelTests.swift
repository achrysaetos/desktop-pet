import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationPanelTests: XCTestCase {
    func testConversationSurfaceSectionsAreVerticalMirrors() {
        XCTAssertEqual(
            ConversationSurfaceLayout.sections(for: .above, hasBubbleContent: true),
            [.replies, .interaction, .tail]
        )
        XCTAssertEqual(
            ConversationSurfaceLayout.sections(for: .below, hasBubbleContent: true),
            [.tail, .interaction, .replies]
        )
    }

    func testConversationSurfaceSectionsOmitOnlyTheTailWithoutBubbleContent() {
        XCTAssertEqual(
            ConversationSurfaceLayout.sections(for: .above, hasBubbleContent: false),
            [.replies, .interaction]
        )
        XCTAssertEqual(
            ConversationSurfaceLayout.sections(for: .below, hasBubbleContent: false),
            [.interaction, .replies]
        )
    }

    func testConversationSurfaceTailDiametersMirrorAroundInteraction() {
        XCTAssertEqual(
            ConversationSurfaceLayout.tailDiameters(for: .above),
            [8, 5]
        )
        XCTAssertEqual(
            ConversationSurfaceLayout.tailDiameters(for: .below),
            [5, 8]
        )
    }

    func testExplicitCollapseDoesNotEndConnectingLiveVoice() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        fixture.controller.collapse()
        XCTAssertNotEqual(fixture.voice.state, .stopping)
        XCTAssertTrue(fixture.voice.presentation.blocksTyping)
    }

    func testCollapsedActiveVoiceTaskStatusShowsReadOnlyComposerInPassivePanel() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        fixture.controller.collapse()
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .hidden)
        XCTAssertFalse(fixture.controller.isVisible)

        fixture.session.receive(
            .turnStarted(threadId: "task", turnId: "voice-turn")
        )
        await waitForConversationMessageTransitionToSettle()
        fixture.panel.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertTrue(
            fixture.controller.surfaceSnapshot.showsComposerInteraction
        )
        XCTAssertTrue(fixture.controller.surfaceSnapshot.hasBubbleContent)
        XCTAssertFalse(fixture.panel.ignoresMouseEvents)
    }

    func testPanelKeyLossDoesNotEndConnectingLiveVoice() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .composing)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertNotEqual(fixture.voice.state, .stopping)
        XCTAssertTrue(fixture.voice.presentation.blocksTyping)
    }

    func testAppDeactivationDoesNotEndConnectingLiveVoice() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .composing)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertNotEqual(fixture.voice.state, .stopping)
        XCTAssertTrue(fixture.voice.presentation.blocksTyping)
    }

    func testControllerAnnouncesPreexistingFinalVoiceReplyOnce() async throws {
        var host: ConversationPanelVoiceHost?
        let mount = ConversationPanelVoiceMount()
        let voice = LiveVoiceCoordinator(hostFactory: { generation, _, _ in
            let created = ConversationPanelVoiceHost(generation: generation)
            host = created
            return created
        })
        voice.installMediaMount(mount)
        let service = ConversationPanelTestService(
            startedThreadIDs: ["task"],
            liveVoiceAvailability: .available
        )
        let session = makeConversationPanelSession(
            service: service,
            liveVoice: voice
        )
        await session.connect()
        XCTAssertTrue(session.startVoice())
        let generation = try XCTUnwrap(host?.generation)
        voice.consume(
            .started(threadID: "task", sessionID: nil, version: .v3),
            selectedThreadID: "task"
        )
        voice.consume(
            .sdp(threadID: "task", value: "answer"),
            selectedThreadID: "task"
        )
        voice.consumeMediaEvent(
            .peerState(generation: generation, state: .connected)
        )
        for _ in 0..<100 where voice.state != .listening(muted: false) {
            await Task.yield()
        }
        XCTAssertEqual(voice.state, .listening(muted: false))
        voice.consume(
            .transcriptDone(
                threadID: "task",
                role: .assistant,
                text: BoundedRealtimeText(
                    value: "Already final",
                    wasTruncated: false
                )
            ),
            selectedThreadID: "task"
        )

        let announcer = ConversationPanelTestAccessibilityAnnouncer()
        let controller = ConversationPanelController(
            session: session,
            accessibilityAnnouncer: announcer
        )
        defer { controller.dispose() }

        XCTAssertEqual(announcer.messages, ["Already final"])
    }

    private func makeLiveVoiceFixture() async throws -> (
        session: PetSession,
        voice: LiveVoiceCoordinator,
        controller: ConversationPanelController,
        panel: ConversationPanel
    ) {
        let mount = ConversationPanelVoiceMount()
        let voice = LiveVoiceCoordinator(hostFactory: { generation, _, _ in
            ConversationPanelVoiceHost(generation: generation)
        })
        voice.installMediaMount(mount)
        let service = ConversationPanelTestService(
            startedThreadIDs: ["task"],
            liveVoiceAvailability: .available
        )
        let session = makeConversationPanelSession(service: service, liveVoice: voice)
        await session.connect()
        let existingPanels = Set(
            NSApp.windows.compactMap { ($0 as? ConversationPanel).map(ObjectIdentifier.init) }
        )
        let controller = ConversationPanelController(session: session)
        controller.activateFromCharacter()
        XCTAssertTrue(session.startVoice())
        XCTAssertTrue(voice.presentation.blocksTyping)
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        return (session, voice, controller, panel)
    }

    func testConversationUsesSharedFloatingSurfaceMetrics() {
        XCTAssertEqual(ConversationPanelController.preferredWidth, PetSurfaceMetrics.width)
        XCTAssertEqual(ConversationPanelController.maximumHeight, PetSurfaceMetrics.maximumHeight)
    }

    func testRawRequestBlocksConversationUntilServerResolution() async {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }

        let request = PendingServerRequest(
            id: .integer(90),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "threadId": .string("task"),
                "turnId": .string("turn"),
                "command": .string("pwd"),
            ])
        )
        session.receive(.pendingRequest(request))
        controller.activateFromCharacter()
        XCTAssertFalse(controller.isVisible)

        await session.answer(request, with: .approval(.decline))
        XCTAssertTrue(session.presentationState.pendingAttentionRequests.isEmpty)
        XCTAssertEqual(session.pendingRequests, [request])
        controller.activateFromCharacter()
        XCTAssertFalse(controller.isVisible)

        session.receive(
            .requestResolved(threadId: "task", requestId: request.id)
        )
        controller.activateFromCharacter()
        XCTAssertTrue(controller.isVisible)
    }

    func testConversationPanelIsBorderlessFloatingAndCanFocusOnlyWhenNeeded() {
        let panel = ConversationPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
    }

    func testRefocusRequiresSameWaitingTaskAndKeyPanel() {
        XCTAssertTrue(
            ConversationPanelRefocusPolicy.shouldRefocus(
                surfaceState: .waiting,
                panelIsKey: true,
                submittedTaskID: "task",
                currentTaskID: "task",
                hasAttention: false,
                isDisposed: false
            )
        )

        for inputs in [
            (ConversationSurfaceState.composing, true, "task", "task", false, false),
            (.waiting, false, "task", "task", false, false),
            (.waiting, true, "task", "replacement", false, false),
            (.waiting, true, "task", "task", true, false),
            (.waiting, true, "task", "task", false, true),
        ] {
            XCTAssertFalse(
                ConversationPanelRefocusPolicy.shouldRefocus(
                    surfaceState: inputs.0,
                    panelIsKey: inputs.1,
                    submittedTaskID: inputs.2,
                    currentTaskID: inputs.3,
                    hasAttention: inputs.4,
                    isDisposed: inputs.5
                )
            )
        }
    }

    func testFocusLossCollapsesOnlyIdleTextComposition() {
        XCTAssertTrue(
            ConversationPanelFocusLossPolicy.shouldCollapse(
                surfaceState: .composing,
                voiceBlocksTyping: false
            )
        )

        for state in [
            ConversationSurfaceState.hidden,
            .passive,
            .waiting,
        ] {
            XCTAssertFalse(
                ConversationPanelFocusLossPolicy.shouldCollapse(
                    surfaceState: state,
                    voiceBlocksTyping: false
                )
            )
        }

        XCTAssertFalse(
            ConversationPanelFocusLossPolicy.shouldCollapse(
                surfaceState: .composing,
                voiceBlocksTyping: true
            )
        )
    }

    func testComposerFocusEligibilityRequiresCurrentTaskAndLiveKeyPanel() {
        XCTAssertTrue(
            ConversationComposerFocusPolicy.isEligible(
                surfaceState: .composing,
                panelIsKey: true,
                requestedTaskID: "task",
                currentTaskID: "task",
                hasAttention: false,
                isDisposed: false
            )
        )

        for inputs in [
            (ConversationSurfaceState.waiting, true, "task", "task", false, false),
            (.composing, false, "task", "task", false, false),
            (.composing, true, "task", "replacement", false, false),
            (.composing, true, "task", "task", true, false),
            (.composing, true, "task", "task", false, true),
        ] {
            XCTAssertFalse(
                ConversationComposerFocusPolicy.isEligible(
                    surfaceState: inputs.0,
                    panelIsKey: inputs.1,
                    requestedTaskID: inputs.2,
                    currentTaskID: inputs.3,
                    hasAttention: inputs.4,
                    isDisposed: inputs.5
                )
            )
        }
    }

    func testRejectedSendWithDraftLeavesWaitingDespiteExternalTurn() {
        XCTAssertTrue(
            ConversationPanelSubmissionPolicy.shouldLeaveWaiting(
                sendResult: false,
                hasDraft: true,
                isSubmitting: false,
                isTurnActive: true
            )
        )
        XCTAssertFalse(
            ConversationPanelSubmissionPolicy.shouldLeaveWaiting(
                sendResult: true,
                hasDraft: false,
                isSubmitting: false,
                isTurnActive: true
            )
        )
        XCTAssertTrue(
            ConversationPanelSubmissionPolicy.shouldLeaveWaiting(
                sendResult: true,
                hasDraft: false,
                isSubmitting: false,
                isTurnActive: false
            )
        )
        XCTAssertFalse(
            ConversationPanelSubmissionPolicy.shouldLeaveWaiting(
                sendResult: nil,
                hasDraft: true,
                isSubmitting: false,
                isTurnActive: false
            )
        )
    }

    func testOwnedTurnActivationEntersWaitingWithStopEnabled() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Keep thinking"
        let started = await session.send()
        XCTAssertTrue(started)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }

        controller.activateFromCharacter()

        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
        XCTAssertTrue(controller.surfaceSnapshot.isStopEnabled)
    }

    func testExternalActiveTurnActivationDoesNotEnterWaiting() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.receive(.turnStarted(threadId: "task", turnId: "external-turn"))
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }

        controller.activateFromCharacter()

        XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
        XCTAssertFalse(controller.surfaceSnapshot.isStopEnabled)
    }

    func testCollapseAndReopenKeepsSubmittedStopLatchedForOwnedTurn() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Keep thinking"
        let started = await session.send()
        XCTAssertTrue(started)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        controller.activateFromCharacter()

        let firstStop = try XCTUnwrap(controller.stopCurrentTurn())
        await firstStop.value
        controller.collapse()
        controller.activateFromCharacter()

        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
        XCTAssertFalse(controller.surfaceSnapshot.isStopEnabled)
        XCTAssertNil(controller.stopCurrentTurn())
        let interruptCalls = await service.interruptCallCount()
        XCTAssertEqual(interruptCalls, 1)
    }

    func testFailedStopReenablesStopForOwnedTurn() async throws {
        let service = ConversationPanelTestService(
            startedThreadIDs: ["task"],
            interruptFailures: 1
        )
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Keep thinking"
        let started = await session.send()
        XCTAssertTrue(started)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        controller.activateFromCharacter()

        let stop = try XCTUnwrap(controller.stopCurrentTurn())
        await stop.value

        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
        XCTAssertTrue(controller.surfaceSnapshot.isStopEnabled)
        let interruptCalls = await service.interruptCallCount()
        XCTAssertEqual(interruptCalls, 1)
    }

    func testPendingStopRemainsLatchedAcrossCollapseAndReopen() async throws {
        let interruptGate = ConversationPanelTestGate()
        let service = ConversationPanelTestService(
            startedThreadIDs: ["task"],
            interruptGate: interruptGate
        )
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Keep thinking"
        let started = await session.send()
        XCTAssertTrue(started)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        controller.activateFromCharacter()

        let firstStop = try XCTUnwrap(controller.stopCurrentTurn())
        await interruptGate.waitUntilEntered()
        controller.collapse()
        controller.activateFromCharacter()

        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
        XCTAssertFalse(controller.surfaceSnapshot.isStopEnabled)
        XCTAssertNil(controller.stopCurrentTurn())
        let pendingInterruptCalls = await service.interruptCallCount()
        XCTAssertEqual(pendingInterruptCalls, 1)

        await interruptGate.open()
        await firstStop.value
        let completedInterruptCalls = await service.interruptCallCount()
        XCTAssertEqual(completedInterruptCalls, 1)
    }

    func testRestoredOwnedTurnLeavesWaitingWhenItCompletes() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Keep thinking"
        let started = await session.send()
        XCTAssertTrue(started)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        controller.activateFromCharacter()

        session.receive(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )

        XCTAssertNotEqual(controller.surfaceSnapshot.state, .waiting)
    }

    func testCompletedReplyBeginsDismissalOnFocusLossOnlyWhenPersistenceIsOff() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(
            service: service,
            keepsLatestReplyVisible: false
        )
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(.agentDelta(
            threadId: "task",
            turnId: "turn",
            itemId: "message",
            delta: "Completed reply."
        ))
        await service.emit(.turnCompleted(
            threadId: "task",
            turnId: "turn",
            status: .completed,
            message: nil
        ))
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        controller.activateFromCharacter()

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: panel
        )

        XCTAssertTrue(controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testFocusLossKeepsSubmittedTurnAndWaitingControlVisible() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "First turn"
        let firstTurnStarted = await session.send()
        XCTAssertTrue(firstTurnStarted)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: "Previous reply."
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )

        let existingPanels = Set(
            NSApp.windows.compactMap {
                ($0 as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        controller.activateFromCharacter()
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        controller.activateFromCharacter()

        session.composerText = "Keep working"
        let secondTurnStarted = await session.send()
        XCTAssertTrue(secondTurnStarted)
        controller.activateFromCharacter()
        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: panel
        )

        XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testPersistenceOnPreventsFocusLossDismissal() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: true)
        defer { fixture.controller.dispose() }
        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testApplicationDeactivationDismissesCompletedReplyWhenPersistenceIsOff() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
        defer { fixture.controller.dispose() }

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )

        XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testDuplicateWindowAndApplicationFocusLossNotificationsRemainHarmless() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
        defer { fixture.controller.dispose() }

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)

        NotificationCenter.default.post(
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testStreamingReplyDoesNotDismissOnFocusLoss() async throws {
        let fixture = try await makeReplyFixture(
            keepsLatestReplyVisible: false,
            complete: false
        )
        defer { fixture.controller.dispose() }
        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testExplicitCollapseDoesNotDismissCompletedReply() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
        defer { fixture.controller.dispose() }
        fixture.controller.collapse()
        XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testReopeningConversationCancelsDismissal() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
        defer { fixture.controller.dispose() }
        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
        fixture.controller.activateFromCharacter()
        XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testEnablingPersistenceCancelsDismissal() async throws {
        let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
        defer { fixture.controller.dispose() }
        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
        fixture.session.setKeepsLatestReplyVisible(true)
        XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    }

    func testTaskReplacementClearsOldStatusBeforeThrottledDelivery() async throws {
        let service = ConversationPanelTestService(
            startedThreadIDs: ["first-task", "second-task"]
        )
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        await session.send()
        await service.emit(
            .agentDelta(
                threadId: "first-task",
                turnId: "turn",
                itemId: "message",
                delta: "Private first-task response."
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "first-task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        session.receive(
            .compatibilityError(
                threadId: "first-task",
                turnId: nil,
                message: "First-task status"
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        XCTAssertTrue(panel.isVisible)
        panel.contentView?.layoutSubtreeIfNeeded()
        let firstTaskHeight = panel.frame.height

        await session.newTask()

        XCTAssertEqual(session.threadInfo?.id, "second-task")
        panel.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThan(
            panel.frame.height,
            firstTaskHeight,
            "The new task's connecting status must immediately replace the old error status."
        )
    }

    func testPassiveShortReplyPanelIgnoresMouseEvents() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: "A short reply."
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testPassiveCompactMultilineReplyImmediatelyIgnoresMouseEvents() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: "First\nSecond\nThird\nFourth"
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(
            panel.ignoresMouseEvents,
            "A compact multiline reply must never be treated as scrollable."
        )
    }

    func testPassiveStatusOnlyPanelIgnoresMouseEvents() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.receive(
            .compatibilityError(
                threadId: "task",
                turnId: nil,
                message: "Status only"
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testPassiveLongReplyPanelAcceptsMouseEventsForScrolling() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: String(repeating: "A reply line that must scroll.\n", count: 200)
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        panel.contentView?.layoutSubtreeIfNeeded()
        let scrollView = try XCTUnwrap(
            firstDescendant(of: NSScrollView.self, in: try XCTUnwrap(panel.contentView))
        )
        XCTAssertGreaterThan(scrollView.contentView.bounds.height, 0)
        XCTAssertFalse(panel.ignoresMouseEvents)
    }

    func testComposingThenCollapsingToShortReplyIgnoresMouseEvents() async throws {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: "A short reply."
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )

        controller.activateFromCharacter()
        controller.collapse()

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testLongReplyBecomesClickThroughAfterStatusReplacementAnimation() async throws {
        let service = ConversationPanelTestService(
            startedThreadIDs: ["first-task", "second-task"]
        )
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(
            .agentDelta(
                threadId: "first-task",
                turnId: "turn",
                itemId: "message",
                delta: String(repeating: "A reply line that must scroll.\n", count: 200)
            )
        )
        await service.emit(
            .turnCompleted(
                threadId: "first-task",
                turnId: "turn",
                status: .completed,
                message: nil
            )
        )
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        XCTAssertFalse(panel.ignoresMouseEvents)

        await session.newTask()
        session.receive(
            .compatibilityError(
                threadId: "second-task",
                turnId: nil,
                message: "Status only"
            )
        )
        await waitForConversationMessageTransitionToSettle()

        XCTAssertEqual(controller.surfaceSnapshot.state, .passive)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testGatedSendDoesNotRetainDisposedConversationController() async throws {
        let gate = ConversationPanelTestGate()
        let service = ConversationPanelTestService(
            startedThreadIDs: ["task"],
            turnGate: gate
        )
        let session = makeConversationPanelSession(service: service)
        await session.connect()
        session.composerText = "Wait at the service gate"
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        var controller: ConversationPanelController? = ConversationPanelController(
            session: session
        )
        weak let weakController = controller
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        controller?.activateFromCharacter()
        panel.contentView?.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(
            firstDescendant(of: NSTextView.self, in: try XCTUnwrap(panel.contentView))
        )
        let returnEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )
        textView.keyDown(with: returnEvent)
        await gate.waitUntilEntered()
        defer { Task { await gate.open() } }

        controller?.dispose()
        controller = nil

        XCTAssertNil(
            weakController,
            "The controller must not be promoted across the service await."
        )
    }

    private func makeReplyFixture(
        keepsLatestReplyVisible: Bool,
        complete: Bool = true
    ) async throws -> (
        session: PetSession,
        controller: ConversationPanelController,
        panel: ConversationPanel
    ) {
        let service = ConversationPanelTestService(startedThreadIDs: ["task"])
        let session = makeConversationPanelSession(
            service: service,
            keepsLatestReplyVisible: keepsLatestReplyVisible
        )
        await session.connect()
        session.composerText = "Start"
        let started = await session.send()
        XCTAssertTrue(started)
        await service.emit(.agentDelta(
            threadId: "task",
            turnId: "turn",
            itemId: "message",
            delta: "Reply."
        ))
        if complete {
            await service.emit(.turnCompleted(
                threadId: "task",
                turnId: "turn",
                status: .completed,
                message: nil
            ))
        }
        let existingPanels = Set(
            NSApp.windows.compactMap { window in
                (window as? ConversationPanel).map(ObjectIdentifier.init)
            }
        )
        let controller = ConversationPanelController(session: session)
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
                !existingPanels.contains(ObjectIdentifier($0))
            }
        )
        controller.activateFromCharacter()
        return (session, controller, panel)
    }
}

@MainActor
private func makeConversationPanelSession(
    service: ConversationPanelTestService,
    keepsLatestReplyVisible: Bool = true,
    liveVoice: LiveVoiceCoordinator? = nil
) -> PetSession {
    PetSession(
        serviceFactory: { service },
        preferencesStore: ConversationPanelTestPreferencesStore(
            preferences: PetPreferences(
                selectedFolderPath: "/tmp",
                keepsLatestReplyVisible: keepsLatestReplyVisible,
                voiceDisclosureID: LiveVoiceDisclosure.currentID
            )
        ),
        liveVoice: liveVoice
    )
}

@MainActor
private func firstDescendant<View: NSView>(
    of type: View.Type,
    in root: NSView
) -> View? {
    if let match = root as? View { return match }
    for subview in root.subviews {
        if let match = firstDescendant(of: type, in: subview) { return match }
    }
    return nil
}

@MainActor
private func waitForConversationMessageTransitionToSettle() async {
    let expectation = XCTestExpectation(description: "conversation message transition settling")
    DispatchQueue.main.asyncAfter(
        deadline: .now() + (ConversationSurfaceAnimation.messageTransitionDuration * 2)
    ) {
        expectation.fulfill()
    }
    await XCTWaiter().fulfillment(of: [expectation], timeout: 1)
}

private actor ConversationPanelTestGate {
    private var isOpen = false
    private var entered = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func wait() async {
        entered = true
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        guard !isOpen else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiters = openWaiters
        openWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

private actor ConversationPanelTestService: CodexServing {
    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private var startedThreadIDs: [String]
    private let turnGate: ConversationPanelTestGate?
    private let interruptGate: ConversationPanelTestGate?
    private var interruptFailures: Int
    private var interruptCalls = 0
    private let liveVoiceAvailability: LiveVoiceAvailability

    init(
        startedThreadIDs: [String],
        turnGate: ConversationPanelTestGate? = nil,
        interruptGate: ConversationPanelTestGate? = nil,
        interruptFailures: Int = 0,
        liveVoiceAvailability: LiveVoiceAvailability = .unavailable(
            .unsupportedCodexVersion(expected: "0.145.0", detected: "test")
        )
    ) {
        self.startedThreadIDs = startedThreadIDs
        self.turnGate = turnGate
        self.interruptGate = interruptGate
        self.interruptFailures = interruptFailures
        self.liveVoiceAvailability = liveVoiceAvailability
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        self.eventHandler = eventHandler
        return ConnectionInfo(
            codexVersion: "test",
            codexHome: nil,
            userAgent: nil,
            warning: nil,
            liveVoiceAvailability: liveVoiceAvailability
        )
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] { [] }
    func listModels() async throws -> [ModelOption] { [] }

    func startThread(cwd: String) async throws -> ThreadInfo {
        let id = startedThreadIDs.removeFirst()
        return ThreadInfo(
            id: id,
            cwd: cwd,
            runtimeStatus: .idle,
            model: nil,
            sandbox: nil,
            approvalPolicy: nil
        )
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try await startThread(cwd: cwd)
    }

    func unsubscribeThread(threadId: String) async throws {}

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        if let turnGate { await turnGate.wait() }
        return TurnInfo(id: "turn")
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {}
    func interrupt(threadId: String, turnId: String) async throws {
        interruptCalls += 1
        if let interruptGate { await interruptGate.wait() }
        guard interruptFailures > 0 else { return }
        interruptFailures -= 1
        throw ConversationPanelTestError.interruptFailed
    }
    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession {
        ConversationPanelVoiceRemoteSession()
    }
    func respond(requestId: RPCID, result: JSONValue) async throws {}

    func emit(_ event: CodexEvent) async {
        await eventHandler?(event)
    }

    func disconnect() async {
        eventHandler = nil
    }

    func interruptCallCount() -> Int { interruptCalls }
}

private struct ConversationPanelVoiceRemoteSession:
    LiveVoiceRemoteSession
{
    func waitUntilStarted() async throws {}

    func admitStop() async throws {
        throw RealtimeRequestError.unavailable
    }
}

private enum ConversationPanelTestError: Error {
    case interruptFailed
}

@MainActor
private final class ConversationPanelVoiceMount: VoiceMediaViewMounting {
    func mountVoiceMediaView(_: NSView) {}
    func unmountVoiceMediaView(_: NSView) {}
}

@MainActor
private final class ConversationPanelVoiceHost: VoiceMediaHosting {
    let generation: UInt64

    init(generation: UInt64) {
        self.generation = generation
    }

    func requestOffer() async throws -> String { "offer" }
    func applyAnswer(_: String) async throws {}
    func setMuted(_: Bool) async throws {}
    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        Task { .success(()) }
    }
    func closeTransport() -> Task<Void, Never> { Task {} }
    func dispose() {}
}

private final class ConversationPanelTestPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences: PetPreferences

    init(preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}

@MainActor
private final class ConversationPanelTestAccessibilityAnnouncer:
    ConversationAccessibilityAnnouncing
{
    private(set) var messages: [String] = []

    func announce(_ message: String) {
        messages.append(message)
    }
}
