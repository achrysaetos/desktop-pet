import Foundation

enum CodexBridgeError: Error, Equatable, LocalizedError, Sendable {
    case notConnected
    case alreadyConnected
    case malformedResponse(String)
    case transportClosed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Codex is not connected."
        case .alreadyConnected:
            "Codex is already connected."
        case let .malformedResponse(message):
            "Codex returned an incompatible response: \(message)"
        case let .transportClosed(message):
            message
        }
    }
}

actor CodexAppServer {
    typealias VersionProvider = @Sendable () async throws -> String

    nonisolated let events: AsyncStream<CodexEvent>

    private static let verifiedVersion = "0.144.4"

    private let transport: any RPCTransport
    private let versionProvider: VersionProvider
    private let eventContinuation: AsyncStream<CodexEvent>.Continuation

    private var readerTask: Task<Void, Never>?
    private var pending: [RPCID: CheckedContinuation<JSONValue, any Error>] = [:]
    private var nextRequestID: Int64 = 1
    private var connected = false
    private var detectedVersion = "unknown"

    init(
        transport: any RPCTransport,
        versionProvider: @escaping VersionProvider
    ) {
        self.transport = transport
        self.versionProvider = versionProvider

        var continuation: AsyncStream<CodexEvent>.Continuation!
        events = AsyncStream(bufferingPolicy: .bufferingNewest(500)) {
            continuation = $0
        }
        eventContinuation = continuation
    }

    func connect() async throws -> ConnectionInfo {
        guard !connected else { throw CodexBridgeError.alreadyConnected }

        let rawVersion: String
        do {
            rawVersion = try await versionProvider()
        } catch {
            rawVersion = "unknown"
        }
        detectedVersion = Self.extractVersion(from: rawVersion) ?? "unknown"

        try await transport.start()
        startReader()

        do {
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams
            )
            try await transport.send(
                RPCWireEncoder.notification(method: "initialized")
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
                    )
                )
            } catch {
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
        eventContinuation.yield(.threadReady(info))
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

    private func startReader() {
        let stream = transport.events
        readerTask = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    private func request(method: String, params: JSONValue) async throws -> JSONValue {
        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let data = try RPCWireEncoder.request(id: id, method: method, params: params)

        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.transport.send(data)
                } catch {
                    await self.failRequest(id: id, error: error)
                }
            }
        }
    }

    private func handle(_ event: RPCTransportEvent) async {
        switch event {
        case let .line(data):
            do {
                try await handle(RPCMessageCodec.decode(data))
            } catch {
                eventContinuation.yield(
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
            pending.removeValue(forKey: id)?.resume(returning: result)

        case let .failure(id, error):
            pending.removeValue(forKey: id)?.resume(throwing: error)

        case let .notification(method, params):
            if let event = CodexEventMapper.map(method: method, params: params) {
                eventContinuation.yield(event)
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
                eventContinuation.yield(
                    .compatibilityError(
                        "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
                    )
                )
            } else {
                eventContinuation.yield(.pendingRequest(request))
            }
        }
    }

    private func failRequest(id: RPCID, error: any Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func shutDown(message: String, publish: Bool) async {
        readerTask?.cancel()
        readerTask = nil
        connected = false

        let error = CodexBridgeError.transportClosed(message)
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
        await transport.stop()
        if publish {
            eventContinuation.yield(.disconnected(message))
        }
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
