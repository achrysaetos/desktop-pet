import Foundation

enum CodexBridgeError: Error, Equatable, LocalizedError, Sendable {
    case notConnected
    case alreadyConnected
    case malformedResponse(String)
    case repeatedCursor(method: String, cursor: String)
    case requestTimedOut(String)
    case transportClosed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Codex is not connected."
        case .alreadyConnected:
            "Codex is already connected."
        case let .malformedResponse(message):
            "Codex returned an incompatible response: \(message)"
        case let .repeatedCursor(method, cursor):
            "Codex discovery request '\(method)' repeated cursor '\(cursor)'."
        case let .requestTimedOut(method):
            "Codex request '\(method)' timed out."
        case let .transportClosed(message):
            message
        }
    }
}

actor CodexAppServer {
    private let transport: any RPCTransport
    private let requestTimeout: Duration

    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private var pending: [RPCID: PendingRequest] = [:]
    private var nextRequestID: Int64 = 1
    private var connected = false
    private var detectedVersion = "unknown"
    private var shutdownTask: Task<Void, Never>?

    init(
        transport: any RPCTransport,
        requestTimeout: Duration = .seconds(30)
    ) {
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        guard !connected, shutdownTask == nil else {
            throw CodexBridgeError.alreadyConnected
        }

        self.eventHandler = eventHandler
        let startInfo = try await transport.start { [weak self] event in
            await self?.handle(event)
        }

        do {
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams(
                    realtimeEnabled: startInfo.launchMode == .realtimeV3
                )
            )
            try await transport.send(
                RPCWireEncoder.notification(method: "initialized")
            )

            let userAgent = result["userAgent"]?.stringValue
            detectedVersion = CodexVersionPolicy.userAgentVersion(in: userAgent ?? "") ?? "unknown"
            let liveVoiceAvailability = Self.liveVoiceAvailability(
                startInfo: startInfo,
                initializedVersion: detectedVersion
            )
            let warning = Self.compatibilityWarning(
                startInfo: startInfo,
                initializedVersion: detectedVersion
            )
            let info = ConnectionInfo(
                codexVersion: detectedVersion,
                codexHome: result["codexHome"]?.stringValue,
                userAgent: userAgent,
                warning: warning,
                liveVoiceAvailability: liveVoiceAvailability
            )
            connected = true
            await publish(.connected(info))
            return info
        } catch {
            await shutDown(message: error.localizedDescription, publish: false)
            throw error
        }
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        try requireConnection()
        let result = try await request(
            method: "thread/list",
            params: CodexRequestFactory.listThreadsParams(cwd: cwd, limit: limit)
        )
        guard let values = result["data"]?.arrayValue else {
            throw CodexBridgeError.malformedResponse("thread/list omitted data")
        }
        let summaries = try values.map(Self.parseThreadSummary)
        return Array(summaries.lazy.filter { $0.cwd == cwd }.prefix(max(0, limit)))
    }

    func listModels() async throws -> [ModelOption] {
        try requireConnection()
        var cursor: String?
        var requestedCursors: Set<String> = []
        var models: [ModelOption] = []

        while true {
            if let cursor, !requestedCursors.insert(cursor).inserted {
                throw CodexBridgeError.repeatedCursor(method: "model/list", cursor: cursor)
            }
            let result = try await request(
                method: "model/list",
                params: CodexRequestFactory.listModelsParams(cursor: cursor)
            )
            guard let values = result["data"]?.arrayValue else {
                throw CodexBridgeError.malformedResponse("model/list omitted data")
            }
            models.append(contentsOf: try values.map(Self.parseModel))
            cursor = result["nextCursor"]?.stringValue
            guard cursor != nil else { return models }
        }
    }

    func startThread(cwd: String) async throws -> ThreadInfo {
        try requireConnection()
        let result = try await request(
            method: "thread/start",
            params: CodexRequestFactory.startThreadParams(cwd: cwd)
        )
        let info = try Self.parseThread(result, fallbackCWD: cwd)
        await publish(.threadReady(info))
        return info
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try requireConnection()
        let result = try await request(
            method: "thread/resume",
            params: CodexRequestFactory.resumeThreadParams(threadID: threadId, cwd: cwd)
        )
        let info = try Self.parseThread(result, fallbackCWD: cwd)
        await publish(.threadReady(info))
        return info
    }

    func unsubscribeThread(threadId: String) async throws {
        try requireConnection()
        _ = try await request(
            method: "thread/unsubscribe",
            params: CodexRequestFactory.unsubscribeThreadParams(threadID: threadId)
        )
    }

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        try requireConnection()
        let result = try await request(
            method: "turn/start",
            params: CodexRequestFactory.startTurnParams(
                threadID: threadId,
                text: text,
                overrides: overrides
            )
        )
        guard let id = result["turn"]?["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/start omitted turn.id")
        }
        return TurnInfo(id: id)
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {
        try requireConnection()
        let result = try await request(
            method: "turn/steer",
            params: CodexRequestFactory.steerTurnParams(
                threadID: threadId,
                expectedTurnID: expectedTurnId,
                text: text
            )
        )
        guard let turnID = result["turnId"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/steer omitted turnId")
        }
        guard turnID == expectedTurnId else {
            throw CodexBridgeError.malformedResponse(
                "turn/steer returned unexpected turnId '\(turnID)'"
            )
        }
    }

    func interrupt(threadId: String, turnId: String) async throws {
        try requireConnection()
        _ = try await request(
            method: "turn/interrupt",
            params: CodexRequestFactory.interruptParams(
                threadID: threadId,
                turnID: turnId
            )
        )
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        try requireConnection()
        try await transport.send(RPCWireEncoder.response(id: requestId, result: result))
    }

    func disconnect() async {
        await shutDown(message: "Disconnected", publish: false)
    }

    private func request(method: String, params: JSONValue) async throws -> JSONValue {
        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let data = try RPCWireEncoder.request(id: id, method: method, params: params)
        let timeout = requestTimeout

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    await self?.timeOutRequest(id: id, method: method)
                }
                pending[id] = PendingRequest(
                    continuation: continuation,
                    timeoutTask: timeoutTask
                )
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.transport.send(data)
                    } catch {
                        await self.finishRequest(id: id, with: .failure(error))
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.finishRequest(
                    id: id,
                    with: .failure(CancellationError())
                )
            }
        }
    }

    private func handle(_ event: RPCTransportEvent) async {
        guard shutdownTask == nil else { return }
        switch event {
        case let .line(data):
            do {
                try await handle(RPCMessageCodec.decode(data))
            } catch {
                scheduleShutdown(
                    message: "Malformed app-server message from Codex \(detectedVersion): \(error.localizedDescription)",
                    publish: true
                )
            }

        case let .failed(message):
            scheduleShutdown(message: message, publish: true)

        case let .terminated(exitCode, stderrTail):
            let suffix = stderrTail.isEmpty ? "" : "\n\(stderrTail)"
            await shutDown(
                message: "codex app-server exited with status \(exitCode).\(suffix)",
                publish: true
            )
        }
    }

    private func handle(_ message: RPCMessage) async throws {
        switch message {
        case let .response(id, result):
            finishRequest(id: id, with: .success(result))

        case let .failure(id, error):
            finishRequest(id: id, with: .failure(error))

        case let .notification(method, params):
            switch try CodexEventMapper.map(method: method, params: params) {
            case let .event(event):
                await publish(event)
            case .ignored:
                break
            case let .realtimeInvalid(threadID, message):
                await publish(.realtimeProtocolError(threadID: threadID, message: message))
            }

        case let .request(id, method, params):
            let request = PendingServerRequest(id: id, method: method, params: params)
            if request.kind == .unsupported {
                try await transport.send(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32601,
                            message: "Method not supported by DesktopPet: \(method)",
                            data: nil
                        )
                    )
                )
                await publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
                    )
                )
            } else if let validationError = request.validationError {
                try await transport.send(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32602,
                            message: "Invalid params for DesktopPet: \(validationError)",
                            data: nil
                        )
                    )
                )
                await publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Invalid parameters for app-server request '\(method)' from Codex \(detectedVersion): \(validationError)."
                    )
                )
            } else {
                await publish(.pendingRequest(request))
            }
        }
    }

    private func finishRequest(id: RPCID, with completion: RequestCompletion) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeoutTask.cancel()
        switch completion {
        case let .success(result):
            request.continuation.resume(returning: result)
        case let .failure(error):
            request.continuation.resume(throwing: error)
        }
    }

    private func timeOutRequest(id: RPCID, method: String) async {
        guard pending[id] != nil else { return }
        let error = CodexBridgeError.requestTimedOut(method)
        finishRequest(id: id, with: .failure(error))
        await shutDown(message: error.localizedDescription, publish: true)
    }

    private func shutDown(message: String, publish: Bool) async {
        let task = beginShutdown(message: message, publish: publish)
        await task.value
    }

    private func scheduleShutdown(message: String, publish: Bool) {
        _ = beginShutdown(message: message, publish: publish)
    }

    private func beginShutdown(message: String, publish: Bool) -> Task<Void, Never> {
        if let shutdownTask { return shutdownTask }
        connected = false
        let task = Task { [weak self] in
            guard let self else { return }
            await self.completeShutdown(message: message, publish: publish)
        }
        shutdownTask = task
        return task
    }

    private func completeShutdown(message: String, publish: Bool) async {
        let error = CodexBridgeError.transportClosed(message)
        let requests = Array(pending.values)
        pending.removeAll()
        for request in requests {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
        await transport.stop()
        if publish {
            await self.publish(.disconnected(message))
        }
        eventHandler = nil
        shutdownTask = nil
    }

    private func publish(_ event: CodexEvent) async {
        await eventHandler?(event)
    }

    private func requireConnection() throws {
        guard connected else { throw CodexBridgeError.notConnected }
    }

    private static func parseThread(_ value: JSONValue, fallbackCWD: String) throws -> ThreadInfo {
        guard let thread = value["thread"], let id = thread["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("thread response omitted thread.id")
        }
        let recency = thread["recencyAt"]?.int64Value
            ?? thread["updatedAt"]?.int64Value
            ?? 0
        return ThreadInfo(
            id: id,
            name: thread["name"]?.stringValue,
            preview: thread["preview"]?.stringValue ?? "",
            cwd: value["cwd"]?.stringValue ?? thread["cwd"]?.stringValue ?? fallbackCWD,
            recencyDate: Date(timeIntervalSince1970: TimeInterval(recency)),
            runtimeStatus: try parseThreadStatus(thread["status"]),
            model: value["model"]?.stringValue,
            sandbox: value["sandbox"]?.displayString,
            approvalPolicy: value["approvalPolicy"]?.displayString,
            approvalsReviewer: value["approvalsReviewer"]?.displayString
        )
    }

    private static func parseThreadSummary(_ value: JSONValue) throws -> ThreadSummary {
        guard
            let id = value["id"]?.stringValue,
            let preview = value["preview"]?.stringValue,
            let cwd = value["cwd"]?.stringValue,
            let recency = value["recencyAt"]?.int64Value ?? value["updatedAt"]?.int64Value
        else {
            throw CodexBridgeError.malformedResponse(
                "thread/list item omitted id, preview, cwd, or recency timestamp"
            )
        }
        return ThreadSummary(
            id: id,
            name: value["name"]?.stringValue,
            preview: preview,
            cwd: cwd,
            recencyDate: Date(timeIntervalSince1970: TimeInterval(recency))
        )
    }

    private static func parseModel(_ value: JSONValue) throws -> ModelOption {
        guard
            let id = value["id"]?.stringValue,
            let model = value["model"]?.stringValue,
            let displayName = value["displayName"]?.stringValue,
            let description = value["description"]?.stringValue,
            let isDefault = value["isDefault"]?.boolValue
        else {
            throw CodexBridgeError.malformedResponse(
                "model/list item omitted id, model, displayName, description, or isDefault"
            )
        }
        return ModelOption(
            id: id,
            model: model,
            displayName: displayName,
            description: description,
            isDefault: isDefault
        )
    }

    private static func parseThreadStatus(_ value: JSONValue?) throws -> ThreadRuntimeStatus {
        guard let value else { return .notLoaded }
        guard value.objectValue != nil, let rawValue = value["type"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("thread status omitted type")
        }
        return ThreadRuntimeStatus(rawValue)
    }

    private static func liveVoiceAvailability(
        startInfo: RPCTransportStartInfo,
        initializedVersion: String
    ) -> LiveVoiceAvailability {
        switch startInfo.preflight {
        case .verified where startInfo.launchMode == .realtimeV3:
            guard CodexVersionPolicy.isExactVerifiedRelease(initializedVersion) else {
                return .unavailable(
                    .launchVersionDisagreement(
                        expected: CodexVersionPolicy.verifiedVersion,
                        preflight: CodexVersionPolicy.verifiedVersion,
                        initialized: initializedVersion
                    )
                )
            }
            return .available
        case let .unsupported(version):
            if version != nil {
                return .unavailable(
                    .unsupportedCodexVersion(
                        expected: CodexVersionPolicy.verifiedVersion,
                        detected: initializedVersion
                    )
                )
            }
            return .unavailable(
                .versionCheckUnavailable(expected: CodexVersionPolicy.verifiedVersion)
            )
        case .unavailable, .verified:
            return .unavailable(
                .versionCheckUnavailable(expected: CodexVersionPolicy.verifiedVersion)
            )
        }
    }

    private static func compatibilityWarning(
        startInfo: RPCTransportStartInfo,
        initializedVersion: String
    ) -> String? {
        let expected = CodexVersionPolicy.verifiedVersion
        let launchAndInitializeAgree: Bool
        switch startInfo.preflight {
        case .verified:
            launchAndInitializeAgree = initializedVersion == expected
        case let .unsupported(version):
            launchAndInitializeAgree = version == initializedVersion
        case .unavailable:
            launchAndInitializeAgree = false
        }
        guard initializedVersion != expected || !launchAndInitializeAgree else { return nil }
        return "Verified with Codex \(expected); detected \(initializedVersion)."
    }
}

private struct PendingRequest {
    let continuation: CheckedContinuation<JSONValue, any Error>
    let timeoutTask: Task<Void, Never>
}

private enum RequestCompletion {
    case success(JSONValue)
    case failure(any Error)
}

extension JSONValue {
    var displayString: String {
        switch self {
        case .null: "null"
        case let .bool(value): value ? "true" : "false"
        case let .number(value):
            Int64(exactly: value).map(String.init) ?? String(value)
        case let .string(value): value
        case .array, .object:
            (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "unknown"
        }
    }

    var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(data: encoder.encode(self), encoding: .utf8)) ?? displayString
    }
}
