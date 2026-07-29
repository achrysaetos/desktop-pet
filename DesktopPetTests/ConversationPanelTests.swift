import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationPanelTests: XCTestCase {
    func testExplicitCollapseDoesNotEndConnectingLiveVoice() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        fixture.controller.collapse()
        XCTAssertNotEqual(fixture.voice.state, .stopping)
        XCTAssertTrue(fixture.voice.presentation.blocksTyping)
    }

    func testPanelKeyLossDoesNotEndConnectingLiveVoice() async throws {
        let fixture = try await makeLiveVoiceFixture()
        defer { fixture.controller.dispose() }

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: fixture.panel
        )
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .hidden)
        XCTAssertFalse(fixture.controller.isVisible)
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
        XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .hidden)
        XCTAssertFalse(fixture.controller.isVisible)
        XCTAssertNotEqual(fixture.voice.state, .stopping)
        XCTAssertTrue(fixture.voice.presentation.blocksTyping)
    }

    func testPassiveRetainedReplyHidesVoiceControlsWhileStatusMenuKeepsSessionAuthority() async throws {
        enum CollapseMode: CaseIterable {
            case explicit
            case focusLoss
        }

        for mode in CollapseMode.allCases {
            let fixture = try await makeListeningVoiceWithRetainedReplyFixture()
            let contentView = try XCTUnwrap(
                fixture.panel.contentViewController?.view
            )
            contentView.layoutSubtreeIfNeeded()
            let activeHeight = contentView.fittingSize.height
            let activeContent = ConversationLiveVoiceSurfaceProjection.content(
                for: ConversationLiveVoiceInputs(
                    presentation: fixture.voice.presentation,
                    connectionIsReady: fixture.session.connectionState == .connected,
                    hasTask: fixture.session.threadInfo != nil,
                    isSwitchingThread: fixture.session.isSwitchingThread,
                    isSubmittingInput: fixture.session.isSubmittingInput,
                    isTurnActive: fixture.session.isTurnActive
                )
            )
            XCTAssertEqual(activeContent.controls.map(\.action), [.mute, .end])

            switch mode {
            case .explicit:
                fixture.controller.collapse()
            case .focusLoss:
                NotificationCenter.default.post(
                    name: NSWindow.didResignKeyNotification,
                    object: fixture.panel
                )
            }

            fixture.panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(
                fixture.controller.surfaceSnapshot.state,
                .passive,
                "\(mode)"
            )
            XCTAssertTrue(fixture.panel.ignoresMouseEvents, "\(mode)")
            XCTAssertEqual(
                CharacterStatusMenuPolicy.commands(for: fixture.voice.state),
                [.openPanel, .muteVoice, .endVoice, .quit],
                "\(mode)"
            )

            await eventuallyConversationPanel {
                contentView.layoutSubtreeIfNeeded()
                return contentView.fittingSize.height < activeHeight
            }

            XCTAssertTrue(
                CharacterStatusMenuActionDispatcher.perform(
                    .muteVoice,
                    session: fixture.session
                ),
                "\(mode)"
            )
            await eventuallyConversationPanel {
                fixture.voice.state == .listening(muted: true)
            }
            XCTAssertTrue(
                CharacterStatusMenuActionDispatcher.perform(
                    .endVoice,
                    session: fixture.session
                ),
                "\(mode)"
            )
            XCTAssertEqual(fixture.voice.state, .stopping, "\(mode)")
            fixture.voice.connectionDidReset(availability: .available)
            await eventuallyConversationPanel {
                fixture.voice.state == .idle
            }
            fixture.controller.dispose()
        }
    }

    private func makeLiveVoiceFixture() async throws -> (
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
        return (voice, controller, panel)
    }

    private func makeListeningVoiceWithRetainedReplyFixture() async throws -> (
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
        let session = makeConversationPanelSession(
            service: service,
            liveVoice: voice
        )
        await session.connect()
        session.composerText = "Keep this reply visible"
        let didSend = await session.send()
        XCTAssertTrue(didSend)
        await service.emit(
            .agentDelta(
                threadId: "task",
                turnId: "turn",
                itemId: "message",
                delta: "A retained short reply."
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
        controller.activateFromCharacter()
        XCTAssertTrue(session.startVoice())
        voice.consumeMediaEvent(
            .captureStarted(generation: 1)
        )
        voice.consume(
            .started(threadID: "task", sessionID: nil, version: .v3),
            selectedThreadID: "task"
        )
        voice.consume(
            .sdp(threadID: "task", value: "answer"),
            selectedThreadID: "task"
        )
        voice.consumeMediaEvent(
            .peerState(generation: 1, state: .connected)
        )
        await eventuallyConversationPanel {
            voice.state == .listening(muted: false)
        }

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

    func testSettingsPresentationHidesConversationWithoutMutatingSurfaceState() {
        let service = ConversationPanelTestService(startedThreadIDs: [])
        let session = makeConversationPanelSession(service: service)
        let controller = ConversationPanelController(session: session)
        defer { controller.dispose() }

        controller.activateFromCharacter()
        XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
        XCTAssertTrue(controller.isVisible)

        controller.setSettingsPresented(true)
        XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
        XCTAssertFalse(controller.isVisible)

        controller.setSettingsPresented(true)
        XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
        XCTAssertFalse(controller.isVisible)

        controller.setSettingsPresented(false)
        XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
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

    func testTaskReplacementUsesASingleStatusSlotBeforeThrottledDelivery() async throws {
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
        XCTAssertEqual(
            panel.frame.height,
            firstTaskHeight,
            accuracy: 0.5,
            "Task replacement must preserve the one-status-slot height without retaining an old reply."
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
                keepsLatestReplyVisible: keepsLatestReplyVisible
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
private func eventuallyConversationPanel(
    attempts: Int = 100,
    _ condition: () -> Bool
) async {
    for _ in 0..<attempts {
        if condition() { return }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }
    XCTFail("Conversation panel condition did not become true")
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
        threadID _: String,
        offerSDP _: String
    ) async throws -> any LiveVoiceRemoteSession {
        ConversationPanelLiveVoiceRemoteSession()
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

private struct ConversationPanelLiveVoiceRemoteSession: LiveVoiceRemoteSession {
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
    private var cleanupTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?

    init(generation: UInt64) {
        self.generation = generation
    }

    func requestOffer() async throws -> String { "offer" }
    func applyAnswer(_: String) async throws {}
    func setMuted(_: Bool) async throws {}
    func stopAndDispose()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        if let cleanupTask { return cleanupTask }
        let task = Task<Result<Void, VoiceMediaHostError>, Never> {
            .success(())
        }
        cleanupTask = task
        return task
    }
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
