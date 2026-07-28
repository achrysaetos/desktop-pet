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

enum CodexWriterLifecycleEvent: Equatable, Sendable {
    case generationAdvanced(UInt64)
    case started(UInt64)
    case retired(UInt64)
}

actor CodexAppServer {
    private let transport: any RPCTransport
    private let requestTimeout: Duration
    private let requestCompletionObserver: (@Sendable (String) async -> Void)?
    private let writerLifecycleObserver: (@Sendable (CodexWriterLifecycleEvent) -> Void)?

    private var eventDispatcher: OrderedEventDispatcher?
    private var pending: [RPCID: PendingRequest] = [:]
    private var nextRequestID: Int64 = 1
    private var connectionPhase: ConnectionPhase = .idle
    private var nextConnectionEpoch: UInt64 = 1
    private var realtimeAvailable = false
    private var detectedVersion = "unknown"
    private var shutdownTask: Task<Void, Never>?
    private var writerGeneration: UInt64 = 0
    private var nextWriterID: UInt64 = 1
    private var activeWriterID: UInt64?
    private var writeDrainTask: Task<Void, Never>?
    private var queuedWrites: [QueuedWrite] = []
    private var inFlightWrites: [UInt64: QueuedWrite] = [:]

    init(
        transport: any RPCTransport,
        requestTimeout: Duration = .seconds(30),
        requestCompletionObserver: (@Sendable (String) async -> Void)? = nil,
        writerLifecycleObserver: (
            @Sendable (CodexWriterLifecycleEvent) -> Void
        )? = nil
    ) {
        self.transport = transport
        self.requestTimeout = requestTimeout
        self.requestCompletionObserver = requestCompletionObserver
        self.writerLifecycleObserver = writerLifecycleObserver
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        guard connectionPhase == .idle, shutdownTask == nil else {
            throw CodexBridgeError.alreadyConnected
        }
        guard eventDispatcher?.retire() != false else {
            throw CodexBridgeError.transportClosed(
                "The previous disconnect event is still being delivered."
            )
        }

        let connectionEpoch = nextConnectionEpoch
        nextConnectionEpoch &+= 1
        connectionPhase = .starting(connectionEpoch)
        writerGeneration &+= 1
        writerLifecycleObserver?(.generationAdvanced(writerGeneration))
        realtimeAvailable = false
        eventDispatcher = OrderedEventDispatcher(
            connectionEpoch: connectionEpoch,
            handler: eventHandler
        )
        do {
            let startInfo = try await transport.start { [weak self] event in
                await self?.handle(event, connectionEpoch: connectionEpoch)
            }
            guard connectionPhase == .starting(connectionEpoch), shutdownTask == nil else {
                throw CodexBridgeError.transportClosed(
                    "Codex connection startup was superseded."
                )
            }
            let result = try await request(
                method: "initialize",
                params: CodexRequestFactory.initializeParams(
                    realtimeEnabled: startInfo.launchMode == .realtimeV3
                ),
                connectionEpoch: connectionEpoch
            )
            try await sendQueued(
                RPCWireEncoder.notification(method: "initialized"),
                connectionEpoch: connectionEpoch
            )

            let userAgent = result["userAgent"]?.stringValue
            detectedVersion = CodexVersionPolicy.userAgentVersion(in: userAgent ?? "") ?? "unknown"
            let liveVoiceAvailability = Self.liveVoiceAvailability(
                startInfo: startInfo,
                initializedVersion: detectedVersion
            )
            realtimeAvailable = liveVoiceAvailability == .available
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
            guard connectionPhase == .starting(connectionEpoch), shutdownTask == nil else {
                throw CodexBridgeError.transportClosed(
                    "Codex connection startup was superseded."
                )
            }
            connectionPhase = .connected(connectionEpoch)
            publish(.connected(info), connectionEpoch: connectionEpoch)
            return info
        } catch {
            if connectionPhase.epoch == connectionEpoch {
                await shutDown(
                    message: error.localizedDescription,
                    publish: false,
                    connectionEpoch: connectionEpoch
                )
            }
            throw error
        }
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/list",
            params: CodexRequestFactory.listThreadsParams(cwd: cwd, limit: limit),
            connectionEpoch: connectionEpoch
        )
        guard let values = result["data"]?.arrayValue else {
            throw CodexBridgeError.malformedResponse("thread/list omitted data")
        }
        let summaries = try values.map(Self.parseThreadSummary)
        return Array(summaries.lazy.filter { $0.cwd == cwd }.prefix(max(0, limit)))
    }

    func listModels() async throws -> [ModelOption] {
        let connectionEpoch = try requireConnection()
        var cursor: String?
        var requestedCursors: Set<String> = []
        var models: [ModelOption] = []

        while true {
            if let cursor, !requestedCursors.insert(cursor).inserted {
                throw CodexBridgeError.repeatedCursor(method: "model/list", cursor: cursor)
            }
            let result = try await request(
                method: "model/list",
                params: CodexRequestFactory.listModelsParams(cursor: cursor),
                connectionEpoch: connectionEpoch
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
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/start",
            params: CodexRequestFactory.startThreadParams(cwd: cwd),
            connectionEpoch: connectionEpoch
        )
        let info = try Self.parseThread(result, fallbackCWD: cwd)
        publish(.threadReady(info), connectionEpoch: connectionEpoch)
        return info
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "thread/resume",
            params: CodexRequestFactory.resumeThreadParams(threadID: threadId, cwd: cwd),
            connectionEpoch: connectionEpoch
        )
        let info = try Self.parseThread(result, fallbackCWD: cwd)
        publish(.threadReady(info), connectionEpoch: connectionEpoch)
        return info
    }

    func unsubscribeThread(threadId: String) async throws {
        let connectionEpoch = try requireConnection()
        _ = try await request(
            method: "thread/unsubscribe",
            params: CodexRequestFactory.unsubscribeThreadParams(threadID: threadId),
            connectionEpoch: connectionEpoch
        )
    }

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "turn/start",
            params: CodexRequestFactory.startTurnParams(
                threadID: threadId,
                text: text,
                overrides: overrides
            ),
            connectionEpoch: connectionEpoch
        )
        guard let id = result["turn"]?["id"]?.stringValue else {
            throw CodexBridgeError.malformedResponse("turn/start omitted turn.id")
        }
        return TurnInfo(id: id)
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {
        let connectionEpoch = try requireConnection()
        let result = try await request(
            method: "turn/steer",
            params: CodexRequestFactory.steerTurnParams(
                threadID: threadId,
                expectedTurnID: expectedTurnId,
                text: text
            ),
            connectionEpoch: connectionEpoch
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
        let connectionEpoch = try requireConnection()
        _ = try await request(
            method: "turn/interrupt",
            params: CodexRequestFactory.interruptParams(
                threadID: threadId,
                turnID: turnId
            ),
            connectionEpoch: connectionEpoch
        )
    }

    func startRealtime(threadID: String, offerSDP: String) async throws {
        let connectionEpoch = try requireConnection()
        guard realtimeAvailable else {
            throw RealtimeRequestError.unavailable
        }
        let params = try CodexRequestFactory.startRealtimeParams(
            threadID: threadID,
            offerSDP: offerSDP
        )
        let result = try await request(
            method: "thread/realtime/start",
            params: params,
            connectionEpoch: connectionEpoch,
            timeoutPolicy: .requestOnly
        )
        guard result == .object([:]) else {
            throw RealtimeRequestError.invalidStartResponse
        }
    }

    func stopRealtime(threadID: String) async throws {
        let connectionEpoch = try requireConnection()
        _ = try await request(
            method: "thread/realtime/stop",
            params: CodexRequestFactory.stopRealtimeParams(threadID: threadID),
            connectionEpoch: connectionEpoch,
            timeoutPolicy: .requestOnly
        )
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {
        let connectionEpoch = try requireConnection()
        try await sendQueued(
            RPCWireEncoder.response(id: requestId, result: result),
            connectionEpoch: connectionEpoch
        )
    }

    func disconnect() async {
        await shutDown(message: "Disconnected", publish: false)
    }

    private func request(
        method: String,
        params: JSONValue,
        connectionEpoch: UInt64,
        timeoutPolicy: RequestTimeoutPolicy = .disconnect
    ) async throws -> JSONValue {
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        let id = RPCID.integer(nextRequestID)
        nextRequestID += 1
        let result = RequestResult()
        let data = try RPCWireEncoder.request(id: id, method: method, params: params)
        let timeout = requestTimeout
        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.timeOutRequest(
                id: id,
                method: method,
                connectionEpoch: connectionEpoch
            )
        }
        pending[id] = PendingRequest(
            result: result,
            timeoutTask: timeoutTask,
            timeoutPolicy: timeoutPolicy,
            connectionEpoch: connectionEpoch
        )
        enqueueWrite(
            QueuedWrite(
                writerGeneration: writerGeneration,
                requestID: id,
                data: data,
                completion: nil
            )
        )

        let value = try await withTaskCancellationHandler {
            try await result.wait()
        } onCancel: {
            Task { [weak self] in
                await self?.finishRequest(
                    id: id,
                    connectionEpoch: connectionEpoch,
                    with: .failure(CancellationError())
                )
            }
        }
        await requestCompletionObserver?(method)
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        return value
    }

    private func sendQueued(
        _ data: Data,
        connectionEpoch: UInt64
    ) async throws {
        try requireRequestAdmission(connectionEpoch: connectionEpoch)
        let completion = WriteResult()
        enqueueWrite(
            QueuedWrite(
                writerGeneration: writerGeneration,
                requestID: nil,
                data: data,
                completion: completion
            )
        )
        try await completion.wait()
    }

    private func enqueueWrite(_ write: QueuedWrite) {
        queuedWrites.append(write)
        ensureWriteDrain()
    }

    private func ensureWriteDrain() {
        guard activeWriterID == nil, !queuedWrites.isEmpty else { return }
        let writerID = nextWriterID
        nextWriterID &+= 1
        let generation = writerGeneration
        activeWriterID = writerID
        writerLifecycleObserver?(.started(writerID))
        writeDrainTask = Task { [weak self] in
            await self?.drainWrites(generation: generation, writerID: writerID)
        }
    }

    private func drainWrites(
        generation: UInt64,
        writerID: UInt64
    ) async {
        while generation == writerGeneration, activeWriterID == writerID {
            guard !queuedWrites.isEmpty else {
                guard generation == writerGeneration, activeWriterID == writerID else {
                    return
                }
                activeWriterID = nil
                writeDrainTask = nil
                writerLifecycleObserver?(.retired(writerID))
                if !queuedWrites.isEmpty {
                    ensureWriteDrain()
                }
                return
            }

            let write = queuedWrites.removeFirst()
            guard write.writerGeneration == generation else { continue }
            inFlightWrites[writerID] = write
            let sendResult: Result<Void, any Error>
            do {
                try await transport.send(write.data)
                sendResult = .success(())
            } catch {
                sendResult = .failure(error)
            }

            guard generation == writerGeneration, activeWriterID == writerID else {
                return
            }
            inFlightWrites.removeValue(forKey: writerID)
            switch sendResult {
            case .success:
                if let completion = write.completion {
                    await completion.resolve(.success(()))
                }
            case let .failure(error):
                if let requestID = write.requestID {
                    await finishRequest(id: requestID, with: .failure(error))
                }
                if let completion = write.completion {
                    await completion.resolve(.failure(error))
                }
            }
        }
    }

    private func handle(
        _ event: RPCTransportEvent,
        connectionEpoch: UInt64
    ) async {
        guard isCallbackEpochActive(connectionEpoch) else { return }
        switch event {
        case let .line(data):
            do {
                let message = try RPCMessageCodec.decode(data)
                guard isCallbackEpochActive(connectionEpoch) else { return }
                try await handle(message, connectionEpoch: connectionEpoch)
            } catch {
                guard isCallbackEpochActive(connectionEpoch) else { return }
                scheduleShutdown(
                    message: "Malformed app-server message from Codex \(detectedVersion): \(error.localizedDescription)",
                    publish: true,
                    connectionEpoch: connectionEpoch
                )
            }

        case let .failed(message):
            scheduleShutdown(
                message: message,
                publish: true,
                connectionEpoch: connectionEpoch
            )

        case let .terminated(exitCode, stderrTail):
            let suffix = stderrTail.isEmpty ? "" : "\n\(stderrTail)"
            await shutDown(
                message: "codex app-server exited with status \(exitCode).\(suffix)",
                publish: true,
                connectionEpoch: connectionEpoch
            )
        }
    }

    private func handle(
        _ message: RPCMessage,
        connectionEpoch: UInt64
    ) async throws {
        guard isCallbackEpochActive(connectionEpoch) else { return }
        switch message {
        case let .response(id, result):
            await finishRequest(
                id: id,
                connectionEpoch: connectionEpoch,
                with: .success(result)
            )

        case let .failure(id, error):
            await finishRequest(
                id: id,
                connectionEpoch: connectionEpoch,
                with: .failure(error)
            )

        case let .notification(method, params):
            switch try CodexEventMapper.map(method: method, params: params) {
            case let .event(event):
                publish(event, connectionEpoch: connectionEpoch)
            case .ignored:
                break
            case let .realtimeInvalid(threadID, message):
                publish(
                    .realtimeProtocolError(threadID: threadID, message: message),
                    connectionEpoch: connectionEpoch
                )
            }

        case let .request(id, method, params):
            let request = PendingServerRequest(id: id, method: method, params: params)
            if request.kind == .unsupported {
                try requireCallbackAdmission(connectionEpoch: connectionEpoch)
                try await sendQueued(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32601,
                            message: "Method not supported by DesktopPet: \(method)",
                            data: nil
                        )
                    ),
                    connectionEpoch: connectionEpoch
                )
                guard isCallbackEpochActive(connectionEpoch) else { return }
                publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Unsupported app-server request '\(method)' from Codex \(detectedVersion)."
                    ),
                    connectionEpoch: connectionEpoch
                )
            } else if let validationError = request.validationError {
                try requireCallbackAdmission(connectionEpoch: connectionEpoch)
                try await sendQueued(
                    RPCWireEncoder.failure(
                        id: id,
                        error: RPCError(
                            code: -32602,
                            message: "Invalid params for DesktopPet: \(validationError)",
                            data: nil
                        )
                    ),
                    connectionEpoch: connectionEpoch
                )
                guard isCallbackEpochActive(connectionEpoch) else { return }
                publish(
                    .compatibilityError(
                        threadId: request.threadID,
                        turnId: request.turnID,
                        message: "Invalid parameters for app-server request '\(method)' from Codex \(detectedVersion): \(validationError)."
                    ),
                    connectionEpoch: connectionEpoch
                )
            } else {
                publish(
                    .pendingRequest(request),
                    connectionEpoch: connectionEpoch
                )
            }
        }
    }

    private func finishRequest(
        id: RPCID,
        connectionEpoch: UInt64? = nil,
        with completion: RequestCompletion
    ) async {
        guard
            let request = pending[id],
            connectionEpoch == nil || request.connectionEpoch == connectionEpoch
        else {
            return
        }
        pending.removeValue(forKey: id)
        request.timeoutTask.cancel()
        await request.result.resolve(completion.result)
    }

    private func timeOutRequest(
        id: RPCID,
        method: String,
        connectionEpoch: UInt64
    ) async {
        guard
            let request = pending[id],
            request.connectionEpoch == connectionEpoch
        else {
            return
        }
        let error = CodexBridgeError.requestTimedOut(method)
        await finishRequest(
            id: id,
            connectionEpoch: connectionEpoch,
            with: .failure(error)
        )
        switch request.timeoutPolicy {
        case .disconnect:
            await shutDown(
                message: error.localizedDescription,
                publish: true,
                connectionEpoch: connectionEpoch
            )
        case .requestOnly:
            break
        }
    }

    private func shutDown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64? = nil
    ) async {
        guard
            let activeEpoch = self.connectionPhase.epoch,
            connectionEpoch == nil || connectionEpoch == activeEpoch
        else {
            return
        }
        let task = beginShutdown(
            message: message,
            publish: publish,
            connectionEpoch: activeEpoch
        )
        await task.value
    }

    private func scheduleShutdown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64? = nil
    ) {
        guard
            let activeEpoch = self.connectionPhase.epoch,
            connectionEpoch == nil || connectionEpoch == activeEpoch
        else {
            return
        }
        _ = beginShutdown(
            message: message,
            publish: publish,
            connectionEpoch: activeEpoch
        )
    }

    private func beginShutdown(
        message: String,
        publish: Bool,
        connectionEpoch: UInt64
    ) -> Task<Void, Never> {
        if let shutdownTask { return shutdownTask }
        guard self.connectionPhase.epoch == connectionEpoch else {
            return Task {}
        }
        self.connectionPhase = .shuttingDown(connectionEpoch)
        realtimeAvailable = false
        let oldGeneration = writerGeneration
        writerGeneration &+= 1
        let oldWriter = writeDrainTask
        oldWriter?.cancel()
        let oldWriterID = activeWriterID
        writeDrainTask = nil
        activeWriterID = nil

        let queuedReceipts = queuedWrites.filter {
            $0.writerGeneration == oldGeneration
        }
        queuedWrites.removeAll {
            $0.writerGeneration == oldGeneration
        }
        let inFlightReceipt = oldWriterID.flatMap {
            inFlightWrites.removeValue(forKey: $0)
        }
        let requests = Array(
            pending.values.filter {
                $0.connectionEpoch == connectionEpoch
            }
        )
        pending = pending.filter {
            $0.value.connectionEpoch != connectionEpoch
        }
        let shutdownState = WriterShutdownState(
            connectionEpoch: connectionEpoch,
            worker: oldWriter,
            queuedReceipts: queuedReceipts,
            inFlightReceipt: inFlightReceipt,
            requests: requests
        )
        let task = Task { [weak self] in
            guard let self else { return }
            await self.completeShutdown(
                message: message,
                publish: publish,
                state: shutdownState
            )
        }
        shutdownTask = task
        return task
    }

    private func completeShutdown(
        message: String,
        publish: Bool,
        state: WriterShutdownState
    ) async {
        let error = CodexBridgeError.transportClosed(message)
        for request in state.requests {
            request.timeoutTask.cancel()
            await request.result.resolve(.failure(error))
        }
        for write in state.queuedReceipts {
            await write.completion?.resolve(.failure(error))
        }
        await state.inFlightReceipt?.completion?.resolve(.failure(error))
        await transport.stop()
        await state.worker?.value
        if publish {
            self.publish(
                .disconnected(message),
                connectionEpoch: state.connectionEpoch
            )
        }
        if connectionPhase == .shuttingDown(state.connectionEpoch) {
            connectionPhase = .idle
        }
        shutdownTask = nil
    }

    private func publish(
        _ event: CodexEvent,
        connectionEpoch: UInt64
    ) {
        guard self.connectionPhase.epoch == connectionEpoch else { return }
        eventDispatcher?.enqueue(event, connectionEpoch: connectionEpoch)
    }

    private func requireConnection() throws -> UInt64 {
        guard case let .connected(connectionEpoch) = connectionPhase else {
            throw CodexBridgeError.notConnected
        }
        return connectionEpoch
    }

    private func requireRequestAdmission(connectionEpoch: UInt64) throws {
        switch connectionPhase {
        case let .starting(activeEpoch) where activeEpoch == connectionEpoch:
            break
        case let .connected(activeEpoch) where activeEpoch == connectionEpoch:
            break
        case .idle, .starting, .connected, .shuttingDown:
            throw CodexBridgeError.notConnected
        }
    }

    private func requireCallbackAdmission(connectionEpoch: UInt64) throws {
        guard isCallbackEpochActive(connectionEpoch) else {
            throw CodexBridgeError.notConnected
        }
    }

    private func isCallbackEpochActive(_ connectionEpoch: UInt64) -> Bool {
        switch connectionPhase {
        case let .starting(activeEpoch), let .connected(activeEpoch):
            activeEpoch == connectionEpoch
        case .idle, .shuttingDown:
            false
        }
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

private enum ConnectionPhase: Equatable, Sendable {
    case idle
    case starting(UInt64)
    case connected(UInt64)
    case shuttingDown(UInt64)

    var epoch: UInt64? {
        switch self {
        case .idle:
            nil
        case let .starting(epoch), let .connected(epoch), let .shuttingDown(epoch):
            epoch
        }
    }
}

private enum RequestTimeoutPolicy: Sendable {
    case disconnect
    case requestOnly
}

private struct PendingRequest: Sendable {
    let result: RequestResult
    let timeoutTask: Task<Void, Never>
    let timeoutPolicy: RequestTimeoutPolicy
    let connectionEpoch: UInt64
}

private actor RequestResult {
    private var continuation: CheckedContinuation<JSONValue, any Error>?
    private var bufferedResult: Result<JSONValue, any Error>?
    private var isResolved = false

    func wait() async throws -> JSONValue {
        if let bufferedResult {
            return try bufferedResult.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ result: Result<JSONValue, any Error>) {
        guard !isResolved else { return }
        isResolved = true
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            bufferedResult = result
        }
    }
}

private actor WriteResult {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var bufferedResult: Result<Void, any Error>?
    private var isResolved = false

    func wait() async throws {
        if let bufferedResult {
            return try bufferedResult.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ result: Result<Void, any Error>) {
        guard !isResolved else { return }
        isResolved = true
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            bufferedResult = result
        }
    }
}

private struct QueuedWrite: Sendable {
    let writerGeneration: UInt64
    let requestID: RPCID?
    let data: Data
    let completion: WriteResult?
}

private struct WriterShutdownState: Sendable {
    let connectionEpoch: UInt64
    let worker: Task<Void, Never>?
    let queuedReceipts: [QueuedWrite]
    let inFlightReceipt: QueuedWrite?
    let requests: [PendingRequest]
}

private enum RequestCompletion {
    case success(JSONValue)
    case failure(any Error)

    var result: Result<JSONValue, any Error> {
        switch self {
        case let .success(value):
            .success(value)
        case let .failure(error):
            .failure(error)
        }
    }
}

private final class OrderedEventDispatcher: @unchecked Sendable {
    private let connectionEpoch: UInt64
    private let handler: @Sendable (CodexEvent) async -> Void
    private let lock = NSLock()
    private var queuedEvents: [CodexEvent] = []
    private var isDraining = false
    private var isRetired = false
    private var isDeliveringTerminalEvent = false

    init(
        connectionEpoch: UInt64,
        handler: @escaping @Sendable (CodexEvent) async -> Void
    ) {
        self.connectionEpoch = connectionEpoch
        self.handler = handler
    }

    func enqueue(_ event: CodexEvent, connectionEpoch: UInt64) {
        lock.lock()
        guard !isRetired, self.connectionEpoch == connectionEpoch else {
            lock.unlock()
            return
        }
        queuedEvents.append(event)
        guard !isDraining else {
            lock.unlock()
            return
        }
        isDraining = true
        lock.unlock()
        Task {
            await drain()
        }
    }

    func retire() -> Bool {
        lock.lock()
        isRetired = true
        queuedEvents.removeAll()
        let canReplace = !isDeliveringTerminalEvent
        lock.unlock()
        return canReplace
    }

    private func drain() async {
        while let event = takeNextEvent() {
            await handler(event)
            finishDelivery(of: event)
        }
    }

    private func takeNextEvent() -> CodexEvent? {
        lock.lock()
        defer { lock.unlock() }
        guard !isRetired, !queuedEvents.isEmpty else {
            isDraining = false
            return nil
        }
        let event = queuedEvents.removeFirst()
        if case .disconnected = event {
            isDeliveringTerminalEvent = true
        }
        return event
    }

    private func finishDelivery(of event: CodexEvent) {
        guard case .disconnected = event else { return }
        lock.lock()
        isDeliveringTerminalEvent = false
        lock.unlock()
    }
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
