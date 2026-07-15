import Combine
import Foundation

protocol CodexServing: Sendable {
    var events: AsyncStream<CodexEvent> { get }

    func connect() async throws -> ConnectionInfo
    func startOrResumeThread(cwd: String, savedThreadId: String?) async throws -> ThreadInfo
    func startTurn(threadId: String, text: String) async throws -> TurnInfo
    func interrupt(threadId: String, turnId: String) async throws
    func respond(requestId: RPCID, result: JSONValue) async throws
    func disconnect() async
}

extension CodexAppServer: CodexServing {}

enum PetConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed(String)
}

struct ToolActivity: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let detail: String?
    let isComplete: Bool

    init(
        id: UUID = UUID(),
        title: String,
        detail: String? = nil,
        isComplete: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isComplete = isComplete
    }
}

@MainActor
final class PetSession: ObservableObject {
    typealias ServiceFactory = @Sendable () -> any CodexServing

    private static let maxResponseBytes = 512 * 1024
    private static let responseTruncationMarker = "[Earlier output truncated]\n"

    @Published var composerText = ""
    @Published private(set) var connectionState: PetConnectionState = .disconnected
    @Published private(set) var connectionInfo: ConnectionInfo?
    @Published private(set) var threadInfo: ThreadInfo?
    @Published private(set) var activeTurnID: String?
    @Published private(set) var isTurnActive = false
    @Published private(set) var responseText = ""
    @Published private(set) var toolActivity: [ToolActivity] = []
    @Published private(set) var pendingRequests: [PendingServerRequest] = []
    @Published private(set) var lastError: String?
    @Published private(set) var turnStatus: TurnStatus?
    @Published private(set) var isCollapsed: Bool

    private let serviceFactory: ServiceFactory
    private let preferencesStore: any PetPreferencesStoring
    private let cwd: String

    private var service: (any CodexServing)?
    private var eventTask: Task<Void, Never>?
    private var autoResolutionTasks: [RPCID: Task<Void, Never>] = [:]
    private var itemCache: [String: JSONValue] = [:]
    private var preferences: PetPreferences

    init(
        serviceFactory: @escaping ServiceFactory,
        preferencesStore: any PetPreferencesStoring,
        cwd: String
    ) {
        self.serviceFactory = serviceFactory
        self.preferencesStore = preferencesStore
        self.cwd = cwd
        preferences = preferencesStore.load()
        isCollapsed = preferences.isCollapsed
    }

    convenience init() {
        let executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/codex")
        let workingDirectoryURL = URL(
            fileURLWithPath: "/Users/lecktang/Documents/desktop-pet",
            isDirectory: true
        )
        let runtimeContext = CodexRuntimeContext.live(
            executableURL: executableURL,
            workingDirectoryURL: workingDirectoryURL
        )
        self.init(
            serviceFactory: {
                CodexAppServer.live(runtimeContext: runtimeContext)
            },
            preferencesStore: UserDefaultsPetPreferencesStore(),
            cwd: "/Users/lecktang/Documents/desktop-pet"
        )
    }

    func connect() async {
        guard connectionState != .connecting else { return }
        connectionState = .connecting
        lastError = nil
        eventTask?.cancel()
        if let service {
            await service.disconnect()
        }

        let newService = serviceFactory()
        service = newService
        let stream = newService.events
        eventTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.receive(event)
            }
        }

        do {
            connectionInfo = try await newService.connect()
            let thread = try await newService.startOrResumeThread(
                cwd: cwd,
                savedThreadId: preferences.threadID
            )
            threadInfo = thread
            preferences.threadID = thread.id
            preferencesStore.save(preferences)
            connectionState = .connected
        } catch {
            connectionState = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            eventTask?.cancel()
            eventTask = nil
            await newService.disconnect()
            service = nil
        }
    }

    func reconnect() async {
        // Deliberately does not retain or resend the interrupted prompt.
        isTurnActive = false
        activeTurnID = nil
        await connect()
    }

    func shutdown() async {
        eventTask?.cancel()
        eventTask = nil
        clearPendingRequests()
        if let service {
            await service.disconnect()
        }
        service = nil
        connectionState = .disconnected
    }

    func send() async {
        guard
            connectionState == .connected,
            !isTurnActive,
            let service,
            let threadID = threadInfo?.id
        else { return }

        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        composerText = ""
        responseText = ""
        toolActivity = []
        turnStatus = nil
        lastError = nil
        isTurnActive = true

        do {
            let turn = try await service.startTurn(threadId: threadID, text: text)
            activeTurnID = turn.id
        } catch {
            isTurnActive = false
            activeTurnID = nil
            composerText = text
            lastError = error.localizedDescription
        }
    }

    func stop() async {
        guard
            let service,
            let threadID = threadInfo?.id,
            let turnID = activeTurnID
        else { return }

        do {
            try await service.interrupt(threadId: threadID, turnId: turnID)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func newTask() async {
        guard connectionState == .connected, !isTurnActive, let service else { return }
        lastError = nil
        preferences.threadID = nil
        preferencesStore.save(preferences)

        do {
            let thread = try await service.startOrResumeThread(cwd: cwd, savedThreadId: nil)
            threadInfo = thread
            preferences.threadID = thread.id
            preferencesStore.save(preferences)
            responseText = ""
            toolActivity = []
            turnStatus = nil
            clearPendingRequests()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func answer(_ request: PendingServerRequest, with answer: ServerRequestAnswer) async {
        autoResolutionTasks.removeValue(forKey: request.id)?.cancel()
        guard let service else { return }

        do {
            try await service.respond(requestId: request.id, result: answer.result)
            pendingRequests.removeAll { $0.id == request.id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func receive(_ event: CodexEvent) {
        switch event {
        case let .connected(info):
            connectionInfo = info

        case let .threadReady(info):
            threadInfo = info

        case let .turnStarted(threadID, turnID):
            guard
                threadID == threadInfo?.id,
                isTurnActive,
                activeTurnID == nil || activeTurnID == turnID
            else { return }
            activeTurnID = turnID
            isTurnActive = true

        case let .agentDelta(threadID, turnID, delta):
            guard matchesActiveTurn(threadID: threadID, turnID: turnID) else { return }
            appendResponse(delta)

        case let .itemStarted(threadID, turnID, item):
            guard matchesActiveTurn(threadID: threadID, turnID: turnID) else { return }
            cache(item)
            if let activity = Self.activity(from: item, completed: false) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .itemCompleted(threadID, turnID, item):
            guard matchesActiveTurn(threadID: threadID, turnID: turnID) else { return }
            cache(item)
            if let activity = Self.activity(from: item, completed: true) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .turnCompleted(threadID, turnID, status, message):
            guard matchesActiveTurn(threadID: threadID, turnID: turnID) else { return }
            isTurnActive = false
            activeTurnID = nil
            turnStatus = status
            if let message { lastError = message }
            clearPendingRequests()

        case let .retryingError(threadID, turnID, message, willRetry):
            guard matchesActiveTurn(threadID: threadID, turnID: turnID) else { return }
            lastError = willRetry ? "Retrying: \(message)" : message

        case let .pendingRequest(request):
            if isCollapsed { setCollapsed(false) }
            pendingRequests.removeAll { $0.id == request.id }
            pendingRequests.append(request)
            scheduleAutoResolutionIfNeeded(for: request)

        case let .requestResolved(id):
            guard let id else { return }
            autoResolutionTasks.removeValue(forKey: id)?.cancel()
            pendingRequests.removeAll { $0.id == id }

        case let .compatibilityError(message):
            lastError = message

        case let .disconnected(message):
            connectionState = .disconnected
            isTurnActive = false
            activeTurnID = nil
            lastError = message
            clearPendingRequests()
        }
    }

    func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        preferences.isCollapsed = collapsed
        preferencesStore.save(preferences)
    }

    func saveWindowPosition(x: Double, y: Double) {
        preferences.windowX = x
        preferences.windowY = y
        preferencesStore.save(preferences)
    }

    var savedWindowPosition: (x: Double, y: Double)? {
        guard let x = preferences.windowX, let y = preferences.windowY else { return nil }
        return (x, y)
    }

    func context(for request: PendingServerRequest) -> String? {
        if let command = request.params["command"]?.stringValue { return command }
        if let reason = request.params["reason"]?.stringValue { return reason }
        if let diff = request.params["diff"] { return diff.prettyPrinted }
        if
            let itemID = request.params["itemId"]?.stringValue,
            let item = itemCache[itemID]
        {
            return item.prettyPrinted
        }
        return nil
    }

    private func scheduleAutoResolutionIfNeeded(for request: PendingServerRequest) {
        guard
            request.kind == .userInput,
            let milliseconds = request.autoResolutionMilliseconds,
            milliseconds > 0
        else { return }

        autoResolutionTasks[request.id]?.cancel()
        autoResolutionTasks[request.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard
                !Task.isCancelled,
                let self,
                self.pendingRequests.contains(where: { $0.id == request.id })
            else { return }
            await self.answer(request, with: request.autoResolvedUserInput)
        }
    }

    private func clearPendingRequests() {
        for task in autoResolutionTasks.values { task.cancel() }
        autoResolutionTasks.removeAll()
        pendingRequests.removeAll()
    }

    private func matchesActiveTurn(threadID: String, turnID: String) -> Bool {
        isTurnActive
            && threadID == threadInfo?.id
            && turnID == activeTurnID
    }

    private func appendResponse(_ delta: String) {
        responseText.append(delta)
        guard responseText.utf8.count > Self.maxResponseBytes else { return }

        let marker = Self.responseTruncationMarker
        let contentLimit = Self.maxResponseBytes - marker.utf8.count
        var suffix = responseText.utf8.suffix(contentLimit)[...]
        while let first = suffix.first, first & 0xC0 == 0x80 {
            suffix = suffix.dropFirst()
        }
        responseText = marker + String(decoding: suffix, as: UTF8.self)
    }

    private func cache(_ item: JSONValue) {
        guard let id = item["id"]?.stringValue else { return }
        itemCache[id] = item
        if itemCache.count > 50, let firstKey = itemCache.keys.first {
            itemCache.removeValue(forKey: firstKey)
        }
    }

    private static func activity(from item: JSONValue, completed: Bool) -> ToolActivity? {
        let type = item["type"]?.stringValue ?? "item"
        guard type != "agentMessage" && type != "userMessage" else { return nil }
        let detail = item["command"]?.stringValue
            ?? item["name"]?.stringValue
            ?? item["path"]?.stringValue
        return ToolActivity(
            title: type.replacingOccurrences(of: "_", with: " "),
            detail: detail,
            isComplete: completed
        )
    }
}
