import Combine
import Foundation

protocol CodexServing: Sendable {
    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo
    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary]
    func listModels() async throws -> [ModelOption]
    func startThread(cwd: String) async throws -> ThreadInfo
    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo
    func unsubscribeThread(threadId: String) async throws
    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo
    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws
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
    @Published private(set) var selectedFolderPath: String?
    @Published private(set) var recentThreads: [ThreadSummary] = []
    @Published private(set) var modelOptions: [ModelOption] = []
    @Published private(set) var resumedThreadInfo: ThreadInfo?
    @Published private(set) var discoveryWarning: String?
    @Published private(set) var isSwitchingThread = false
    @Published private(set) var effectiveModel: String?
    @Published private(set) var effectiveReviewer: ApprovalsReviewer?
    @Published private(set) var pendingOverrides = TurnOverrides.inherited
    @Published private(set) var petOwnedTurnID: String?
    @Published private(set) var isSubmittingInput = false
    @Published private(set) var activeTurnID: String?
    @Published private(set) var isTurnActive = false
    @Published private(set) var responseText = ""
    @Published private(set) var toolActivity: [ToolActivity] = []
    @Published private(set) var pendingRequests: [PendingServerRequest] = []
    @Published private(set) var respondingRequestIDs: Set<RPCID> = []
    @Published private(set) var lastError: String?
    @Published private(set) var operationalError: String?
    @Published private(set) var turnStatus: TurnStatus?
    @Published private(set) var isCollapsed: Bool

    private let serviceFactory: ServiceFactory
    private let preferencesStore: any PetPreferencesStoring

    private var service: (any CodexServing)?
    private var autoResolutionTasks: [RPCID: Task<Void, Never>] = [:]
    private var responseTextByteCount = 0
    private var responseWasTruncated = false
    private var fileChangeContexts: [String: FileChangeDisplayContext] = [:]
    private var fileChangeContextByteCount = 0
    private var preferences: PetPreferences

    init(
        serviceFactory: @escaping ServiceFactory,
        preferencesStore: any PetPreferencesStoring,
        cwd: String? = nil
    ) {
        self.serviceFactory = serviceFactory
        self.preferencesStore = preferencesStore
        preferences = preferencesStore.load()
        if preferences.selectedFolderPath == nil, let cwd, !cwd.isEmpty {
            preferences.selectedFolderPath = cwd
        }
        selectedFolderPath = preferences.selectedFolderPath
        isCollapsed = preferences.isCollapsed
    }

    convenience init() {
        self.init(
            serviceFactory: { CodexAppServer.live() },
            preferencesStore: UserDefaultsPetPreferencesStore()
        )
    }

    func connect() async {
        guard connectionState != .connecting else { return }
        connectionState = .connecting
        connectionInfo = nil
        lastError = nil
        operationalError = nil
        discoveryWarning = nil
        recentThreads = []
        modelOptions = []
        resumedThreadInfo = nil
        threadInfo = nil
        selectedFolderPath = nil
        effectiveModel = nil
        effectiveReviewer = nil
        pendingOverrides = .inherited
        petOwnedTurnID = nil
        isSubmittingInput = false
        activeTurnID = nil
        isTurnActive = false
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

            guard let folder = Self.normalizedDirectory(preferences.selectedFolderPath) else {
                if preferences.selectedFolderPath != nil || preferences.threadID != nil {
                    preferences.selectedFolderPath = nil
                    preferences.threadID = nil
                    preferencesStore.save(preferences)
                }
                connectionState = .connected
                await refreshModels(using: newService)
                return
            }

            selectedFolderPath = folder
            let loaded: (thread: ThreadInfo, resumed: Bool)
            if let savedThreadID = preferences.threadID, !savedThreadID.isEmpty {
                do {
                    loaded = (
                        try await newService.resumeThread(threadId: savedThreadID, cwd: folder),
                        true
                    )
                } catch {
                    guard Self.isUnavailableResume(error) else { throw error }
                    loaded = (try await newService.startThread(cwd: folder), false)
                }
            } else {
                loaded = (try await newService.startThread(cwd: folder), false)
            }
            commitSelection(folder: folder, thread: loaded.thread, resumed: loaded.resumed)
            connectionState = .connected
            await refreshDiscovery(using: newService, cwd: folder)
        } catch {
            connectionState = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            connectionInfo = nil
            threadInfo = nil
            effectiveModel = nil
            effectiveReviewer = nil
            pendingOverrides = .inherited
            await newService.disconnect()
            service = nil
        }
    }

    func reconnect() async {
        // Deliberately does not retain or resend the interrupted prompt.
        isTurnActive = false
        activeTurnID = nil
        petOwnedTurnID = nil
        isSubmittingInput = false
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
        connectionInfo = nil
        threadInfo = nil
        effectiveModel = nil
        effectiveReviewer = nil
        pendingOverrides = .inherited
        isTurnActive = false
        activeTurnID = nil
        petOwnedTurnID = nil
        isSubmittingInput = false
    }

    func send() async {
        guard
            connectionState == .connected,
            !isTurnActive,
            !isSubmittingInput,
            let service,
            let threadID = threadInfo?.id
        else { return }

        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let overrides = pendingOverrides
        composerText = ""
        resetResponseText()
        clearFileChangeContexts()
        toolActivity = []
        turnStatus = nil
        lastError = nil
        operationalError = nil
        isSubmittingInput = true
        defer { isSubmittingInput = false }

        do {
            let turn = try await service.startTurn(
                threadId: threadID,
                text: text,
                overrides: overrides
            )
            activeTurnID = turn.id
            petOwnedTurnID = turn.id
            isTurnActive = true
            if let model = overrides.model { effectiveModel = model }
            if let reviewer = overrides.approvalsReviewer { effectiveReviewer = reviewer }
            pendingOverrides = .inherited
        } catch {
            isTurnActive = false
            activeTurnID = nil
            petOwnedTurnID = nil
            restoreCapturedText(text)
            lastError = error.localizedDescription
        }
    }

    func steer() async {
        guard
            connectionState == .connected,
            isTurnActive,
            !isSubmittingInput,
            let service,
            let threadID = threadInfo?.id,
            let turnID = petOwnedTurnID
        else { return }

        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        composerText = ""
        isSubmittingInput = true
        lastError = nil
        operationalError = nil
        defer { isSubmittingInput = false }

        do {
            try await service.steerTurn(
                threadId: threadID,
                expectedTurnId: turnID,
                text: text
            )
        } catch {
            restoreCapturedText(text)
            lastError = error.localizedDescription
        }
    }

    func stop() async {
        guard
            let service,
            let threadID = threadInfo?.id,
            let turnID = petOwnedTurnID
        else { return }

        do {
            try await service.interrupt(threadId: threadID, turnId: turnID)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func selectModel(_ model: String?) {
        let selection = model?.isEmpty == true ? nil : model
        pendingOverrides.model = selection == effectiveModel ? nil : selection
    }

    func selectReviewer(_ reviewer: ApprovalsReviewer?) {
        guard canOverrideReviewer else {
            pendingOverrides.approvalsReviewer = nil
            return
        }
        pendingOverrides.approvalsReviewer = reviewer == effectiveReviewer ? nil : reviewer
    }

    var canOverrideReviewer: Bool {
        threadInfo != nil && threadInfo?.approvalPolicy != "never"
    }

    var isExternallyActive: Bool {
        isTurnActive && petOwnedTurnID == nil
    }

    var canSteer: Bool {
        isTurnActive && petOwnedTurnID != nil
    }

    var healthState: PetHealthState {
        let actionableRequests = pendingRequests.filter {
            !respondingRequestIDs.contains($0.id)
        }
        return Self.deriveHealthState(
            connectionState: connectionState,
            isSwitchingThread: isSwitchingThread,
            isStartingTurn: isSubmittingInput && !isTurnActive,
            hasFolder: selectedFolderPath != nil,
            threadStatus: isTurnActive ? .active : threadInfo?.runtimeStatus,
            hasActionableApproval: actionableRequests.contains(where: \.isApproval),
            hasActionableInput: actionableRequests.contains(where: \.isInput),
            operationalError: operationalError
        )
    }

    static func deriveHealthState(
        connectionState: PetConnectionState,
        isSwitchingThread: Bool,
        isStartingTurn: Bool,
        hasFolder: Bool,
        threadStatus: ThreadRuntimeStatus?,
        hasActionableApproval: Bool,
        hasActionableInput: Bool,
        operationalError: String?
    ) -> PetHealthState {
        if let operationalError { return .error(operationalError) }
        if case let .failed(message) = connectionState { return .error(message) }
        if threadStatus == .systemError {
            return .error("Codex reported a system error.")
        }
        if connectionState == .disconnected { return .offline }
        if
            connectionState == .connecting
                || isSwitchingThread
                || isStartingTurn
        {
            return .connecting
        }
        guard connectionState == .connected else { return .unknown }
        guard hasFolder, let threadStatus else { return .needsFolder }
        if hasActionableApproval && hasActionableInput { return .needsAttention }
        if hasActionableApproval { return .needsApproval }
        if hasActionableInput { return .needsInput }
        switch threadStatus {
        case .active: return .working
        case .idle: return .ready
        case .notLoaded, .unknown: return .unknown
        case .systemError: return .error("Codex reported a system error.")
        }
    }

    func newTask() async {
        guard
            connectionState == .connected,
            !isTurnActive,
            let service,
            let folder = selectedFolderPath
        else { return }
        await replaceSelection(folder: folder, resumed: false) {
            try await service.startThread(cwd: folder)
        }
    }

    func selectFolder(_ url: URL) async {
        guard
            connectionState == .connected,
            !isTurnActive,
            let service
        else { return }
        guard let folder = Self.normalizedDirectory(url.path) else {
            lastError = "The selected folder is unavailable."
            return
        }
        await replaceSelection(folder: folder, resumed: false) {
            try await service.startThread(cwd: folder)
        }
    }

    func resumeRecentThread(_ summary: ThreadSummary) async {
        guard
            connectionState == .connected,
            !isTurnActive,
            let service,
            let folder = selectedFolderPath,
            summary.cwd == folder
        else { return }
        await replaceSelection(folder: folder, resumed: true) {
            try await service.resumeThread(threadId: summary.id, cwd: folder)
        }
    }

    func answer(_ request: PendingServerRequest, with answer: ServerRequestAnswer) async {
        guard
            connectionState == .connected,
            let service,
            !respondingRequestIDs.contains(request.id),
            pendingRequests.contains(request)
        else { return }

        respondingRequestIDs.insert(request.id)
        autoResolutionTasks.removeValue(forKey: request.id)?.cancel()

        do {
            try await service.respond(requestId: request.id, result: answer.result)
        } catch {
            guard respondingRequestIDs.remove(request.id) != nil else { return }
            guard connectionState == .connected, self.service != nil else { return }
            lastError = error.localizedDescription
        }
    }

    private func replaceSelection(
        folder: String,
        resumed: Bool,
        operation: () async throws -> ThreadInfo
    ) async {
        guard let service else { return }
        isSwitchingThread = true
        lastError = nil
        defer { isSwitchingThread = false }

        do {
            let candidate = try await operation()
            let previous = threadInfo
            commitSelection(folder: folder, thread: candidate, resumed: resumed)
            operationalError = nil
            if
                let previous,
                previous.id != candidate.id,
                previous.runtimeStatus == .idle
            {
                try? await service.unsubscribeThread(threadId: previous.id)
            }
            await refreshDiscovery(using: service, cwd: folder)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func commitSelection(folder: String, thread: ThreadInfo, resumed: Bool) {
        clearPendingRequests()
        clearFileChangeContexts()
        resetResponseText()
        toolActivity = []
        turnStatus = nil
        activeTurnID = nil
        petOwnedTurnID = nil
        isSubmittingInput = false
        isTurnActive = thread.runtimeStatus == .active
        effectiveModel = thread.effectiveModel
        effectiveReviewer = thread.effectiveReviewer
        pendingOverrides = .inherited
        selectedFolderPath = folder
        threadInfo = thread
        resumedThreadInfo = resumed ? thread : nil
        preferences.selectedFolderPath = folder
        preferences.threadID = thread.id
        preferencesStore.save(preferences)
    }

    private func refreshDiscovery(using service: any CodexServing, cwd: String) async {
        discoveryWarning = nil
        do {
            recentThreads = try await service.listRecentThreads(cwd: cwd, limit: 10)
                .filter { $0.cwd == cwd }
                .sorted { $0.recencyDate > $1.recencyDate }
                .prefix(10)
                .map { $0 }
        } catch {
            recentThreads = []
            appendDiscoveryWarning("Recent tasks unavailable: \(error.localizedDescription)")
        }
        await refreshModels(using: service)
    }

    private func refreshModels(using service: any CodexServing) async {
        do {
            modelOptions = try await service.listModels()
        } catch {
            modelOptions = []
            appendDiscoveryWarning("Models unavailable: \(error.localizedDescription)")
        }
    }

    private func appendDiscoveryWarning(_ warning: String) {
        if let discoveryWarning {
            self.discoveryWarning = discoveryWarning + "\n" + warning
        } else {
            discoveryWarning = warning
        }
    }

    private static func normalizedDirectory(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        var isDirectory = ObjCBool(false)
        guard
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }
        return url.path
    }

    private static func isUnavailableResume(_ error: any Error) -> Bool {
        guard let rpcError = error as? RPCError else { return false }
        return rpcError.code == -32600
    }

    func receive(_ event: CodexEvent) {
        switch event {
        case let .connected(info):
            connectionInfo = info

        case .threadReady:
            break

        case let .turnStarted(threadID, id):
            guard threadID == threadInfo?.id else { return }
            clearFileChangeContexts()
            activeTurnID = id
            isTurnActive = true

        case let .agentDelta(threadID, turnID, _, delta):
            guard
                threadID == threadInfo?.id,
                turnID == petOwnedTurnID
            else { return }
            appendResponse(delta)

        case let .itemStarted(threadID, turnID, item):
            guard
                threadID == threadInfo?.id,
                turnID == petOwnedTurnID
            else { return }
            cacheFileChange(item)
            if let activity = Self.activity(from: item, completed: false) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .itemCompleted(threadID, turnID, item):
            guard
                threadID == threadInfo?.id,
                turnID == petOwnedTurnID
            else { return }
            cacheFileChange(item)
            if let activity = Self.activity(from: item, completed: true) {
                toolActivity.append(activity)
                if toolActivity.count > 30 {
                    toolActivity.removeFirst(toolActivity.count - 30)
                }
            }

        case let .turnCompleted(threadID, turnID, status, message):
            guard threadID == threadInfo?.id else { return }
            if let petOwnedTurnID {
                guard turnID == petOwnedTurnID else { return }
                self.petOwnedTurnID = nil
            } else {
                guard activeTurnID == turnID || threadInfo?.runtimeStatus == .active else {
                    return
                }
            }
            isTurnActive = false
            activeTurnID = nil
            turnStatus = status
            if let message { lastError = message }
            if status == .failed {
                operationalError = message ?? "Codex turn failed."
            } else {
                operationalError = nil
            }
            if let threadInfo {
                self.threadInfo = threadInfo.updating(runtimeStatus: .idle)
            }
            clearPendingRequests()
            clearFileChangeContexts()

        case let .retryingError(threadID, turnID, message, willRetry):
            guard
                threadID == threadInfo?.id,
                turnID == petOwnedTurnID
            else { return }
            lastError = willRetry ? "Retrying: \(message)" : message
            if !willRetry { operationalError = message }

        case let .threadStatusChanged(threadID, status):
            guard threadID == threadInfo?.id, let threadInfo else { return }
            self.threadInfo = threadInfo.updating(runtimeStatus: status)
            isTurnActive = status == .active

        case let .pendingRequest(request):
            guard
                request.threadID == threadInfo?.id,
                !respondingRequestIDs.contains(request.id)
            else { return }
            if isCollapsed { setCollapsed(false) }
            pendingRequests.removeAll { $0.id == request.id }
            pendingRequests.append(request)
            scheduleAutoResolutionIfNeeded(for: request)

        case let .requestResolved(threadID, id):
            guard threadID == threadInfo?.id else { return }
            respondingRequestIDs.remove(id)
            autoResolutionTasks.removeValue(forKey: id)?.cancel()
            pendingRequests.removeAll { $0.id == id }

        case let .compatibilityError(message):
            lastError = message
            operationalError = message

        case let .disconnected(message):
            connectionState = .disconnected
            connectionInfo = nil
            threadInfo = nil
            effectiveModel = nil
            effectiveReviewer = nil
            pendingOverrides = .inherited
            isTurnActive = false
            activeTurnID = nil
            petOwnedTurnID = nil
            isSubmittingInput = false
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

    private func restoreCapturedText(_ text: String) {
        guard composerText != text else { return }
        if composerText.isEmpty {
            composerText = text
        } else {
            composerText = text + "\n" + composerText
        }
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
