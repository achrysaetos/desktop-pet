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
