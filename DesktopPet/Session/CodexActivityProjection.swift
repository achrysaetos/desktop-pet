import Foundation

struct CodexActivityProjection {
    static let textByteLimit = 512

    private enum Kind: Equatable {
        case fixed
        case commentary
        case reasoning

        var isNarrative: Bool {
            self == .commentary || self == .reasoning
        }
    }

    private struct Entry {
        let id: String
        let kind: Kind
        let countsAsTool: Bool
        var text: String
        var narrative: BoundedActivityText?
        var isVisible: Bool
    }

    private struct Snapshot: Equatable {
        let text: String
        let activeItemCount: Int
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var retainedNarrative = ""

    private(set) var revision: UInt64 = 0

    var text: String {
        currentEntry?.text ?? retainedNarrative
    }

    var activeItemCount: Int {
        entries.values.lazy.filter(\.countsAsTool).count
    }

    private var currentEntry: Entry? {
        order.reversed().compactMap { entries[$0] }.first(where: \.isVisible)
    }

    private var snapshot: Snapshot {
        Snapshot(text: text, activeItemCount: activeItemCount)
    }

    mutating func start(_ item: JSONValue) {
        guard let entry = Self.entry(from: item) else { return }
        let previous = snapshot

        retainedNarrative = ""
        for id in order where entries[id]?.kind.isNarrative == true {
            entries[id]?.isVisible = false
        }
        entries[entry.id] = entry
        order.removeAll { $0 == entry.id }
        order.append(entry.id)
        advanceRevision(from: previous)
    }

    mutating func complete(_ item: JSONValue) {
        guard
            let id = item["id"]?.stringValue,
            let entry = entries[id]
        else { return }
        let previous = snapshot
        let wasCurrent = currentEntry?.id == id

        entries.removeValue(forKey: id)
        order.removeAll { $0 == id }
        if wasCurrent, entry.kind.isNarrative, !entry.text.isEmpty {
            retainedNarrative = entry.text
        }
        advanceRevision(from: previous)
    }

    @discardableResult
    mutating func appendAgentMessageDelta(
        itemID: String,
        delta: String
    ) -> Bool {
        guard entries[itemID]?.kind == .commentary else { return false }
        updateNarrative(itemID: itemID, delta: delta)
        return true
    }

    mutating func appendReasoningSummaryDelta(
        itemID: String,
        delta: String
    ) {
        guard entries[itemID]?.kind == .reasoning else { return }
        updateNarrative(itemID: itemID, delta: delta)
    }

    mutating func reset() {
        let previous = snapshot
        entries.removeAll()
        order.removeAll()
        retainedNarrative = ""
        advanceRevision(from: previous)
    }

    private mutating func updateNarrative(
        itemID: String,
        delta: String
    ) {
        let previous = snapshot
        guard var entry = entries[itemID] else { return }
        var narrative = entry.narrative ?? BoundedActivityText()
        narrative.append(delta)
        entry.narrative = narrative
        entry.text = narrative.displayText
        entry.isVisible = !entry.text.isEmpty
        entries[itemID] = entry
        if entry.isVisible {
            retainedNarrative = ""
            order.removeAll { $0 == itemID }
            order.append(itemID)
        }
        advanceRevision(from: previous)
    }

    private mutating func advanceRevision(from previous: Snapshot) {
        if snapshot != previous {
            revision &+= 1
        }
    }

    private static func entry(from item: JSONValue) -> Entry? {
        guard
            let id = item["id"]?.stringValue,
            let type = item["type"]?.stringValue
        else { return nil }

        switch type {
        case "userMessage", "hookPrompt":
            return nil
        case "agentMessage":
            guard item["phase"]?.stringValue == "commentary" else {
                return fixed(
                    id: id,
                    text: "Responding…",
                    countsAsTool: false
                )
            }
            var narrative = BoundedActivityText()
            narrative.append(item["text"]?.stringValue ?? "")
            return Entry(
                id: id,
                kind: .commentary,
                countsAsTool: false,
                text: narrative.displayText,
                narrative: narrative,
                isVisible: !narrative.displayText.isEmpty
            )
        case "plan":
            return fixed(id: id, text: "Planning work…")
        case "reasoning":
            return Entry(
                id: id,
                kind: .reasoning,
                countsAsTool: true,
                text: "Analyzing the task…",
                narrative: BoundedActivityText(),
                isVisible: true
            )
        case "commandExecution":
            return fixed(id: id, text: commandText(from: item))
        case "fileChange":
            return fixed(id: id, text: "Editing file…")
        case "mcpToolCall", "dynamicToolCall":
            return fixed(id: id, text: "Using tool…")
        case "collabAgentToolCall":
            let text: String
            switch item["tool"]?.stringValue {
            case "spawnAgent": text = "Starting subagent…"
            case "sendInput": text = "Updating subagent…"
            case "resumeAgent": text = "Resuming subagent…"
            case "wait": text = "Waiting for subagents…"
            case "closeAgent": text = "Closing subagent…"
            default: text = "Working…"
            }
            return fixed(id: id, text: text)
        case "subAgentActivity":
            let text: String
            switch item["kind"]?.stringValue {
            case "started": text = "Subagent started working…"
            case "interacted": text = "Coordinating with subagent…"
            case "interrupted": text = "Subagent interrupted…"
            default: text = "Working…"
            }
            return fixed(id: id, text: text)
        case "webSearch":
            let text: String
            switch item["action"]?["type"]?.stringValue {
            case "search": text = "Searching web…"
            case "openPage": text = "Reading web page…"
            case "findInPage": text = "Searching within web page…"
            default: text = "Browsing web…"
            }
            return fixed(id: id, text: text)
        case "imageView":
            return fixed(id: id, text: "Inspecting image…")
        case "sleep":
            return fixed(id: id, text: "Waiting…")
        case "imageGeneration":
            return fixed(id: id, text: "Generating image…")
        case "enteredReviewMode":
            return fixed(id: id, text: "Starting review…")
        case "exitedReviewMode":
            return fixed(id: id, text: "Finishing review…")
        case "contextCompaction":
            return fixed(id: id, text: "Summarizing conversation context…")
        default:
            return fixed(id: id, text: "Working…")
        }
    }

    private static func fixed(
        id: String,
        text: String,
        countsAsTool: Bool = true
    ) -> Entry {
        Entry(
            id: id,
            kind: .fixed,
            countsAsTool: countsAsTool,
            text: text,
            narrative: nil,
            isVisible: true
        )
    }

    private static func commandText(from item: JSONValue) -> String {
        let types = item["commandActions"]?.arrayValue?
            .compactMap { $0["type"]?.stringValue } ?? []
        let known = Set(["read", "listFiles", "search"])
        guard !types.isEmpty, types.allSatisfy({ known.contains($0) }) else {
            return "Running command…"
        }

        let uniqueTypes = Set(types)
        if uniqueTypes == Set(["read"]) {
            return "Reading files…"
        }
        if uniqueTypes == Set(["listFiles"]) {
            return "Listing files…"
        }
        if uniqueTypes == Set(["search"]) {
            return "Searching codebase…"
        }
        return "Inspecting codebase…"
    }
}

private struct BoundedActivityText {
    private(set) var value = ""
    private var byteCount = 0
    private var pendingSpace = false
    private(set) var isTruncated = false

    var displayText: String {
        guard !value.isEmpty else { return "" }
        return isTruncated ? value + "…" : value
    }

    mutating func append(_ fragment: String) {
        guard !isTruncated else { return }

        for character in fragment {
            if character.isWhitespace {
                pendingSpace = !value.isEmpty
                continue
            }

            let addition = (pendingSpace ? " " : "") + String(character)
            let additionBytes = addition.utf8.count
            if byteCount + additionBytes > CodexActivityProjection.textByteLimit {
                truncateForMarker()
                return
            }

            value.append(addition)
            byteCount += additionBytes
            pendingSpace = false
        }
    }

    private mutating func truncateForMarker() {
        let contentLimit =
            CodexActivityProjection.textByteLimit - "…".utf8.count
        while byteCount > contentLimit, !value.isEmpty {
            let removed = value.removeLast()
            byteCount -= String(removed).utf8.count
        }
        isTruncated = true
        pendingSpace = false
    }
}
