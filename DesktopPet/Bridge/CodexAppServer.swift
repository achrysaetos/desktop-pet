import Foundation

enum CodexBridgeError: Error, Equatable, LocalizedError, Sendable {
    case notConnected
    case alreadyConnected
    case malformedResponse(String)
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
        case let .requestTimedOut(method):
            "Codex request '\(method)' timed out."
        case let .transportClosed(message):
            message
        }
    }
}

actor CodexAppServer {
    private static let verifiedVersion = "0.144.4"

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
        try await transport.start { [weak self] event in
            await self?.handle(event)
        }

        do {
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams
            )
            try await transport.send(
                RPCWireEncoder.notification(method: "initialized")
            )

            let userAgent = result["userAgent"]?.stringValue
            detectedVersion = Self.extractVersion(from: userAgent ?? "") ?? "unknown"
            let warning = detectedVersion == Self.verifiedVersion
                ? nil
                : "Verified with Codex \(Self.verifiedVersion); detected \(detectedVersion)."
            let info = ConnectionInfo(
                codexVersion: detectedVersion,
                codexHome: result["codexHome"]?.stringValue,
                userAgent: userAgent,
                warning: warning
            )
            connected = true
            await publish(.connected(info))
            return info
        } catch {
            await shutDown(message: error.localizedDescription, publish: false)
            throw error
        }
    }

    func startOrResumeThread(cwd: String, savedThreadId: String?) async throws -> ThreadInfo {
        try requireConnection()

        let result: JSONValue
        if let savedThreadId, !savedThreadId.isEmpty {
            do {
                result = try await request(
                    method: "thread/resume",
                    params: CodexRequestFactory.resumeThreadParams(
                        threadID: savedThreadId,
                        cwd: cwd
                    )
                )
            } catch let error as RPCError where error.code == -32600 {
                result = try await request(
                    method: "thread/start",
                    params: CodexRequestFactory.startThreadParams(cwd: cwd)
                )
            }
        } else {
            result = try await request(
                method: "thread/start",
                params: CodexRequestFactory.startThreadParams(cwd: cwd)
            )
        }

        let info = try Self.parseThread(result, fallbackCWD: cwd)
        await publish(.threadReady(info))
        return info
    }

    func startTurn(threadId: String, text: String) async throws -> TurnInfo {
        try requireConnection()
        let result = try await request(
            method: "turn/start",
            params: CodexRequestFactory.startTurnParams(threadID: threadId, text: text)
        )
        guard let id = result["turn"]?["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/start omitted turn.id")
        }
        return TurnInfo(id: id)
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
            if let event = try CodexEventMapper.map(method: method, params: params) {
                await publish(event)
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
                        "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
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
                        "Invalid parameters for app-server request '\(method)' from Codex \(detectedVersion): \(validationError)."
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
        guard let id = value["thread"]?["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("thread response omitted thread.id")
        }
        return ThreadInfo(
            id: id,
            cwd: value["cwd"]?.stringValue ?? fallbackCWD,
            model: value["model"]?.stringValue,
            sandbox: value["sandbox"]?.displayString,
            approvalPolicy: value["approvalPolicy"]?.displayString,
            approvalsReviewer: value["approvalsReviewer"]?.displayString
        )
    }

    private static func extractVersion(from text: String) -> String? {
        guard let range = text.range(
            of: #"\d+\.\d+\.\d+"#,
            options: .regularExpression
        ) else { return nil }
        return String(text[range])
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
