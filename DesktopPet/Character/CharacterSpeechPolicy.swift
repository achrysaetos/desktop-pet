import Foundation

enum CharacterSpeechTarget: Equatable, Hashable, Sendable {
    case request(RPCID)
    case error
    case response
    case tool(ToolActivityIdentity)
    case ambient
}

struct CharacterSpeechBubble: Equatable, Sendable {
    let text: String
    let target: CharacterSpeechTarget
    let isPersistent: Bool
    let dwell: TimeInterval
}

enum CharacterSpeechVisibilityPolicy: Sendable {
    static func shouldShow(
        _ bubble: CharacterSpeechBubble,
        showsResponsePreviews: Bool,
        showsNonActionableBubbles: Bool,
        quietMode: Bool
    ) -> Bool {
        if quietMode, !bubble.isPersistent { return false }
        return switch bubble.target {
        case .request, .error:
            true
        case .response:
            showsResponsePreviews
        case .tool, .ambient:
            showsNonActionableBubbles
        }
    }
}

enum CharacterSpeechDirective: Equatable, Sendable {
    case none
    case present(CharacterSpeechBubble)
    case dismiss
}

enum CharacterAmbientSpeech: Equatable, Sendable {
    case greeting
    case ready
    case welcomeBack

    fileprivate var text: String {
        switch self {
        case .greeting: "Hello!"
        case .ready: "I’m ready when you are."
        case .welcomeBack: "Welcome back."
        }
    }
}

struct CharacterSpeechInput: Equatable, Sendable {
    let snapshot: CharacterSourceSnapshot
    let diff: CharacterSnapshotDiff?
    let ambient: CharacterAmbientSpeech?
    let rendererFailed: Bool

    init(
        snapshot: CharacterSourceSnapshot,
        diff: CharacterSnapshotDiff? = nil,
        ambient: CharacterAmbientSpeech? = nil,
        rendererFailed: Bool = false
    ) {
        self.snapshot = snapshot
        self.diff = diff
        self.ambient = ambient
        self.rendererFailed = rendererFailed
    }
}

struct CharacterSpeechPolicyState: Equatable, Sendable {
    static let initial = CharacterSpeechPolicyState()

    fileprivate var pendingResponseText: String?
    fileprivate var lastResponseActivityAt: TimeInterval?
    fileprivate var responseIsReady = false
    fileprivate var lastPublishedResponseText: String?
    fileprivate var pendingTool: CharacterToolActivitySummary?
    fileprivate var lastToolPublishedAt: TimeInterval?
    fileprivate var currentBubble: CharacterSpeechBubble?
    fileprivate var currentPresentedAt: TimeInterval?
}

struct CharacterSpeechTransition: Equatable, Sendable {
    let state: CharacterSpeechPolicyState
    let directive: CharacterSpeechDirective
}

enum CharacterSpeechPolicy {
    static let conversationInactivityDelay: TimeInterval = 0.5
    static let toolReplacementInterval: TimeInterval = 2
    static let maximumPreviewCharacters = 180

    static func reduce(
        state: CharacterSpeechPolicyState,
        input: CharacterSpeechInput,
        now: TimeInterval
    ) -> CharacterSpeechTransition {
        var next = state
        let selectionDismissedCurrent = input.diff?.selectionChanged == true
            && state.currentBubble != nil
        ingest(input.diff, snapshot: input.snapshot, now: now, into: &next)

        if
            !next.responseIsReady,
            next.pendingResponseText != nil,
            let lastActivity = next.lastResponseActivityAt,
            now - lastActivity >= conversationInactivityDelay
        {
            next.responseIsReady = true
        }

        let candidate = candidate(for: input, state: next, now: now)
        let currentIsExpired = isCurrentExpired(next, now: now)
        let currentIsValid = currentIsStillValid(next.currentBubble, input: input)

        if let candidate {
            if
                let current = next.currentBubble,
                !currentIsExpired,
                currentIsValid,
                priority(of: candidate) < priority(of: current)
            {
                return CharacterSpeechTransition(state: next, directive: .none)
            }

            if candidate == next.currentBubble, !currentIsExpired {
                return CharacterSpeechTransition(state: next, directive: .none)
            }

            consume(candidate, now: now, state: &next)
            next.currentBubble = candidate
            next.currentPresentedAt = now
            return CharacterSpeechTransition(state: next, directive: .present(candidate))
        }

        if let current = next.currentBubble {
            if current.isPersistent ? !currentIsValid : currentIsExpired {
                next.currentBubble = nil
                next.currentPresentedAt = nil
                return CharacterSpeechTransition(state: next, directive: .dismiss)
            }
        }
        if selectionDismissedCurrent {
            return CharacterSpeechTransition(state: next, directive: .dismiss)
        }
        return CharacterSpeechTransition(state: next, directive: .none)
    }

    static func dwell(forCharacterCount count: Int) -> TimeInterval {
        min(8, max(3, 1 + Double(max(0, count)) / 18))
    }

    private static func ingest(
        _ diff: CharacterSnapshotDiff?,
        snapshot: CharacterSourceSnapshot,
        now: TimeInterval,
        into state: inout CharacterSpeechPolicyState
    ) {
        guard let diff else { return }

        if diff.selectionChanged {
            state = .initial
        } else if diff.responseReset {
            state.pendingResponseText = nil
            state.lastResponseActivityAt = nil
            state.responseIsReady = false
            state.lastPublishedResponseText = nil
        }

        if let append = diff.responseAppend, !append.isEmpty {
            state.pendingResponseText = snapshot.responseText
            state.lastResponseActivityAt = now
            if containsPublicationBoundary(append) {
                state.responseIsReady = true
            }
        }

        if let tool = diff.completedTools.last ?? diff.startedTools.last {
            state.pendingTool = tool
        }
    }

    private static func candidate(
        for input: CharacterSpeechInput,
        state: CharacterSpeechPolicyState,
        now: TimeInterval
    ) -> CharacterSpeechBubble? {
        if let request = input.snapshot.oldestActionableRequest {
            return CharacterSpeechBubble(
                text: request.kind == .approval
                    ? "I need your approval to continue."
                    : "I need your input to continue.",
                target: .request(request.id),
                isPersistent: true,
                dwell: 0
            )
        }

        if input.rendererFailed
            || input.snapshot.visibleError != nil
            || input.snapshot.healthState.isSpeechError
        {
            return CharacterSpeechBubble(
                text: "Something went wrong. Open controls for details.",
                target: .error,
                isPersistent: true,
                dwell: 0
            )
        }

        if
            state.responseIsReady,
            let response = state.pendingResponseText.map(preview),
            !response.isEmpty,
            response != state.lastPublishedResponseText
        {
            return transientBubble(text: response, target: .response)
        }

        if
            let tool = state.pendingTool,
            state.lastToolPublishedAt.map({ now - $0 >= toolReplacementInterval }) ?? true
        {
            return transientBubble(
                text: toolText(for: tool),
                target: .tool(tool.id)
            )
        }

        if let ambient = input.ambient {
            return transientBubble(text: ambient.text, target: .ambient)
        }
        return nil
    }

    private static func transientBubble(
        text: String,
        target: CharacterSpeechTarget
    ) -> CharacterSpeechBubble {
        CharacterSpeechBubble(
            text: text,
            target: target,
            isPersistent: false,
            dwell: dwell(forCharacterCount: text.count)
        )
    }

    private static func consume(
        _ bubble: CharacterSpeechBubble,
        now: TimeInterval,
        state: inout CharacterSpeechPolicyState
    ) {
        switch bubble.target {
        case .response:
            state.lastPublishedResponseText = bubble.text
            state.responseIsReady = false
        case .tool:
            state.pendingTool = nil
            state.lastToolPublishedAt = now
        case .request, .error, .ambient:
            break
        }
    }

    private static func currentIsStillValid(
        _ bubble: CharacterSpeechBubble?,
        input: CharacterSpeechInput
    ) -> Bool {
        guard let bubble else { return false }
        switch bubble.target {
        case let .request(id):
            return input.snapshot.oldestActionableRequest?.id == id
        case .error:
            return input.rendererFailed
                || input.snapshot.visibleError != nil
                || input.snapshot.healthState.isSpeechError
        case .response, .tool, .ambient:
            return true
        }
    }

    private static func isCurrentExpired(
        _ state: CharacterSpeechPolicyState,
        now: TimeInterval
    ) -> Bool {
        guard
            let bubble = state.currentBubble,
            !bubble.isPersistent,
            let presentedAt = state.currentPresentedAt
        else {
            return false
        }
        return now - presentedAt >= bubble.dwell
    }

    private static func priority(of bubble: CharacterSpeechBubble) -> Int {
        switch bubble.target {
        case .request: 5
        case .error: 4
        case .response: 3
        case .tool: 2
        case .ambient: 1
        }
    }

    private static func containsPublicationBoundary(_ text: String) -> Bool {
        text.contains("\n") || text.contains(where: { ".!?".contains($0) })
    }

    private static func preview(_ text: String) -> String {
        let tokens = privacySafeTokens(in: text)
        var normalized: [String] = []
        for token in tokens where token != "[private path]" || normalized.last != token {
            normalized.append(token)
        }
        return String(
            normalized.joined(separator: " ").suffix(maximumPreviewCharacters)
        )
    }

    private static func privacySafeTokens(in text: String) -> [String] {
        var tokens: [String] = []
        var token = ""
        var closingQuote: Character?

        func appendToken() {
            guard !token.isEmpty else { return }
            tokens.append(
                isPotentialPath(token)
                    ? "[private path]"
                    : token
            )
            token = ""
        }

        for character in text {
            if let quote = closingQuote {
                token.append(character)
                if character == quote { closingQuote = nil }
                continue
            }

            if character.isWhitespace {
                appendToken()
                continue
            }

            switch character {
            case "\"": closingQuote = "\""
            case "'": closingQuote = "'"
            case "`": closingQuote = "`"
            case "“": closingQuote = "”"
            case "‘": closingQuote = "’"
            default: break
            }
            token.append(character)
        }
        appendToken()
        return tokens
    }

    private static func isPotentialPath(_ token: String) -> Bool {
        if token.contains("/") || token.contains("\\") { return true }

        let wrappers = CharacterSet(charactersIn: "\"'`“”‘’()[]{}<>,;!?*_")
        var candidate = token.trimmingCharacters(in: wrappers)
        if candidate.last == ".", candidate.dropLast().contains(".") {
            candidate.removeLast()
        }
        guard !candidate.isEmpty else { return false }

        if
            candidate.count > 2,
            candidate[candidate.index(after: candidate.startIndex)] == ":",
            candidate.first?.isASCII == true,
            candidate.first?.isLetter == true
        {
            return true
        }
        if candidate.first == ".", candidate.count > 1 { return true }

        guard
            let dot = candidate.lastIndex(of: "."),
            dot != candidate.startIndex
        else { return false }
        let suffix = candidate[candidate.index(after: dot)...]
        return (1...12).contains(suffix.count)
            && suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func toolText(for tool: CharacterToolActivitySummary) -> String {
        switch (tool.kind, tool.isComplete) {
        case (.command, false): "I’m working on that."
        case (.command, true): "That step is complete."
        case (.fileChange, false): "I’m updating the project."
        case (.fileChange, true): "The project update is complete."
        case (.webSearch, false): "I’m checking a few sources."
        case (.webSearch, true): "I finished checking sources."
        case (.integration, false): "I’m checking the connected service."
        case (.integration, true): "The connected-service step is complete."
        case (.other, false): "I’m working on the next step."
        case (.other, true): "The latest step is complete."
        }
    }
}

private extension PetHealthState {
    var isSpeechError: Bool {
        if case .error = self { return true }
        return false
    }
}
