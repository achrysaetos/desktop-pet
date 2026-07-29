import XCTest
@testable import DesktopPet

@MainActor
final class ConversationLiveVoiceControlsTests: XCTestCase {
    func testMicrophoneControlsCoverEveryLiveVoiceState() {
        XCTAssertEqual(
            microphone(.idle),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: true,
                help: "Start a live voice conversation."
            )
        )

        XCTAssertEqual(
            microphone(
                .unavailable(.notConnected),
                eligibility: .unavailable(.notConnected)
            ),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: false,
                help: "Connect to Codex to use Live Voice."
            )
        )

        let blockedCases: [(VoiceStartEligibility, String)] = [
            (.blocked("Choose a task before starting Live Voice."), "Choose a task before starting Live Voice."),
            (.blocked("Wait for the active task to finish before starting Live Voice."), "Wait for the active task to finish before starting Live Voice."),
            (.blocked("Wait for the task switch to finish before starting Live Voice."), "Wait for the task switch to finish before starting Live Voice."),
            (.blocked("Wait for Desktop Pet to finish preparing before starting Live Voice."), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
        ]
        for (eligibility, help) in blockedCases {
            let control = microphone(.idle, eligibility: eligibility)
            XCTAssertEqual(control.help, help)
            XCTAssertFalse(control.isEnabled)
        }

        for state in [LiveVoiceState.requestingPermission, .connecting] {
            XCTAssertEqual(
                microphone(state).label,
                "End Voice"
            )
        }

        XCTAssertEqual(
            microphone(.listening(muted: false)).label,
            "Mute"
        )
        XCTAssertEqual(
            microphone(.speaking(muted: true)).label,
            "Unmute"
        )
        XCTAssertEqual(
            microphone(.stopping),
            ConversationLiveVoiceControl(
                action: .end,
                label: "Stopping",
                systemImage: "stop.circle.fill",
                isEnabled: false,
                help: "Live Voice is stopping."
            )
        )
    }

    func testActiveControlsOfferOnlyVoiceActionsAndGateRetry() {
        XCTAssertEqual(
            activeControls(.requestingPermission),
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            activeControls(.connecting),
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            activeControls(.listening(muted: false)),
            [muteControl(), endControl(enabled: true)]
        )
        XCTAssertEqual(
            activeControls(.speaking(muted: true)),
            [unmuteControl(), endControl(enabled: true)]
        )
        XCTAssertEqual(
            activeControls(.stopping),
            [endControl(enabled: false)]
        )
        XCTAssertTrue(activeControls(.idle).isEmpty)
        XCTAssertTrue(activeControls(.unavailable(.notConnected)).isEmpty)

        let retry = LiveVoiceState.failed(VoiceFailure(message: "Closed", retryGate: .allowed))
        XCTAssertEqual(
            activeControls(retry),
            [retryControl(enabled: true)]
        )
        XCTAssertEqual(
            activeControls(
                retry,
                eligibility: .blocked("Choose a task before starting Live Voice.")
            ),
            [retryControl(enabled: false)]
        )
        XCTAssertTrue(
            activeControls(
                .failed(VoiceFailure(message: "Reconnect", retryGate: .reconnectRequired))
            ).isEmpty
        )
    }

    func testDisabledRetryUsesTheSameContextualGateHelpAsStartVoice() {
        let retry = LiveVoiceState.failed(
            VoiceFailure(message: "Closed", retryGate: .allowed)
        )
        let cases: [(VoiceStartEligibility, String)] = [
            (.unavailable(.notConnected), "Connect to Codex to use Live Voice."),
            (.blocked("Choose a task before starting Live Voice."), "Choose a task before starting Live Voice."),
            (.blocked("Wait for the task switch to finish before starting Live Voice."), "Wait for the task switch to finish before starting Live Voice."),
            (.blocked("Wait for Desktop Pet to finish preparing before starting Live Voice."), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
            (.blocked("Wait for the active task to finish before starting Live Voice."), "Wait for the active task to finish before starting Live Voice."),
        ]

        for (eligibility, help) in cases {
            let microphone = microphone(retry, eligibility: eligibility)
            XCTAssertEqual(microphone.action, .retry)
            XCTAssertFalse(microphone.isEnabled)
            XCTAssertEqual(microphone.help, help)

            let retryButton = try! XCTUnwrap(
                activeControls(retry, eligibility: eligibility).first
            )
            XCTAssertEqual(retryButton, microphone)
        }
    }

    func testCaptionViewportIsBoundedAndLeavesVoiceControlsOutsideIt() {
        let chromeHeight = 2 * ConversationBubbleMetrics.verticalInset
            + ConversationBubbleMetrics.appKitLineHeight
            + ConversationBubbleMetrics.controlSpacing

        XCTAssertLessThanOrEqual(
            ConversationLiveVoiceCaptionLayout.maximumViewportHeight + chromeHeight,
            ConversationPanelController.maximumHeight
        )
        XCTAssertGreaterThan(ConversationLiveVoiceCaptionLayout.maximumViewportHeight, 0)
    }

    func testSurfaceFormattingPreservesCaptionRolesTruncationAndFailureMessage() {
        let userCaption = LiveVoiceCaption(
            role: .user,
            text: "Can you hear me?",
            isFinal: true,
            wasTruncated: false,
            revision: 1
        )
        let assistantCaption = LiveVoiceCaption(
            role: .assistant,
            text: "Loud and clear",
            isFinal: true,
            wasTruncated: true,
            revision: 1
        )

        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.captionLabel(
                for: userCaption
            ),
            "You"
        )
        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.captionLabel(
                for: assistantCaption
            ),
            "Desktop Pet"
        )
        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.visibleCaptionText(
                for: userCaption
            ),
            "Can you hear me?"
        )
        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.visibleCaptionText(
                for: assistantCaption
            ),
            "Loud and clear (truncated)"
        )
        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.captionAccessibilityValue(
                for: assistantCaption
            ),
            "Loud and clear, truncated"
        )

        let failure = LiveVoicePresentation(
            state: .failed(
                VoiceFailure(
                    message: "Connection closed safely.",
                    retryGate: .allowed
                )
            ),
            userCaption: nil,
            assistantCaption: nil
        )
        XCTAssertEqual(
            ConversationLiveVoicePresentationFormatting.failureMessage(
                in: failure
            ),
            "Connection closed safely."
        )
        XCTAssertNil(
            ConversationLiveVoicePresentationFormatting.failureMessage(
                in: presentation(.idle)
            )
        )
    }

    func testFailedVoiceProjectionShowsSanitizedErrorAndSafeRetry() {
        let presentation = LiveVoicePresentation(
            state: .failed(
                VoiceFailure(message: "Connection closed safely.", retryGate: .allowed)
            ),
            userCaption: nil,
            assistantCaption: nil
        )
        let controls = ConversationLiveVoiceControlPolicy.activeControls(
            presentation: presentation,
            eligibility: .eligible(threadID: "thread-1")
        )

        XCTAssertEqual(controls.map(\.action), [.retry])
        XCTAssertTrue(controls[0].isEnabled)
    }

    func testFailureProjectionKeepsOnlyOneRetryOwnerAndBoundsFailureViewport() {
        let allowed = LiveVoiceState.failed(
            VoiceFailure(
                message: String(repeating: "line\n", count: 2_000),
                retryGate: .allowed
            )
        )
        let reconnect = LiveVoiceState.failed(
            VoiceFailure(
                message: String(repeating: "line\n", count: 2_000),
                retryGate: .reconnectRequired
            )
        )

        XCTAssertEqual(activeControls(allowed).map(\.action), [.retry])
        XCTAssertLessThan(
            ConversationLiveVoiceFailureLayout.maximumViewportHeight,
            ConversationPanelController.maximumHeight
        )

        XCTAssertTrue(activeControls(reconnect).isEmpty)
        XCTAssertEqual(
            microphone(
                reconnect,
                eligibility: .blocked(
                    "Reconnect to Codex before starting Live Voice again."
                )
            ),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: false,
                help: "Reconnect to Codex before starting Live Voice again."
            )
        )
    }

    private func presentation(
        _ state: LiveVoiceState,
        userCaption: LiveVoiceCaption? = nil,
        assistantCaption: LiveVoiceCaption? = nil
    ) -> LiveVoicePresentation {
        LiveVoicePresentation(
            state: state,
            userCaption: userCaption,
            assistantCaption: assistantCaption
        )
    }

    private func microphone(
        _ state: LiveVoiceState,
        eligibility: VoiceStartEligibility = .eligible(threadID: "thread-1")
    ) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControlPolicy.microphone(
            presentation: presentation(state),
            eligibility: eligibility
        )
    }

    private func activeControls(
        _ state: LiveVoiceState,
        eligibility: VoiceStartEligibility = .eligible(threadID: "thread-1")
    ) -> [ConversationLiveVoiceControl] {
        ConversationLiveVoiceControlPolicy.activeControls(
            presentation: presentation(state),
            eligibility: eligibility
        )
    }

    private func muteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(action: .mute, label: "Mute", systemImage: "mic.slash.fill", isEnabled: true, help: "Mute your microphone.")
    }

    private func unmuteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(action: .unmute, label: "Unmute", systemImage: "mic.fill", isEnabled: true, help: "Unmute your microphone.")
    }

    private func endControl(enabled: Bool) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(action: .end, label: "End Voice", systemImage: "stop.circle.fill", isEnabled: enabled, help: enabled ? "End the live voice conversation." : "Live Voice is stopping.")
    }

    private func retryControl(enabled: Bool) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .retry,
            label: "Retry Voice",
            systemImage: "arrow.clockwise",
            isEnabled: enabled,
            help: enabled
                ? "Retry the live voice connection."
                : "Choose a task before starting Live Voice."
        )
    }
}
