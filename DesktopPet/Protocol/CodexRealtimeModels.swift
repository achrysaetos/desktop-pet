import Foundation

enum RealtimeLimits {
    static let sdpBytes = 256 * 1024
    static let errorBytes = 8 * 1024
    static let sessionIDBytes = 1024

    static func isWithin(_ value: String, byteLimit: Int) -> Bool {
        value.utf8.count <= byteLimit
    }

    static func utf8Prefix(_ value: String, byteLimit: Int) -> String {
        guard byteLimit > 0 else { return "" }
        var result = ""
        var usedBytes = 0
        for scalar in value.unicodeScalars {
            let scalarString = String(scalar)
            let scalarBytes = scalarString.utf8.count
            guard usedBytes + scalarBytes <= byteLimit else { break }
            result.unicodeScalars.append(scalar)
            usedBytes += scalarBytes
        }
        return result
    }

    static func sanitizedDisplayText(
        _ value: String,
        byteLimit: Int,
        truncationMarker: String
    ) -> BoundedRealtimeText {
        let sanitized = String(String.UnicodeScalarView(
            value.unicodeScalars.filter { !isForbiddenDisplayControl($0) }
        ))
        guard !isWithin(sanitized, byteLimit: byteLimit) else {
            return BoundedRealtimeText(value: sanitized)
        }

        let marker = utf8Prefix(truncationMarker, byteLimit: max(0, byteLimit))
        let prefix = utf8Prefix(sanitized, byteLimit: max(0, byteLimit - marker.utf8.count))
        return BoundedRealtimeText(value: prefix + marker)
    }

    private static func isForbiddenDisplayControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0000...0x0008, 0x000B...0x000C, 0x000E...0x001F,
            0x007F, 0x0080...0x009F, 0x061C, 0x200E...0x200F, 0x202A...0x202E,
            0x2066...0x2069:
            true
        default:
            false
        }
    }
}

struct BoundedRealtimeText: Equatable, Sendable {
    let value: String
}

enum RealtimeConversationVersion: Equatable, Sendable {
    case v3
    case unsupported(String)
}

enum RealtimeCloseReason: Equatable, Sendable {
    case requested
    case transportClosed
    case error
    case other
}

enum CodexRealtimeEvent: Equatable, Sendable {
    case started(
        threadID: String,
        sessionID: String?,
        version: RealtimeConversationVersion
    )
    case sdp(threadID: String, value: String)
    case error(threadID: String, message: BoundedRealtimeText)
    case closed(threadID: String, reason: RealtimeCloseReason)
}

enum CodexEventMappingOutcome: Equatable, Sendable {
    case event(CodexEvent)
    case ignored
    case realtimeInvalid(threadID: String?, message: String)
}
