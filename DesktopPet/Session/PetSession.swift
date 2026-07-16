import Combine
import Foundation

protocol CodexServing: Sendable {
    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo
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

struct ApprovalDetail: Identifiable, Equatable, Sendable {
    let label: String
    let value: String

    var id: String { label }
}

private struct FileChangeDisplayContext {
    let text: String
    let byteCount: Int
}

@MainActor
final class PetSession: ObservableObject {
    typealias ServiceFactory = @Sendable () -> any CodexServing

    static let responseTextByteLimit = 2 * 1024 * 1024
    static let responseTruncationMarker = "\n\n[Response truncated.]"
    private static let fileChangeContextCountLimit = 32
    private static let fileChangeContextByteLimit = 8 * 1024 * 1024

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
    private var autoResolutionTasks: [RPCID: Task<Void, Never>] = [:]
    private var respondingRequestIDs: Set<RPCID> = []
    private var responseTextByteCount = 0
    private var responseWasTruncated = false
    private var fileChangeContexts: [String: FileChangeDisplayContext] = [:]
    private var fileChangeContextByteCount = 0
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
        self.init(
            serviceFactory: { CodexAppServer.live() },
            preferencesStore: UserDefaultsPetPreferencesStore(),
            cwd: "/Users/lecktang/Documents/desktop-pet"
        )
    }

    func connect() async {
        guard connectionState != .connecting else { return }
        connectionState = .connecting
        lastError = nil
        clearPendingRequests()
        clearFileChangeContexts()
        if let service {
            await service.disconnect()
        }

        let newService = serviceFactory()
        service = newService

        do {
            connectionInfo = try await newService.connect { [weak self] event in
                await self?.receive(event)
            }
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
            await newService.disconnect()
        }
    }

    func reconnect() async {
        // Deliberately does not retain or resend the interrupted prompt.
        isTurnActive = false
        activeTurnID = nil
        await connect()
    }

    func shutdown() async {
        clearPendingRequests()
        clearFileChangeContexts()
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
        resetResponseText()
        clearFileChangeContexts()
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
        clearPendingRequests()
        clearFileChangeContexts()

        do {
            let thread = try await service.startOrResumeThread(cwd: cwd, savedThreadId: nil)
            threadInfo = thread
            preferences.threadID = thread.id
            preferencesStore.save(preferences)
            resetResponseText()
            toolActivity = []
            turnStatus = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func answer(_ request: PendingServerRequest, with answer: ServerRequestAnswer) async {
        guard
            connectionState == .connected,
            let service,
            !respondingRequestIDs.contains(request.id),
            let index = pendingRequests.firstIndex(of: request)
        else { return }

        respondingRequestIDs.insert(request.id)
        autoResolutionTasks.removeValue(forKey: request.id)?.cancel()
        pendingRequests.remove(at: index)

        do {
            try await service.respond(requestId: request.id, result: answer.result)
        } catch {
            guard respondingRequestIDs.remove(request.id) != nil else { return }
            guard connectionState == .connected, self.service != nil else { return }
            lastError = error.localizedDescription
            guard !pendingRequests.contains(where: { $0.id == request.id }) else { return }
            pendingRequests.insert(request, at: min(index, pendingRequests.count))
        }
    }

    func receive(_ event: CodexEvent) {
        switch event {
        case let .connected(info):
            connectionInfo = info

        case let .threadReady(info):
            threadInfo = info

        case let .turnStarted(_, id):
            clearFileChangeContexts()
            activeTurnID = id
            isTurnActive = true

        case let .agentDelta(_, _, _, delta):
            appendResponse(delta)

        case let .itemStarted(_, _, item):
            cacheFileChange(item)
            if let activity = Self.activity(from: item, completed: false) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .itemCompleted(_, _, item):
            cacheFileChange(item)
            if let activity = Self.activity(from: item, completed: true) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .turnCompleted(_, _, status, message):
            isTurnActive = false
            activeTurnID = nil
            turnStatus = status
            if let message { lastError = message }
            clearPendingRequests()
            clearFileChangeContexts()

        case let .retryingError(_, _, message, willRetry):
            lastError = willRetry ? "Retrying: \(message)" : message

        case .threadStatusChanged:
            break

        case let .pendingRequest(request):
            guard !respondingRequestIDs.contains(request.id) else { return }
            if isCollapsed { setCollapsed(false) }
            pendingRequests.removeAll { $0.id == request.id }
            pendingRequests.append(request)
            scheduleAutoResolutionIfNeeded(for: request)

        case let .requestResolved(_, id):
            respondingRequestIDs.remove(id)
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
            clearFileChangeContexts()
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

    func approvalDetails(for request: PendingServerRequest) -> [ApprovalDetail] {
        var details: [ApprovalDetail] = []

        func append(_ label: String, _ value: JSONValue?) {
            guard let value, value != .null else { return }
            details.append(
                ApprovalDetail(
                    label: label,
                    value: value.stringValue ?? value.prettyPrinted
                )
            )
        }

        append("Command", request.params["command"])
        append("Command actions", request.params["commandActions"])
        append("Working directory", request.params["cwd"])
        append("Reason", request.params["reason"])
        append("Diff", request.params["diff"])
        if request.kind == .fileApproval {
            if let context = fileChangeContext(for: request) {
                details.append(ApprovalDetail(label: "Requested changes", value: context.text))
            } else {
                details.append(
                    ApprovalDetail(
                        label: "Requested changes unavailable",
                        value: "The file-change details were unavailable or exceeded the display budget. Allowing this request is disabled."
                    )
                )
            }
        }
        append("Granted write root", request.params["grantRoot"])
        append("Network access", request.params["networkApprovalContext"])
        append("Additional permissions", request.params["additionalPermissions"])
        append("Execution policy amendment", request.params["proposedExecpolicyAmendment"])
        append("Network policy amendments", request.params["proposedNetworkPolicyAmendments"])
        return details
    }

    func approvalDecisions(for request: PendingServerRequest) -> [ApprovalDecision] {
        let decisions = request.availableApprovalDecisions
        guard request.kind == .fileApproval, fileChangeContext(for: request) == nil else {
            return decisions
        }
        return decisions.filter { $0 == .decline || $0 == .cancel }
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
            self.autoResolutionTasks.removeValue(forKey: request.id)
            await self.answer(request, with: request.autoResolvedUserInput)
        }
    }

    private func clearPendingRequests() {
        for task in autoResolutionTasks.values { task.cancel() }
        autoResolutionTasks.removeAll()
        respondingRequestIDs.removeAll()
        pendingRequests.removeAll()
    }

    private func cacheFileChange(_ item: JSONValue) {
        guard
            item["type"]?.stringValue == "fileChange",
            let id = item["id"]?.stringValue
        else { return }

        if let previous = fileChangeContexts.removeValue(forKey: id) {
            fileChangeContextByteCount -= previous.byteCount
        }

        let text = item.prettyPrinted
        let byteCount = text.utf8.count
        guard
            fileChangeContexts.count < Self.fileChangeContextCountLimit,
            byteCount <= Self.fileChangeContextByteLimit - fileChangeContextByteCount
        else { return }

        fileChangeContexts[id] = FileChangeDisplayContext(text: text, byteCount: byteCount)
        fileChangeContextByteCount += byteCount
    }

    private func fileChangeContext(
        for request: PendingServerRequest
    ) -> FileChangeDisplayContext? {
        guard let itemID = request.params["itemId"]?.stringValue else { return nil }
        return fileChangeContexts[itemID]
    }

    private func clearFileChangeContexts() {
        fileChangeContexts.removeAll()
        fileChangeContextByteCount = 0
    }

    private func resetResponseText() {
        responseText = ""
        responseTextByteCount = 0
        responseWasTruncated = false
    }

    private func appendResponse(_ delta: String) {
        guard !responseWasTruncated else { return }
        let deltaByteCount = delta.utf8.count
        if responseTextByteCount + deltaByteCount <= Self.responseTextByteLimit {
            responseText.append(delta)
            responseTextByteCount += deltaByteCount
            return
        }

        let contentLimit = Self.responseTextByteLimit - Self.responseTruncationMarker.utf8.count
        let retained = Self.utf8Prefix(responseText, byteLimit: contentLimit)
        let remaining = contentLimit - retained.utf8.count
        let appended = Self.utf8Prefix(delta, byteLimit: remaining)
        responseText = retained + appended + Self.responseTruncationMarker
        responseTextByteCount = responseText.utf8.count
        responseWasTruncated = true
    }

    private static func utf8Prefix(_ value: String, byteLimit: Int) -> String {
        guard byteLimit > 0 else { return "" }
        let data = Data(value.utf8)
        guard data.count > byteLimit else { return value }

        var length = byteLimit
        while length > 0 {
            if let prefix = String(data: Data(data.prefix(length)), encoding: .utf8) {
                return prefix
            }
            length -= 1
        }
        return ""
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
