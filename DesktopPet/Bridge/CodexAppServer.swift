import Foundation

enum CodexBridgeError: Error, Equatable, LocalizedError, Sendable {
    case notConnected
    case alreadyConnected
    case malformedResponse(String)
    case requestTimedOut(method: String)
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
            "The Codex request '\(method)' timed out."
        case let .transportClosed(message):
            message
        }
    }
}

actor CodexAppServer {
    typealias VersionProvider = @Sendable () async throws -> String

    private struct PendingAgentDelta: Sendable {
        let threadID: String
        let turnID: String
        var text: String
    }

    private struct PendingRequest {
        let method: String
        let continuation: CheckedContinuation<JSONValue, any Error>
        let timeoutTask: Task<Void, Never>
    }

    nonisolated let events: AsyncStream<CodexEvent>

    private static let verifiedVersion = "0.144.4"

    private let transport: any RPCTransport
    private let versionProvider: VersionProvider
    private let deltaFlushInterval: Duration
    private let requestTimeout: Duration
    private let interruptTimeout: Duration
    private let eventContinuation: AsyncStream<CodexEvent>.Continuation

    private var readerTask: Task<Void, Never>?
    private var deltaFlushTask: Task<Void, Never>?
    private var pendingAgentDelta: PendingAgentDelta?
    private var pending: [RPCID: PendingRequest] = [:]
    private var nextRequestID: Int64 = 1
    private var connected = false
    private var shuttingDown = false
    private var detectedVersion = "unknown"

    init(
        transport: any RPCTransport,
        versionProvider: @escaping VersionProvider,
        deltaFlushInterval: Duration = .milliseconds(33),
        requestTimeout: Duration = .seconds(30),
        interruptTimeout: Duration = .seconds(10)
    ) {
        self.transport = transport
        self.versionProvider = versionProvider
        self.deltaFlushInterval = deltaFlushInterval
        self.requestTimeout = requestTimeout
        self.interruptTimeout = interruptTimeout

        var continuation: AsyncStream<CodexEvent>.Continuation!
        events = AsyncStream {
            continuation = $0
        }
        eventContinuation = continuation
    }

    func connect() async throws -> ConnectionInfo {
        guard !connected else { throw CodexBridgeError.alreadyConnected }
        guard !shuttingDown else { throw CancellationError() }

        let rawVersion: String
        do {
            rawVersion = try await versionProvider()
        } catch {
            rawVersion = "unknown"
        }
        try Task.checkCancellation()
        detectedVersion = Self.extractVersion(from: rawVersion) ?? "unknown"
        guard !shuttingDown else { throw CancellationError() }

        try await transport.start()
        guard !shuttingDown else {
            await transport.stop()
            throw CancellationError()
        }
        startReader()

        do {
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams,
                timeout: requestTimeout
            )
            try await sendOrShutDown(
                RPCWireEncoder.notification(method: "initialized"),
                description: "initialized notification"
            )

            let warning = detectedVersion == Self.verifiedVersion
                ? nil
                : "Verified with Codex \(Self.verifiedVersion); detected \(detectedVersion)."
            let info = ConnectionInfo(
                codexVersion: detectedVersion,
                codexHome: result["codexHome"]?.stringValue,
                userAgent: result["userAgent"]?.stringValue,
                warning: warning
            )
            connected = true
            eventContinuation.yield(.connected(info))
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
                    ),
                    timeout: requestTimeout
                )
            } catch is RPCError {
                result = try await request(
                    method: "thread/start",
                    params: CodexRequestFactory.startThreadParams(cwd: cwd),
                    timeout: requestTimeout
                )
            }
        } else {
            result = try await request(
                method: "thread/start",
                params: CodexRequestFactory.startThreadParams(cwd: cwd),
                timeout: requestTimeout
            )
        }

        let info = try Self.parseThread(result, fallbackCWD: cwd)
        eventContinuation.yield(.threadReady(info))
        return info
    }

    func startTurn(threadId: String, text: String) async throws -> TurnInfo {
        try requireConnection()
        let result = try await request(
            method: "turn/start",
            params: CodexRequestFactory.startTurnParams(threadID: threadId, text: text),
            timeout: requestTimeout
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
            ),
            timeout: interruptTimeout
        )
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        try requireConnection()
        try await sendOrShutDown(
            RPCWireEncoder.response(id: requestId, result: result),
            description: "server response"
        )
    }

    func disconnect() async {
        await shutDown(message: "Disconnected", publish: false)
    }

    private func startReader() {
        let stream = transport.events
        readerTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
            guard !Task.isCancelled, let self else { return }
            await self.shutDown(
                message: "The Codex transport event stream closed.",
                publish: true
            )
        }
    }

    private func request(
        method: String,
        params: JSONValue,
        timeout: Duration
    ) async throws -> JSONValue {
        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let data = try RPCWireEncoder.request(id: id, method: method, params: params)

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    await self?.timeOutRequest(id: id)
                }
                pending[id] = PendingRequest(
                    method: method,
                    continuation: continuation,
                    timeoutTask: timeoutTask
                )
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.transport.send(data)
                    } catch {
                        await self.failRequest(id: id, error: error)
                    }
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelRequest(id: id)
            }
        }
    }

    private func handle(_ event: RPCTransportEvent) async {
        switch event {
        case let .line(data):
            do {
                try await handle(RPCMessageCodec.decode(data))
            } catch {
                publish(
                    .compatibilityError(
                        "Malformed app-server message from Codex \(detectedVersion): \(error.localizedDescription)"
                    )
                )
            }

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
            resolveRequest(id: id, result: .success(result))

        case let .failure(id, error):
            resolveRequest(id: id, result: .failure(error))

        case let .notification(method, params):
            if let event = CodexEventMapper.map(method: method, params: params) {
                publish(event)
            }

        case let .request(id, method, params):
            let request = PendingServerRequest(id: id, method: method, params: params)
            if request.kind == .unsupported {
                try await sendOrShutDown(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32601,
                            message: "Method not supported by DesktopPet: \(method)",
                            data: nil
                        )
                    ),
                    description: "method-not-supported response"
                )
                publish(
                    .compatibilityError(
                        "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
                    )
                )
            } else {
                publish(.pendingRequest(request))
            }
        }
    }

    private func publish(_ event: CodexEvent) {
        if case let .agentDelta(threadID, turnID, delta) = event {
            if
                var pendingAgentDelta,
                pendingAgentDelta.threadID == threadID,
                pendingAgentDelta.turnID == turnID
            {
                pendingAgentDelta.text.append(delta)
                self.pendingAgentDelta = pendingAgentDelta
            } else {
                flushPendingAgentDelta()
                pendingAgentDelta = PendingAgentDelta(
                    threadID: threadID,
                    turnID: turnID,
                    text: delta
                )
            }
            scheduleDeltaFlushIfNeeded()
            return
        }

        flushPendingAgentDelta()
        eventContinuation.yield(event)
    }

    private func scheduleDeltaFlushIfNeeded() {
        guard deltaFlushTask == nil else { return }
        let interval = deltaFlushInterval
        deltaFlushTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            await self?.flushPendingAgentDelta()
        }
    }

    private func flushPendingAgentDelta() {
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        guard let pendingAgentDelta else { return }
        self.pendingAgentDelta = nil
        eventContinuation.yield(
            .agentDelta(
                threadID: pendingAgentDelta.threadID,
                turnID: pendingAgentDelta.turnID,
                delta: pendingAgentDelta.text
            )
        )
    }

    private func failRequest(id: RPCID, error: any Error) async {
        guard let request = takePendingRequest(id: id) else { return }
        request.continuation.resume(throwing: error)
        await shutDown(
            message: "Failed to send Codex request '\(request.method)': \(error.localizedDescription)",
            publish: true
        )
    }

    private func sendOrShutDown(_ data: Data, description: String) async throws {
        do {
            try await transport.send(data)
        } catch {
            await shutDown(
                message: "Failed to send \(description): \(error.localizedDescription)",
                publish: true
            )
            throw error
        }
    }

    private func resolveRequest(
        id: RPCID,
        result: Result<JSONValue, any Error>
    ) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeoutTask.cancel()
        request.continuation.resume(with: result)
    }

    private func timeOutRequest(id: RPCID) async {
        guard let request = takePendingRequest(id: id) else { return }
        let error = CodexBridgeError.requestTimedOut(method: request.method)
        request.continuation.resume(throwing: error)
        await shutDown(message: error.localizedDescription, publish: true)
    }

    private func cancelRequest(id: RPCID) async {
        guard let request = takePendingRequest(id: id) else { return }
        request.continuation.resume(throwing: CancellationError())
        await shutDown(
            message: "The Codex request '\(request.method)' was cancelled; the connection was closed because its result is uncertain.",
            publish: true
        )
    }

    private func takePendingRequest(id: RPCID) -> PendingRequest? {
        guard let request = pending.removeValue(forKey: id) else { return nil }
        request.timeoutTask.cancel()
        return request
    }

    private func shutDown(message: String, publish: Bool) async {
        guard !shuttingDown else { return }
        shuttingDown = true
        readerTask?.cancel()
        readerTask = nil
        flushPendingAgentDelta()
        connected = false

        let error = CodexBridgeError.transportClosed(message)
        let requests = pending.values
        pending.removeAll()
        for request in requests {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
        await transport.stop()
        if publish {
            eventContinuation.yield(.disconnected(message))
        }
        eventContinuation.finish()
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
        text.split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .first { token in
                let pieces = token.split(separator: ".")
                return pieces.count >= 3 && pieces.allSatisfy { piece in
                    !piece.isEmpty && piece.allSatisfy(\.isNumber)
                }
            }
    }
}

extension JSONValue {
    var displayString: String {
        switch self {
        case .null: "null"
        case let .bool(value): value ? "true" : "false"
        case let .number(value):
            value.rounded() == value ? String(Int64(value)) : String(value)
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
