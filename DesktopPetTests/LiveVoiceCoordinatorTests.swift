import AppKit
import Combine
import XCTest
@testable import DesktopPet

@MainActor
final class LiveVoiceCoordinatorTests: XCTestCase {
    func testStartValidatesContextAndCreatesOneBoundedSession() {
        let invalidContexts: [(String, LiveVoiceStartContext)] = [
            (
                "disconnected",
                startContext(connectionIsReady: false)
            ),
            (
                "unavailable",
                startContext(
                    availability: .unavailable(
                        .versionCheckUnavailable(expected: "0.145.0")
                    )
                )
            ),
            ("missing thread", startContext(threadID: nil)),
            ("switching", startContext(isSwitchingThread: true)),
            ("submitting", startContext(isSubmittingInput: true)),
            ("turn active", startContext(isTurnActive: true)),
        ]

        for (name, context) in invalidContexts {
            let harness = VoiceHarness()

            XCTAssertFalse(
                harness.coordinator.start(
                    context: context,
                    remote: harness.remote
                ),
                name
            )
            XCTAssertTrue(harness.hosts.isEmpty, name)
            XCTAssertTrue(harness.remote.openRequests.isEmpty, name)
            XCTAssertTrue(harness.sleeper.activeDurations.isEmpty, name)
        }

        let harness = VoiceHarness()
        XCTAssertEqual(
            harness.coordinator.state,
            .unavailable(.notConnected)
        )
        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        XCTAssertEqual(harness.coordinator.state, .requestingPermission)
        XCTAssertEqual(harness.hosts.map(\.generation), [1])
        XCTAssertFalse(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        harness.hosts[0].offer.fail(VoiceMediaHostError.invalidOffer)
    }

    func testStartupRequiresEveryMilestoneAndCancelsAbsoluteDeadline() async {
        let deadlineScheduled = expectation(description: "absolute deadline")
        let remoteOpened = expectation(description: "remote admitted")
        let answerApplied = expectation(description: "answer applied")
        let harness = VoiceHarness(offerSDP: "offer")
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                deadlineScheduled.fulfill()
            }
        }
        harness.remote.onOpen = { remoteOpened.fulfill() }

        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        host.onApplyAnswer = { answerApplied.fulfill() }

        await fulfillment(
            of: [deadlineScheduled, remoteOpened],
            timeout: 1
        )
        XCTAssertEqual(harness.coordinator.state, .requestingPermission)

        harness.coordinator.consumeMediaEvent(
            .captureStarted(generation: 1)
        )
        harness.coordinator.consume(
            .started(
                threadID: "thread-1",
                sessionID: "thread-1",
                version: .v3
            ),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consumeMediaEvent(
            .peerState(generation: 1, state: .connected)
        )

        await fulfillment(of: [answerApplied], timeout: 1)
        let listening = stateExpectation(
            .listening(muted: false),
            coordinator: harness.coordinator
        )
        host.answer.succeed(())
        await fulfillment(of: [listening.expectation], timeout: 1)
        withExtendedLifetime(listening.observation) {}

        XCTAssertTrue(harness.sleeper.activeDurations.isEmpty)
        XCTAssertEqual(harness.remote.openRequests.count, 1)
        XCTAssertEqual(host.applyAnswerRequests, ["answer"])
    }

    func testStartupDeadlineEndsNeverReadyMediaHost() async {
        let deadlineScheduled = expectation(description: "absolute deadline")
        let remoteOpened = expectation(description: "remote admitted")
        let harness = VoiceHarness(
            offerSDP: "offer",
            startResponseIsPending: true
        )
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                deadlineScheduled.fulfill()
            }
        }
        harness.remote.onOpen = { remoteOpened.fulfill() }

        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )

        await fulfillment(of: [deadlineScheduled, remoteOpened], timeout: 1)
        guard harness.sleeper.activeDurations.contains(.seconds(20)) else {
            harness.coordinator.end(reason: .user)
            harness.remote.session.started.fail(CancellationError())
            return
        }
        let localDisposed = expectation(description: "local disposed")
        let remoteStopped = expectation(description: "remote stopped")
        harness.hosts[0].onDispose = { localDisposed.fulfill() }
        harness.remote.session.onStop = { remoteStopped.fulfill() }
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(20)))

        await fulfillment(
            of: [localDisposed, remoteStopped],
            timeout: 1,
            enforceOrder: true
        )
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected terminal startup failure")
        }
        XCTAssertEqual(failure.retryGate, .allowed)
        XCTAssertEqual(harness.hosts[0].disposeCount, 1)
        XCTAssertEqual(harness.remote.openRequests.count, 1)
        XCTAssertEqual(harness.remote.session.stopCount, 1)
        harness.remote.session.started.fail(CancellationError())
    }

    func testStartupDeadlineReleasesCaptureWhenNoCaptureEventArrives() async {
        let deadlineScheduled = expectation(description: "absolute deadline")
        let harness = VoiceHarness()
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                deadlineScheduled.fulfill()
            }
        }

        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]

        await fulfillment(of: [deadlineScheduled], timeout: 1)
        guard harness.sleeper.activeDurations.contains(.seconds(20)) else {
            host.offer.fail(VoiceMediaHostError.staleGeneration)
            return
        }
        let localDisposed = expectation(description: "local disposed")
        host.onDispose = { localDisposed.fulfill() }
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(20)))
        await fulfillment(of: [localDisposed], timeout: 1)
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected terminal startup failure")
        }
        XCTAssertEqual(failure.retryGate, .allowed)
        XCTAssertEqual(host.stopLocalMediaCount, 1)
        XCTAssertEqual(host.disposeCount, 1)
        XCTAssertTrue(harness.remote.openRequests.isEmpty)

        host.offer.succeed("late-offer")
        XCTAssertTrue(harness.remote.openRequests.isEmpty)
    }

    func testStartupDeadlineSettlesSuspendedAdmissionAndStopsLateSessionOnce() async {
        let startupDeadlineScheduled = expectation(
            description: "startup deadline scheduled"
        )
        let stopDeadlineScheduled = expectation(
            description: "stop deadline scheduled"
        )
        let admissionEntered = expectation(description: "admission entered")
        let localDisposed = expectation(description: "local disposed")
        let remoteStopped = expectation(description: "late remote stopped")
        let harness = VoiceHarness(
            offerSDP: "offer",
            admissionIsPending: true
        )
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                startupDeadlineScheduled.fulfill()
            } else if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }
        harness.remote.onOpen = { admissionEntered.fulfill() }
        harness.remote.session.onStop = { remoteStopped.fulfill() }

        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        host.onDispose = { localDisposed.fulfill() }
        await fulfillment(
            of: [startupDeadlineScheduled, admissionEntered],
            timeout: 1
        )

        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(20)))
        await fulfillment(of: [localDisposed], timeout: 1)
        await fulfillment(of: [stopDeadlineScheduled], timeout: 1)

        guard harness.sleeper.activeDurations.contains(.seconds(2)) else {
            XCTFail("The complete remote teardown phase was not bounded")
            harness.remote.admission.succeed(())
            await fulfillment(of: [remoteStopped], timeout: 1)
            harness.coordinator.consume(
                .closed(threadID: "thread-1", reason: .requested),
                selectedThreadID: "thread-1"
            )
            await harness.coordinator.waitForRemoteTeardown()
            return
        }

        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected terminal startup failure")
        }
        XCTAssertEqual(failure.retryGate, .reconnectRequired)
        XCTAssertEqual(host.stopLocalMediaCount, 1)
        XCTAssertEqual(host.disposeCount, 1)
        XCTAssertEqual(harness.remote.session.stopCount, 0)

        harness.remote.admission.succeed(())
        await fulfillment(of: [remoteStopped], timeout: 1)

        XCTAssertEqual(harness.remote.session.stopCount, 1)
        XCTAssertEqual(harness.coordinator.state, .failed(failure))
    }

    func testEndDuringSuspendedAdmissionDisposesLocalBeforeExactlyOneRemoteStop() async {
        let admissionEntered = expectation(description: "admission entered")
        let localDisposed = expectation(description: "local disposed")
        let remoteStopped = expectation(description: "remote stopped")
        let effects = VoiceEffects()
        let harness = VoiceHarness(
            offerSDP: "offer",
            admissionIsPending: true,
            localStopIsPending: true,
            effects: effects
        )
        harness.remote.onOpen = { admissionEntered.fulfill() }
        harness.remote.session.onStop = { remoteStopped.fulfill() }

        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        harness.hosts[0].onDispose = { localDisposed.fulfill() }
        await fulfillment(of: [admissionEntered], timeout: 1)

        harness.coordinator.end(reason: .user)
        await fulfillment(of: [localDisposed], timeout: 1)
        XCTAssertEqual(harness.remote.session.stopCount, 0)

        harness.remote.admission.succeed(())
        XCTAssertEqual(harness.remote.session.stopCount, 0)
        harness.hosts[0].localStop.succeed(.success(()))
        await fulfillment(of: [remoteStopped], timeout: 1)
        XCTAssertEqual(
            effects.values.filter { $0 == .remoteStop }.count,
            1
        )
        XCTAssertLessThan(
            try XCTUnwrap(effects.values.firstIndex(of: .localDispose)),
            try XCTUnwrap(effects.values.firstIndex(of: .remoteStop))
        )

        harness.coordinator.end(reason: .user)
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await harness.coordinator.waitForRemoteTeardown()

        XCTAssertEqual(harness.remote.session.stopCount, 1)
        XCTAssertEqual(harness.hosts[0].stopLocalMediaCount, 1)
        XCTAssertEqual(harness.hosts[0].disposeCount, 1)
        XCTAssertEqual(harness.coordinator.state, .idle)
    }

    func testMuteCommitsAfterSuccessAndFailureEndsOnlyVoice() async {
        let harness = VoiceHarness(offerSDP: "offer")
        let host = await enterListening(harness)
        let muted = stateExpectation(
            .listening(muted: true),
            coordinator: harness.coordinator
        )

        XCTAssertTrue(harness.coordinator.setMuted(true))
        XCTAssertEqual(harness.coordinator.state, .listening(muted: false))
        XCTAssertFalse(harness.coordinator.setMuted(true))
        host.mute.succeed(())
        await fulfillment(of: [muted.expectation], timeout: 1)
        withExtendedLifetime(muted.observation) {}
        XCTAssertEqual(host.muteRequests, [true])

        let failingHarness = VoiceHarness(offerSDP: "offer")
        let failingHost = await enterListening(failingHarness)
        let remoteStopped = expectation(description: "remote stopped")
        failingHarness.remote.session.onStop = {
            remoteStopped.fulfill()
        }
        XCTAssertTrue(failingHarness.coordinator.setMuted(true))
        failingHost.mute.fail(
            VoiceMediaHostError.javascript(operation: "mute")
        )
        await fulfillment(of: [remoteStopped], timeout: 1)
        failingHarness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await failingHarness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = failingHarness.coordinator.state else {
            return XCTFail("Expected a voice-local failure")
        }
        XCTAssertEqual(failure.retryGate, .allowed)
    }

    func testEndIsIdempotentAndRequestedCloseReturnsToIdle() async {
        let effects = VoiceEffects()
        let harness = VoiceHarness(offerSDP: "offer", effects: effects)
        _ = await enterListening(harness)
        let remoteStopped = expectation(description: "remote stopped")
        harness.remote.session.onStop = { remoteStopped.fulfill() }

        harness.coordinator.end(reason: .user)
        harness.coordinator.end(reason: .selectionChange)
        XCTAssertEqual(harness.coordinator.state, .stopping)
        await fulfillment(of: [remoteStopped], timeout: 1)
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await harness.coordinator.waitForRemoteTeardown()

        XCTAssertEqual(harness.coordinator.state, .idle)
        XCTAssertEqual(harness.hosts[0].stopLocalMediaCount, 1)
        XCTAssertEqual(harness.hosts[0].disposeCount, 1)
        XCTAssertEqual(harness.remote.session.stopCount, 1)
        XCTAssertLessThan(
            try XCTUnwrap(effects.values.firstIndex(of: .localDispose)),
            try XCTUnwrap(effects.values.firstIndex(of: .remoteStop))
        )
    }

    func testStopDeadlineRequiresReconnectAndLateCloseCannotDowngrade() async {
        let stopDeadlineScheduled = expectation(description: "stop deadline")
        let harness = VoiceHarness(offerSDP: "offer")
        _ = await enterListening(harness)
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }

        harness.coordinator.end(reason: .user)
        await fulfillment(of: [stopDeadlineScheduled], timeout: 1)
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        await harness.coordinator.waitForRemoteTeardown()

        let expected = VoiceFailure(
            message: "Live Voice remote state is unknown; reconnect before retrying.",
            retryGate: .reconnectRequired
        )
        XCTAssertEqual(harness.coordinator.state, .failed(expected))
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        XCTAssertEqual(harness.coordinator.state, .failed(expected))
        XCTAssertFalse(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
    }

    func testRequestedCloseBeforeStopAdmissionDoesNotSettleTeardown() async {
        let stopAttempted = expectation(description: "stop admission attempted")
        let stopDeadlineScheduled = expectation(description: "stop deadline")
        let harness = VoiceHarness(
            offerSDP: "offer",
            remoteStopAdmissionIsPending: true
        )
        _ = await enterListening(harness)
        harness.remote.session.onStopAttempt = { stopAttempted.fulfill() }
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }

        harness.coordinator.end(reason: .user)
        await fulfillment(of: [stopAttempted], timeout: 1)
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await fulfillment(of: [stopDeadlineScheduled], timeout: 1)
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected reconnect-required failure")
        }
        XCTAssertEqual(failure.retryGate, .reconnectRequired)
        XCTAssertEqual(harness.remote.session.stopCount, 0)
    }

    func testTeardownDeadlineSettlesWhenRemoteStopHangs() async {
        let remoteStopStarted = expectation(description: "remote stop started")
        let stopDeadlineScheduled = expectation(
            description: "stop deadline scheduled"
        )
        let harness = VoiceHarness(
            offerSDP: "offer",
            remoteStopIsPending: true
        )
        _ = await enterListening(harness)
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }
        harness.remote.session.onStop = { remoteStopStarted.fulfill() }

        harness.coordinator.end(reason: .user)
        await fulfillment(of: [remoteStopStarted], timeout: 1)
        await fulfillment(of: [stopDeadlineScheduled], timeout: 1)

        guard harness.sleeper.activeDurations.contains(.seconds(2)) else {
            XCTFail("The remote stop call was not bounded")
            harness.remote.session.stopped.succeed(())
            harness.coordinator.consume(
                .closed(threadID: "thread-1", reason: .requested),
                selectedThreadID: "thread-1"
            )
            await harness.coordinator.waitForRemoteTeardown()
            return
        }

        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected unknown remote-state failure")
        }
        XCTAssertEqual(failure.retryGate, .reconnectRequired)
        XCTAssertEqual(harness.hosts[0].stopLocalMediaCount, 1)
        XCTAssertEqual(harness.hosts[0].disposeCount, 1)
        XCTAssertEqual(harness.remote.session.stopCount, 1)

        harness.remote.session.stopped.succeed(())
        XCTAssertEqual(harness.remote.session.stopCount, 1)
        XCTAssertEqual(harness.coordinator.state, .failed(failure))
    }

    func testStopDeadlineReleasesHostWhileLateAdmissionStillGetsOneStop() async {
        let admissionEntered = expectation(description: "admission entered")
        let startupDeadlineScheduled = expectation(description: "startup deadline")
        let stopDeadlineScheduled = expectation(description: "stop deadline")
        let lateStop = expectation(description: "late stop admitted")
        let harness = VoiceHarness(offerSDP: "offer", admissionIsPending: true)
        harness.remote.onOpen = { admissionEntered.fulfill() }
        harness.remote.session.onStop = { lateStop.fulfill() }
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                startupDeadlineScheduled.fulfill()
            } else if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }

        XCTAssertTrue(harness.coordinator.start(context: startContext(), remote: harness.remote))
        await fulfillment(of: [admissionEntered, startupDeadlineScheduled], timeout: 1)
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(20)))
        await fulfillment(of: [stopDeadlineScheduled], timeout: 1)
        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        await harness.coordinator.waitForRemoteTeardown()

        weak var releasedHost = harness.hosts[0]
        harness.releaseHosts()
        XCTAssertNil(releasedHost)

        harness.remote.admission.succeed(())
        await fulfillment(of: [lateStop], timeout: 1)
        XCTAssertEqual(harness.remote.session.stopCount, 1)
    }

    func testDeinitLeavesOwnedTeardownDeadlineAndRemoteCleanupAlone() async {
        let remoteStopStarted = expectation(description: "remote stop started")
        let stopDeadlineScheduled = expectation(
            description: "stop deadline scheduled"
        )
        let stopDeadlineCancelled = expectation(
            description: "stop deadline cancelled"
        )
        stopDeadlineCancelled.isInverted = true
        let harness = VoiceHarness(offerSDP: "offer")
        _ = await enterListening(harness)
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(2) {
                stopDeadlineScheduled.fulfill()
            }
        }
        harness.sleeper.onCancel = { duration in
            if duration == .seconds(2) {
                stopDeadlineCancelled.fulfill()
            }
        }
        harness.remote.session.onStop = { remoteStopStarted.fulfill() }

        weak var coordinator = harness.coordinator
        harness.coordinator.end(reason: .user)
        await fulfillment(
            of: [remoteStopStarted, stopDeadlineScheduled],
            timeout: 1
        )

        harness.releaseCoordinator()
        XCTAssertNil(coordinator)
        coordinator = nil
        await fulfillment(of: [stopDeadlineCancelled], timeout: 0.1)

        XCTAssertTrue(harness.sleeper.fireFirst(duration: .seconds(2)))
        XCTAssertEqual(harness.remote.session.stopCount, 1)
    }

    func testOnlyCloseAfterMatchingRemoteStopClearsReconnectFence() async {
        let uncorrelatedReasons: [RealtimeCloseReason] = [
            .requested,
            .transportClosed,
            .error,
            .other,
        ]

        for reason in uncorrelatedReasons {
            let remoteStopStarted = expectation(
                description: "remote stop started for \(reason)"
            )
            let stopDeadlineScheduled = expectation(
                description: "stop deadline scheduled for \(reason)"
            )
            let harness = VoiceHarness(offerSDP: "offer")
            _ = await enterListening(harness)
            harness.sleeper.onSleep = { duration in
                if duration == .seconds(2) {
                    stopDeadlineScheduled.fulfill()
                }
            }
            harness.remote.session.onStop = {
                remoteStopStarted.fulfill()
            }

            harness.coordinator.end(reason: .user)
            harness.coordinator.consume(
                .closed(threadID: "thread-1", reason: reason),
                selectedThreadID: "thread-1"
            )
            await fulfillment(of: [remoteStopStarted], timeout: 1)
            await fulfillment(of: [stopDeadlineScheduled], timeout: 1)

            guard harness.sleeper.activeDurations.contains(.seconds(2)) else {
                XCTFail("\(reason) incorrectly cleared the reconnect fence")
                await harness.coordinator.waitForRemoteTeardown()
                continue
            }

            XCTAssertTrue(
                harness.sleeper.fireFirst(duration: .seconds(2)),
                "\(reason)"
            )
            await harness.coordinator.waitForRemoteTeardown()

            guard case let .failed(failure) = harness.coordinator.state else {
                XCTFail("Expected reconnect failure for \(reason)")
                continue
            }
            XCTAssertEqual(
                failure.retryGate,
                .reconnectRequired,
                "\(reason)"
            )
        }
    }

    func testProtocolFailureRequiresReconnectUntilConnectionReset() async {
        let harness = VoiceHarness(offerSDP: "offer")
        _ = await enterListening(harness)
        let remoteStopped = expectation(description: "remote stopped")
        harness.remote.session.onStop = { remoteStopped.fulfill() }

        harness.coordinator.consumeProtocolError(
            threadID: "thread-1",
            message: "bad\u{0000} protocol"
        )
        await fulfillment(of: [remoteStopped], timeout: 1)
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await harness.coordinator.waitForRemoteTeardown()

        guard case let .failed(failure) = harness.coordinator.state else {
            return XCTFail("Expected protocol failure")
        }
        XCTAssertEqual(failure.message, "bad protocol")
        XCTAssertEqual(failure.retryGate, .reconnectRequired)
        XCTAssertFalse(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )

        harness.coordinator.connectionDidReset(availability: .available)
        XCTAssertEqual(harness.coordinator.state, .idle)
    }

    func testConnectionResetPreservesLocalMediaReleaseFailure() async {
        let remoteStopStarted = expectation(description: "remote stop started")
        let harness = VoiceHarness(
            offerSDP: "offer",
            localStopIsPending: true
        )
        _ = await enterListening(harness)
        harness.remote.session.onStop = { remoteStopStarted.fulfill() }

        harness.coordinator.connectionDidReset(availability: .available)
        harness.hosts[0].localStop.succeed(
            .failure(.captureDidNotRelease)
        )
        await fulfillment(of: [remoteStopStarted], timeout: 1)
        await harness.coordinator.waitForRemoteTeardown()

        XCTAssertEqual(
            harness.coordinator.state,
            .failed(
                VoiceFailure(
                    message:
                        "Microphone capture did not release before the cleanup deadline.",
                    retryGate: .allowed
                )
            )
        )
        XCTAssertEqual(harness.hosts[0].stopLocalMediaCount, 1)
        XCTAssertEqual(harness.hosts[0].disposeCount, 1)
        XCTAssertEqual(harness.remote.session.stopCount, 1)
    }

    func testLocalMediaReleaseFailurePreservesStrongestRetryGate() async {
        let remoteStopStarted = expectation(description: "remote stop started")
        let harness = VoiceHarness(
            offerSDP: "offer",
            localStopIsPending: true
        )
        _ = await enterListening(harness)
        harness.remote.session.onStop = { remoteStopStarted.fulfill() }

        harness.coordinator.consumeProtocolError(
            threadID: "thread-1",
            message: "protocol mismatch"
        )
        harness.hosts[0].localStop.succeed(
            .failure(.captureDidNotRelease)
        )
        await fulfillment(of: [remoteStopStarted], timeout: 1)
        harness.coordinator.consume(
            .closed(threadID: "thread-1", reason: .requested),
            selectedThreadID: "thread-1"
        )
        await harness.coordinator.waitForRemoteTeardown()

        XCTAssertEqual(
            harness.coordinator.state,
            .failed(
                VoiceFailure(
                    message:
                        "Microphone capture did not release before the cleanup deadline.",
                    retryGate: .reconnectRequired
                )
            )
        )
    }

    private func enterListening(
        _ harness: VoiceHarness
    ) async -> TestVoiceMediaHost {
        let deadlineScheduled = expectation(description: "deadline scheduled")
        let remoteOpened = expectation(description: "remote opened")
        let answerApplied = expectation(description: "answer applied")
        harness.sleeper.onSleep = { duration in
            if duration == .seconds(20) {
                deadlineScheduled.fulfill()
            }
        }
        harness.remote.onOpen = { remoteOpened.fulfill() }
        XCTAssertTrue(
            harness.coordinator.start(
                context: startContext(),
                remote: harness.remote
            )
        )
        let host = harness.hosts[0]
        host.onApplyAnswer = { answerApplied.fulfill() }
        harness.coordinator.consumeMediaEvent(
            .captureStarted(generation: host.generation)
        )
        await fulfillment(
            of: [deadlineScheduled, remoteOpened],
            timeout: 1
        )
        harness.coordinator.consume(
            .started(
                threadID: "thread-1",
                sessionID: nil,
                version: .v3
            ),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consume(
            .sdp(threadID: "thread-1", value: "answer"),
            selectedThreadID: "thread-1"
        )
        harness.coordinator.consumeMediaEvent(
            .peerState(
                generation: host.generation,
                state: .connected
            )
        )
        await fulfillment(of: [answerApplied], timeout: 1)
        let listening = stateExpectation(
            .listening(muted: false),
            coordinator: harness.coordinator
        )
        host.answer.succeed(())
        await fulfillment(of: [listening.expectation], timeout: 1)
        withExtendedLifetime(listening.observation) {}
        return host
    }
}

private func startContext(
    connectionIsReady: Bool = true,
    availability: LiveVoiceAvailability = .available,
    threadID: String? = "thread-1",
    isSwitchingThread: Bool = false,
    isSubmittingInput: Bool = false,
    isTurnActive: Bool = false
) -> LiveVoiceStartContext {
    LiveVoiceStartContext(
        connectionIsReady: connectionIsReady,
        availability: availability,
        threadID: threadID,
        isSwitchingThread: isSwitchingThread,
        isSubmittingInput: isSubmittingInput,
        isTurnActive: isTurnActive
    )
}

@MainActor
private func stateExpectation(
    _ expected: LiveVoiceState,
    coordinator: LiveVoiceCoordinator
) -> (expectation: XCTestExpectation, observation: AnyCancellable) {
    let expectation = XCTestExpectation(
        description: "state becomes \(expected)"
    )
    expectation.assertForOverFulfill = false
    let observation = coordinator.$presentation
        .map(\.state)
        .removeDuplicates()
        .sink { state in
            if state == expected {
                expectation.fulfill()
            }
        }
    return (expectation, observation)
}

private enum VoiceEffect: Equatable {
    case localStop
    case localDispose
    case remoteStop
}

@MainActor
private final class VoiceEffects {
    private(set) var values: [VoiceEffect] = []

    func record(_ effect: VoiceEffect) {
        values.append(effect)
    }
}

@MainActor
private final class VoiceHarness {
    let mount = TestVoiceMediaMount()
    let sleeper = TestVoiceSleeper()
    let remote: TestLiveVoiceRemote
    private let offerSDP: String?
    private let localStopIsPending: Bool
    private let effects: VoiceEffects?
    private(set) var hosts: [TestVoiceMediaHost] = []
    private var storedCoordinator: LiveVoiceCoordinator?

    init(
        offerSDP: String? = nil,
        admissionIsPending: Bool = false,
        startResponseIsPending: Bool = false,
        remoteStopAdmissionIsPending: Bool = false,
        remoteStopIsPending: Bool = false,
        localStopIsPending: Bool = false,
        effects: VoiceEffects? = nil
    ) {
        self.offerSDP = offerSDP
        self.localStopIsPending = localStopIsPending
        self.effects = effects
        remote = TestLiveVoiceRemote(
            admissionIsPending: admissionIsPending,
            startResponseIsPending: startResponseIsPending,
            remoteStopAdmissionIsPending: remoteStopAdmissionIsPending,
            remoteStopIsPending: remoteStopIsPending,
            effects: effects
        )
    }

    var coordinator: LiveVoiceCoordinator {
        if let storedCoordinator {
            return storedCoordinator
        }
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { [unowned self] generation, mount, handler in
                let host = TestVoiceMediaHost(
                    generation: generation,
                    mount: mount,
                    eventHandler: handler,
                    offerSDP: offerSDP,
                    localStopIsPending: localStopIsPending,
                    effects: effects
                )
                hosts.append(host)
                return host
            },
            sleeper: sleeper,
            negotiationTimeout: .seconds(20),
            stopTimeout: .seconds(2)
        )
        coordinator.installMediaMount(mount)
        storedCoordinator = coordinator
        return coordinator
    }

    func releaseCoordinator() {
        storedCoordinator = nil
    }

    func releaseHosts() {
        hosts.removeAll()
    }
}

@MainActor
private final class TestVoiceMediaMount: VoiceMediaViewMounting {
    private(set) var mounted: [NSView] = []
    private(set) var unmounted: [NSView] = []

    func mountVoiceMediaView(_ view: NSView) {
        mounted.append(view)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        unmounted.append(view)
    }
}

@MainActor
private final class TestVoiceMediaHost: VoiceMediaHosting {
    let generation: UInt64
    let offer = AsyncGate<String>()
    let answer = AsyncGate<Void>()
    let mute = AsyncGate<Void>()
    let localStop = AsyncGate<Result<Void, VoiceMediaHostError>>()
    let close = AsyncGate<Void>()

    var onApplyAnswer: (() -> Void)?
    var onDispose: (() -> Void)?
    private(set) var requestOfferCount = 0
    private(set) var applyAnswerRequests: [String] = []
    private(set) var muteRequests: [Bool] = []
    private(set) var stopLocalMediaCount = 0
    private(set) var closeTransportCount = 0
    private(set) var disposeCount = 0

    private let mediaView = NSView()
    private weak var mount: (any VoiceMediaViewMounting)?
    private let effects: VoiceEffects?
    private var localStopTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?

    init(
        generation: UInt64,
        mount: any VoiceMediaViewMounting,
        eventHandler _: @escaping VoiceWebViewHost.EventHandler,
        offerSDP: String?,
        localStopIsPending: Bool,
        effects: VoiceEffects?
    ) {
        self.generation = generation
        self.mount = mount
        self.effects = effects
        mount.mountVoiceMediaView(mediaView)
        if let offerSDP {
            offer.succeed(offerSDP)
        }
        answer.succeed(())
        if !localStopIsPending {
            localStop.succeed(.success(()))
        }
        close.succeed(())
    }

    func requestOffer() async throws -> String {
        requestOfferCount += 1
        return try await offer.wait()
    }

    func applyAnswer(_ sdp: String) async throws {
        applyAnswerRequests.append(sdp)
        onApplyAnswer?()
        try await answer.wait()
    }

    func setMuted(_ muted: Bool) async throws {
        muteRequests.append(muted)
        try await mute.wait()
    }

    func stopAndDispose()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        if let localStopTask { return localStopTask }
        stopLocalMediaCount += 1
        effects?.record(.localStop)
        disposeOnce()
        closeTransportCount += 1
        let task = Task { @MainActor [localStop, close] in
            let localResult: Result<Void, VoiceMediaHostError>
            do {
                localResult = try await localStop.wait()
            } catch {
                localResult = .failure(.resourceUnavailable)
            }
            _ = try? await close.wait()
            return localResult
        }
        localStopTask = task
        return task
    }

    private func disposeOnce() {
        guard disposeCount == 0 else { return }
        disposeCount = 1
        effects?.record(.localDispose)
        mount?.unmountVoiceMediaView(mediaView)
        onDispose?()
    }
}

@MainActor
private final class TestLiveVoiceRemote: LiveVoiceRemoteServing {
    let admission = AsyncGate<Void>()
    let session: TestLiveVoiceRemoteSession
    var onOpen: (() -> Void)?
    private(set) var openRequests:
        [(threadID: String, offerSDP: String)] = []

    init(
        admissionIsPending: Bool,
        startResponseIsPending: Bool,
        remoteStopAdmissionIsPending: Bool,
        remoteStopIsPending: Bool,
        effects: VoiceEffects?
    ) {
        session = TestLiveVoiceRemoteSession(
            startResponseIsPending: startResponseIsPending,
            remoteStopAdmissionIsPending: remoteStopAdmissionIsPending,
            remoteStopIsPending: remoteStopIsPending,
            effects: effects
        )
        if !admissionIsPending {
            admission.succeed(())
        }
    }

    func openRealtime(
        threadID: String,
        offerSDP: String
    ) async throws -> any LiveVoiceRemoteSession {
        openRequests.append((threadID, offerSDP))
        onOpen?()
        try await admission.wait()
        return session
    }
}

@MainActor
private final class TestLiveVoiceRemoteSession: LiveVoiceRemoteSession {
    let started = AsyncGate<Void>()
    let stopAdmission = AsyncGate<Void>()
    let stopped = AsyncGate<Void>()
    var onStop: (() -> Void)?
    var onStopAttempt: (() -> Void)?
    private let effects: VoiceEffects?
    private(set) var stopCount = 0

    init(
        startResponseIsPending: Bool,
        remoteStopAdmissionIsPending: Bool,
        remoteStopIsPending: Bool,
        effects: VoiceEffects?
    ) {
        self.effects = effects
        if !startResponseIsPending {
            started.succeed(())
        }
        if !remoteStopAdmissionIsPending {
            stopAdmission.succeed(())
        }
        if !remoteStopIsPending {
            stopped.succeed(())
        }
    }

    func waitUntilStarted() async throws {
        try await started.wait()
    }

    func admitStop() async throws {
        onStopAttempt?()
        try await stopAdmission.wait()
        stopCount += 1
        effects?.record(.remoteStop)
        onStop?()
        try await stopped.wait()
    }
}

@MainActor
private final class TestVoiceSleeper: LiveVoiceSleeping {
    private struct Request {
        let id: UInt64
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    var onSleep: ((Duration) -> Void)?
    var onCancel: ((Duration) -> Void)?
    private var nextID: UInt64 = 0
    private var requests: [Request] = []

    var activeDurations: [Duration] {
        requests.map(\.duration)
    }

    func sleep(for duration: Duration) async throws {
        nextID &+= 1
        let id = nextID
        onSleep?(duration)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                requests.append(
                    Request(
                        id: id,
                        duration: duration,
                        continuation: continuation
                    )
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(id: id)
            }
        }
    }

    @discardableResult
    func fireFirst(duration: Duration) -> Bool {
        guard let index = requests.firstIndex(
            where: { $0.duration == duration }
        ) else { return false }
        let request = requests.remove(at: index)
        request.continuation.resume()
        return true
    }

    private func cancel(id: UInt64) {
        guard let index = requests.firstIndex(
            where: { $0.id == id }
        ) else { return }
        let request = requests.remove(at: index)
        onCancel?(request.duration)
        request.continuation.resume(throwing: CancellationError())
    }
}

@MainActor
private final class AsyncGate<Value: Sendable> {
    private enum Outcome {
        case success(Value)
        case failure(any Error)
    }

    private var outcome: Outcome?
    private var continuation:
        CheckedContinuation<Value, any Error>?
    private var cancellationRequested = false

    func wait() async throws -> Value {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation {
                continuation in
                if let outcome {
                    self.outcome = nil
                    resume(continuation, with: outcome)
                } else if cancellationRequested {
                    continuation.resume(throwing: CancellationError())
                } else {
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    func succeed(_ value: Value) {
        settle(.success(value))
    }

    func fail(_ error: any Error) {
        settle(.failure(error))
    }

    private func settle(_ outcome: Outcome) {
        guard let continuation else {
            self.outcome = outcome
            return
        }
        self.continuation = nil
        resume(continuation, with: outcome)
    }

    private func cancel() {
        cancellationRequested = true
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: CancellationError())
    }

    private func resume(
        _ continuation: CheckedContinuation<Value, any Error>,
        with outcome: Outcome
    ) {
        switch outcome {
        case let .success(value):
            continuation.resume(returning: value)
        case let .failure(error):
            continuation.resume(throwing: error)
        }
    }
}
