import XCTest
@testable import DesktopPet

@MainActor
final class ConversationLiveVoiceControlsTests: XCTestCase {
    func testIdleExposesOneLabelAndEligibleStart() {
        let content = ConversationLiveVoiceSurfaceProjection.content(for: inputs(.idle))

        XCTAssertEqual(content.label, "Live Voice")
        XCTAssertEqual(content.controls, [startControl(enabled: true)])
    }

    func testStartIsDisabledWithContextualHelpWhenIneligible() {
        let blockedCases: [(ConversationLiveVoiceInputs, String)] = [
            (inputs(.idle, hasTask: false), "Choose a task before starting Live Voice."),
            (inputs(.idle, isTurnActive: true), "Wait for the active task to finish before starting Live Voice."),
            (inputs(.idle, isSwitchingThread: true), "Wait for the task switch to finish before starting Live Voice."),
            (inputs(.idle, isSubmittingInput: true), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
        ]
        for (value, help) in blockedCases {
            let control = try! XCTUnwrap(
                ConversationLiveVoiceSurfaceProjection.content(for: value).controls.first
            )
            XCTAssertEqual(control.action, .start)
            XCTAssertEqual(control.help, help)
            XCTAssertFalse(control.isEnabled)
        }
    }

    func testActiveAndMutedExposeExplicitMuteStateAndEnd() {
        XCTAssertEqual(
            ConversationLiveVoiceSurfaceProjection.content(
                for: inputs(.listening(muted: false))
            ),
            ConversationLiveVoiceSurfaceContent(
                label: "Live Voice",
                controls: [muteControl(), endControl(enabled: true)]
            )
        )
        XCTAssertEqual(
            ConversationLiveVoiceSurfaceProjection.content(
                for: inputs(.listening(muted: true))
            ),
            ConversationLiveVoiceSurfaceContent(
                label: "Live Voice",
                controls: [unmuteControl(), endControl(enabled: true)]
            )
        )
    }

    func testTransitionalStatesKeepEndAvailableUntilStoppingCompletes() {
        XCTAssertEqual(
            content(.requestingPermission).controls,
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            content(.connecting).controls,
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            content(.stopping).controls,
            [endControl(enabled: false)]
        )
    }

    func testFailureExposesBoundedLabelAndStartOnlyWhenRetryIsAllowed() {
        let allowed = inputs(
            .failed(
                VoiceFailure(
                    message: "Connection closed safely.",
                    retryGate: .allowed
                )
            )
        )
        let reconnect = inputs(
            .failed(
                VoiceFailure(
                    message: "Reconnect to Codex.",
                    retryGate: .reconnectRequired
                )
            )
        )

        let allowedContent = ConversationLiveVoiceSurfaceProjection.content(for: allowed)
        XCTAssertEqual(allowedContent.label, "Connection closed safely.")
        XCTAssertEqual(allowedContent.controls, [startControl(enabled: true)])
        XCTAssertLessThan(
            ConversationLiveVoiceFailureLayout.maximumViewportHeight,
            ConversationPanelController.maximumHeight
        )

        let reconnectContent = ConversationLiveVoiceSurfaceProjection.content(for: reconnect)
        XCTAssertEqual(reconnectContent.label, "Reconnect to Codex.")
        XCTAssertTrue(reconnectContent.controls.isEmpty)
    }

    private func inputs(
        _ state: LiveVoiceState,
        connectionIsReady: Bool = true,
        hasTask: Bool = true,
        isSwitchingThread: Bool = false,
        isSubmittingInput: Bool = false,
        isTurnActive: Bool = false
    ) -> ConversationLiveVoiceInputs {
        ConversationLiveVoiceInputs(
            presentation: LiveVoicePresentation(state: state),
            connectionIsReady: connectionIsReady,
            hasTask: hasTask,
            isSwitchingThread: isSwitchingThread,
            isSubmittingInput: isSubmittingInput,
            isTurnActive: isTurnActive
        )
    }

    private func content(_ state: LiveVoiceState) -> ConversationLiveVoiceSurfaceContent {
        ConversationLiveVoiceSurfaceProjection.content(for: inputs(state))
    }

    private func startControl(enabled: Bool) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .start,
            label: "Start Voice",
            systemImage: "mic.fill",
            isEnabled: enabled,
            help: enabled
                ? "Start a live voice conversation."
                : "Choose a task before starting Live Voice."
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
}
