import XCTest
@testable import DesktopPet

final class ConversationLiveVoiceControlsTests: XCTestCase {
    func testMicrophoneControlsCoverEveryLiveVoiceState() {
        let eligible = inputs(.idle)
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.microphone(for: eligible),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: true,
                help: "Start a live voice conversation."
            )
        )

        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.microphone(for: inputs(.unavailable(.notConnected))),
            ConversationLiveVoiceControl(
                action: .start,
                label: "Start Voice",
                systemImage: "mic.fill",
                isEnabled: false,
                help: "Connect to Codex to use Live Voice."
            )
        )

        let blockedCases: [(ConversationLiveVoiceInputs, String)] = [
            (inputs(.idle, hasTask: false), "Choose a task before starting Live Voice."),
            (inputs(.idle, isTurnActive: true), "Wait for the active task to finish before starting Live Voice."),
            (inputs(.idle, isSwitchingThread: true), "Wait for the task switch to finish before starting Live Voice."),
            (inputs(.idle, isSubmittingInput: true), "Wait for Desktop Pet to finish preparing before starting Live Voice."),
        ]
        for (value, help) in blockedCases {
            XCTAssertEqual(
                ConversationLiveVoiceControlPolicy.microphone(for: value).help,
                help
            )
            XCTAssertFalse(ConversationLiveVoiceControlPolicy.microphone(for: value).isEnabled)
        }

        for state in [LiveVoiceState.requestingPermission, .connecting] {
            XCTAssertEqual(
                ConversationLiveVoiceControlPolicy.microphone(for: inputs(state)).label,
                "End Voice"
            )
        }

        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.microphone(for: inputs(.listening(muted: false))).label,
            "Mute"
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.microphone(for: inputs(.speaking(muted: true))).label,
            "Unmute"
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.microphone(for: inputs(.stopping)),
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
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.requestingPermission)),
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.connecting)),
            [endControl(enabled: true)]
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.listening(muted: false))),
            [muteControl(), endControl(enabled: true)]
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.speaking(muted: true))),
            [unmuteControl(), endControl(enabled: true)]
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.stopping)),
            [endControl(enabled: false)]
        )
        XCTAssertTrue(ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.idle)).isEmpty)
        XCTAssertTrue(ConversationLiveVoiceControlPolicy.activeControls(for: inputs(.unavailable(.notConnected))).isEmpty)

        let retry = LiveVoiceState.failed(VoiceFailure(message: "Closed", retryGate: .allowed))
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(retry)),
            [retryControl(enabled: true)]
        )
        XCTAssertEqual(
            ConversationLiveVoiceControlPolicy.activeControls(for: inputs(retry, hasTask: false)),
            [retryControl(enabled: false)]
        )
        XCTAssertTrue(
            ConversationLiveVoiceControlPolicy.activeControls(
                for: inputs(.failed(VoiceFailure(message: "Reconnect", retryGate: .reconnectRequired)))
            ).isEmpty
        )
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
            presentation: LiveVoicePresentation(state: state, userCaption: nil, assistantCaption: nil),
            connectionIsReady: connectionIsReady,
            hasTask: hasTask,
            isSwitchingThread: isSwitchingThread,
            isSubmittingInput: isSubmittingInput,
            isTurnActive: isTurnActive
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
                : "Live Voice can retry when a task is ready and no task is active."
        )
    }
}
