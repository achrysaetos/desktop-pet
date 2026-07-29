import Foundation

enum LiveVoiceAvailability: Equatable, Sendable {
    case available
    case unavailable(VoiceUnavailableReason)
}

enum VoiceUnavailableReason: Equatable, Sendable {
    case notConnected
    case unsupportedCodexVersion(expected: String, detected: String)
    case versionCheckUnavailable(expected: String)
    case launchVersionDisagreement(
        expected: String,
        preflight: String,
        initialized: String
    )

    var message: String {
        switch self {
        case .notConnected:
            "Connect to Codex to use Live Voice."
        case let .unsupportedCodexVersion(expected, detected):
            "Live Voice requires Codex \(expected); detected \(detected)."
        case let .versionCheckUnavailable(expected):
            "Live Voice requires a successful Codex \(expected) version check. Text mode is still available."
        case let .launchVersionDisagreement(expected, preflight, initialized):
            "Live Voice is disabled because Codex version checks disagreed (expected \(expected), preflight \(preflight), initialized \(initialized))."
        }
    }
}

enum VoiceRetryGate: Equatable, Sendable {
    case allowed
    case reconnectRequired
}

struct VoiceFailure: Equatable, Sendable {
    let message: String
    let retryGate: VoiceRetryGate
}

enum LiveVoiceEndReason: Equatable, Sendable {
    case user
    case selectionChange
    case disconnect
    case reconnect
    case systemSleep
    case sessionLock
    case mediaProcessTermination
    case applicationTermination
    case failure(VoiceFailure)
}

struct LiveVoiceCaption: Equatable, Sendable {
    let role: RealtimeTranscriptRole
    let text: String
    let isFinal: Bool
    let wasTruncated: Bool
    let revision: UInt64
}

struct LiveVoicePresentation: Equatable, Sendable {
    let state: LiveVoiceState

    var blocksTyping: Bool {
        switch state {
        case .requestingPermission, .connecting, .listening, .stopping:
            true
        case .unavailable, .idle, .failed:
            false
        }
    }

    var canRetry: Bool {
        guard case let .failed(failure) = state else { return false }
        return failure.retryGate == .allowed
    }

    // Compile-only compatibility until Task 4 removes caption presentation
    // consumers. Live Voice no longer stores or publishes transcript content.
    var userCaption: LiveVoiceCaption? { nil }
    var assistantCaption: LiveVoiceCaption? { nil }
    var assistantIsSpeaking: Bool { false }

    init(state: LiveVoiceState) {
        self.state = state
    }

    init(
        state: LiveVoiceState,
        userCaption _: LiveVoiceCaption?,
        assistantCaption _: LiveVoiceCaption?
    ) {
        self.state = state
    }
}

enum LiveVoiceState: Equatable, Sendable {
    case unavailable(VoiceUnavailableReason)
    case idle
    case requestingPermission
    case connecting
    case listening(muted: Bool)
    case stopping
    case failed(VoiceFailure)

    // Compile-only source compatibility for Task 4 call sites. This is a
    // factory, not an enum case, and cannot encode inferred speaking state.
    static func speaking(muted: Bool) -> LiveVoiceState {
        .listening(muted: muted)
    }
}

struct LiveVoiceStartContext: Equatable, Sendable {
    let connectionIsReady: Bool
    let availability: LiveVoiceAvailability
    let threadID: String?
    let isSwitchingThread: Bool
    let isSubmittingInput: Bool
    let isTurnActive: Bool
}

protocol LiveVoiceRemoteSession: Sendable {
    func waitUntilStarted() async throws
    func stop() async throws
}

protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String
    ) async throws -> any LiveVoiceRemoteSession
}

protocol LiveVoiceSleeping: Sendable {
    func sleep(for duration: Duration) async throws
}

struct ContinuousLiveVoiceSleeper: LiveVoiceSleeping {
    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

enum RealtimeRequestError: Error, Equatable, LocalizedError, Sendable {
    case unavailable
    case offerSDPTooLarge(maximumBytes: Int)
    case invalidStartResponse

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Live Voice is unavailable."
        case let .offerSDPTooLarge(maximumBytes):
            "Live Voice offer SDP exceeds \(maximumBytes) bytes."
        case .invalidStartResponse:
            "Codex returned an invalid realtime start response."
        }
    }
}
