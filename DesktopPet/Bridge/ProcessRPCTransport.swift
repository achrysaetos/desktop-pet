import Darwin
import Foundation

struct CapturedProcessResult: Sendable {
    let terminationStatus: Int32
    let stdout: Data
    let stderr: Data
}

enum CapturedProcessError: Error, Equatable, LocalizedError, Sendable {
    case timedOut

    var errorDescription: String? {
        switch self {
        case .timedOut:
            "The helper process timed out."
        }
    }
}

enum CapturedProcess {
    private enum Outcome: Sendable {
        case terminated(Int32)
        case timedOut
    }

    private enum DrainOutcome: Sendable {
        case drained
        case timedOut
    }

    private final class DataCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String],
        timeout: Duration
    ) async throws -> CapturedProcessResult {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        process.environment = environment
        process.standardOutput = stdout
        process.standardError = stderr

        let (outcomes, outcomeContinuation) = AsyncStream.makeStream(
            of: Outcome.self,
            bufferingPolicy: .bufferingOldest(1)
        )
        process.terminationHandler = { terminatedProcess in
            outcomeContinuation.yield(.terminated(terminatedProcess.terminationStatus))
            outcomeContinuation.finish()
        }

        try process.run()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()

        let stdoutCapture = DataCapture()
        let stderrCapture = DataCapture()
        let stdoutReader = stdout.fileHandleForReading
        let stderrReader = stderr.fileHandleForReading
        let stdoutTask = Task.detached {
            while !Task.isCancelled {
                let data = stdoutReader.availableData
                guard !data.isEmpty else { return }
                stdoutCapture.append(data)
            }
        }
        let stderrTask = Task.detached {
            while !Task.isCancelled {
                let data = stderrReader.availableData
                guard !data.isEmpty else { return }
                stderrCapture.append(data)
            }
        }
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            outcomeContinuation.yield(.timedOut)
        }

        var iterator = outcomes.makeAsyncIterator()
        let outcome = await iterator.next() ?? .timedOut
        timeoutTask.cancel()

        switch outcome {
        case let .terminated(status):
            await finishDraining(
                stdoutTask: stdoutTask,
                stderrTask: stderrTask,
                stdoutReader: stdoutReader,
                stderrReader: stderrReader
            )
            return CapturedProcessResult(
                terminationStatus: status,
                stdout: stdoutCapture.snapshot(),
                stderr: stderrCapture.snapshot()
            )

        case .timedOut:
            let descendants = descendantPIDs(of: process.processIdentifier)
            for pid in descendants.reversed() {
                kill(pid, SIGKILL)
            }
            if process.isRunning {
                process.terminate()
                try? await Task.sleep(for: .milliseconds(100))
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            await finishDraining(
                stdoutTask: stdoutTask,
                stderrTask: stderrTask,
                stdoutReader: stdoutReader,
                stderrReader: stderrReader
            )
            throw CapturedProcessError.timedOut
        }
    }

    private static func finishDraining(
        stdoutTask: Task<Void, Never>,
        stderrTask: Task<Void, Never>,
        stdoutReader: FileHandle,
        stderrReader: FileHandle,
        timeout: Duration = .milliseconds(250)
    ) async {
        let (outcomes, continuation) = AsyncStream.makeStream(
            of: DrainOutcome.self,
            bufferingPolicy: .bufferingOldest(1)
        )
        let completionTask = Task {
            async let stdout: Void = stdoutTask.value
            async let stderr: Void = stderrTask.value
            _ = await (stdout, stderr)
            continuation.yield(.drained)
            continuation.finish()
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            continuation.yield(.timedOut)
            continuation.finish()
        }

        var iterator = outcomes.makeAsyncIterator()
        let outcome = await iterator.next() ?? .timedOut
        completionTask.cancel()
        timeoutTask.cancel()

        guard case .timedOut = outcome else { return }
        stdoutTask.cancel()
        stderrTask.cancel()
        Task.detached {
            try? stdoutReader.close()
            try? stderrReader.close()
        }
    }

    private static func descendantPIDs(of parentPID: pid_t) -> [pid_t] {
        var capacity = 16
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let childCount = buffer.withUnsafeMutableBytes { bytes in
                proc_listchildpids(parentPID, bytes.baseAddress, Int32(bytes.count))
            }
            guard childCount > 0 else { return [] }

            let count = Int(childCount)
            if count >= capacity {
                capacity *= 2
                continue
            }

            let directChildren = buffer.prefix(count).filter { $0 > 0 }
            return directChildren + directChildren.flatMap { descendantPIDs(of: $0) }
        }
    }
}

enum ProcessTransportError: Error, LocalizedError, Sendable {
    case alreadyRunning
    case notRunning
    case missingExecutable(String)
    case invalidWorkingDirectory(String)
    case loginShellFailed(Int32)
    case versionCheckFailed(Int32, String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "codex app-server is already running."
        case .notRunning:
            "codex app-server is not running."
        case let .missingExecutable(path):
            "Codex was not found at \(path)."
        case let .invalidWorkingDirectory(path):
            "The Codex working directory is unavailable: \(path)."
        case let .loginShellFailed(status):
            "The login shell exited with status \(status)."
        case let .versionCheckFailed(status, message):
            "codex --version exited with status \(status): \(message)"
        }
    }
}

actor CodexRuntimeContext {
    typealias EnvironmentResolver = @Sendable () async throws -> [String: String]
    typealias VersionResolver = @Sendable ([String: String]) async throws -> String

    private let environmentResolver: EnvironmentResolver
    private let versionResolver: VersionResolver

    private var cachedEnvironment: [String: String]?
    private var environmentTask: Task<[String: String], any Error>?
    private var cachedVersion: String?
    private var versionTask: Task<String, any Error>?

    init(
        environmentResolver: @escaping EnvironmentResolver,
        versionResolver: @escaping VersionResolver
    ) {
        self.environmentResolver = environmentResolver
        self.versionResolver = versionResolver
    }

    static func live(
        executableURL: URL,
        workingDirectoryURL: URL,
        helperTimeout: Duration = .seconds(5)
    ) -> CodexRuntimeContext {
        CodexRuntimeContext(
            environmentResolver: {
                try await LoginShellEnvironment.resolve(timeout: helperTimeout)
            },
            versionResolver: { environment in
                try await CodexCLI.version(
                    executableURL: executableURL,
                    workingDirectoryURL: workingDirectoryURL,
                    environment: environment,
                    timeout: helperTimeout
                )
            }
        )
    }

    func environment() async throws -> [String: String] {
        if let cachedEnvironment { return cachedEnvironment }
        if let environmentTask { return try await environmentTask.value }

        let resolver = environmentResolver
        let task = Task { try await resolver() }
        environmentTask = task
        do {
            let environment = try await task.value
            cachedEnvironment = environment
            environmentTask = nil
            return environment
        } catch {
            environmentTask = nil
            throw error
        }
    }

    func version() async throws -> String {
        if let cachedVersion { return cachedVersion }
        if let versionTask { return try await versionTask.value }

        let resolver = versionResolver
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            let environment = try await self.environment()
            return try await resolver(environment)
        }
        versionTask = task
        do {
            let version = try await task.value
            cachedVersion = version
            versionTask = nil
            return version
        } catch {
            versionTask = nil
            throw error
        }
    }
}

enum LoginShellEnvironment {
    private static let sentinel = Data("__CODEX_ENV_START__\0".utf8)

    static func resolve(
        shellURL: URL = URL(fileURLWithPath: "/bin/zsh"),
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        timeout: Duration = .seconds(5)
    ) async throws -> [String: String] {
        let capture = try await CapturedProcess.run(
            executableURL: shellURL,
            arguments: [
                "-lic",
                "/usr/bin/printf '__CODEX_ENV_START__\\0'; /usr/bin/env -0",
            ],
            environment: inherited,
            timeout: timeout
        )
        guard capture.terminationStatus == 0 else {
            throw ProcessTransportError.loginShellFailed(capture.terminationStatus)
        }

        var result = inherited
        for (key, value) in parse(capture.stdout) {
            result[key] = value
        }
        return result
    }

    static func parse(_ data: Data) -> [String: String] {
        guard let sentinelRange = data.range(of: sentinel) else { return [:] }
        let payload = data[sentinelRange.upperBound...]
        var result: [String: String] = [:]

        for field in payload.split(separator: 0, omittingEmptySubsequences: false) {
            guard
                let separator = field.firstIndex(of: 0x3D),
                separator != field.startIndex,
                let key = String(data: field[..<separator], encoding: .utf8),
                let value = String(data: field[field.index(after: separator)...], encoding: .utf8)
            else { continue }
            result[key] = value
        }
        return result
    }
}

struct BoundedDataTail: Sendable {
    let limit: Int
    private(set) var data = Data()

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    mutating func append(_ newData: Data) {
        guard limit > 0 else {
            data.removeAll(keepingCapacity: false)
            return
        }
        data.append(newData)
        if data.count > limit {
            data.removeFirst(data.count - limit)
        }
    }

    var string: String {
        String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

actor ProcessRPCTransport: RPCTransport {
    nonisolated let events: AsyncStream<RPCTransportEvent>

    private let executableURL: URL
    private let workingDirectoryURL: URL
    private let eventContinuation: AsyncStream<RPCTransportEvent>.Continuation
    private let environmentProvider: @Sendable () async throws -> [String: String]
    private let shutdownGracePeriod: Duration
    private let maxFrameBytes: Int

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutReaderTask: Task<Void, Never>?
    private var stderrReaderTask: Task<Void, Never>?
    private var writeTask: Task<Void, any Error>?
    private var stdinCloseTask: Task<Void, Never>?
    private var forceKillTask: Task<Void, Never>?
    private var terminationTask: Task<Int32, Never>?
    private var terminationMonitorTask: Task<Void, Never>?
    private var stdoutFramer = JSONLineFramer()
    private var stderrTail: BoundedDataTail
    private var generation = 0
    private var intentionalStopGeneration: Int?
    private var protocolError: String?
    private var startInProgress = false
    private var permanentlyStopped = false

    init(
        executableURL: URL,
        workingDirectoryURL: URL,
        maxStderrBytes: Int = 64 * 1024,
        maxFrameBytes: Int = 8 * 1024 * 1024,
        shutdownGracePeriod: Duration = .seconds(2),
        environmentProvider: @escaping @Sendable () async throws -> [String: String] = {
            try await LoginShellEnvironment.resolve()
        }
    ) {
        self.executableURL = executableURL
        self.workingDirectoryURL = workingDirectoryURL
        self.environmentProvider = environmentProvider
        self.shutdownGracePeriod = shutdownGracePeriod
        self.maxFrameBytes = max(1, maxFrameBytes)
        stderrTail = BoundedDataTail(limit: maxStderrBytes)

        let (events, continuation) = AsyncStream.makeStream(of: RPCTransportEvent.self)
        self.events = events
        eventContinuation = continuation
    }

    func start() async throws {
        guard !permanentlyStopped else { throw CancellationError() }
        guard process == nil, !startInProgress else {
            throw ProcessTransportError.alreadyRunning
        }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw ProcessTransportError.missingExecutable(executableURL.path)
        }
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: workingDirectoryURL.path,
                isDirectory: &isDirectory
            ),
            isDirectory.boolValue
        else {
            throw ProcessTransportError.invalidWorkingDirectory(workingDirectoryURL.path)
        }

        startInProgress = true
        defer { startInProgress = false }
        generation += 1
        let activeGeneration = generation
        stdoutFramer = JSONLineFramer(maxFrameBytes: maxFrameBytes)
        stderrTail = BoundedDataTail(limit: stderrTail.limit)
        protocolError = nil

        let child = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        child.executableURL = executableURL
        child.arguments = ["app-server", "--stdio"]
        child.currentDirectoryURL = workingDirectoryURL
        let environment = try await environmentProvider()
        try Task.checkCancellation()
        guard !permanentlyStopped else { throw CancellationError() }
        child.environment = environment
        child.standardInput = stdinPipe
        child.standardOutput = stdoutPipe
        child.standardError = stderrPipe

        let (terminations, terminationContinuation) = AsyncStream.makeStream(
            of: Int32.self,
            bufferingPolicy: .bufferingOldest(1)
        )
        child.terminationHandler = { terminatedProcess in
            terminationContinuation.yield(terminatedProcess.terminationStatus)
            terminationContinuation.finish()
        }

        process = child
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading

        do {
            try child.run()
        } catch {
            clearProcessHandles()
            throw error
        }

        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let stdoutReader = stdoutPipe.fileHandleForReading
        stdoutReaderTask = Task.detached { [weak self] in
            while !Task.isCancelled {
                let data = stdoutReader.availableData
                guard !data.isEmpty else {
                    await self?.finishStdout(generation: activeGeneration)
                    return
                }
                guard
                    let shouldContinue = await self?.consumeStdout(
                        data,
                        generation: activeGeneration
                    ),
                    shouldContinue
                else { return }
            }
        }
        let stderrReader = stderrPipe.fileHandleForReading
        stderrReaderTask = Task.detached { [weak self] in
            while !Task.isCancelled {
                let data = stderrReader.availableData
                guard !data.isEmpty else { return }
                await self?.consumeStderr(data, generation: activeGeneration)
            }
        }

        let terminationTask = Task {
            var iterator = terminations.makeAsyncIterator()
            return await iterator.next() ?? -1
        }
        self.terminationTask = terminationTask
        terminationMonitorTask = Task { [weak self] in
            let status = await terminationTask.value
            await self?.processTerminated(status: status, generation: activeGeneration)
        }
    }

    func send(_ data: Data) async throws {
        guard let stdinHandle, process?.isRunning == true else {
            throw ProcessTransportError.notRunning
        }
        let previousWrite = writeTask
        let write = Task.detached {
            try Task.checkCancellation()
            if let previousWrite {
                try await previousWrite.value
            }
            try Task.checkCancellation()
            try stdinHandle.write(contentsOf: data)
        }
        writeTask = write
        try await write.value
    }

    func stop() async {
        permanentlyStopped = true
        guard let child = process else {
            eventContinuation.finish()
            return
        }

        let activeGeneration = generation
        intentionalStopGeneration = activeGeneration
        writeTask?.cancel()
        closeStdinOffActor()
        if child.isRunning {
            child.terminate()
        }

        scheduleForceKill(for: child)
        let monitor = terminationMonitorTask
        await monitor?.value
        forceKillTask?.cancel()
    }

    private func consumeStdout(_ data: Data, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        do {
            for line in try stdoutFramer.append(data) {
                eventContinuation.yield(.line(Data(line.utf8)))
            }
            return true
        } catch let JSONLineFramerError.frameTooLarge(limit) {
            protocolError = "JSON-RPC frame exceeded \(limit) bytes."
            terminateAfterProtocolError(generation: generation)
            return false
        } catch {
            protocolError = error.localizedDescription
            terminateAfterProtocolError(generation: generation)
            return false
        }
    }

    private func consumeStderr(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        stderrTail.append(data)
    }

    private func finishStdout(generation: Int) {
        guard generation == self.generation else { return }
        do {
            try stdoutFramer.finish()
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                await self?.terminateForClosedStdout(generation: generation)
            }
        } catch let JSONLineFramerError.incompleteFrame(bytes) {
            protocolError = "JSON-RPC stream ended with an incomplete JSON-RPC frame of \(bytes) bytes."
            terminateAfterProtocolError(generation: generation)
        } catch {
            protocolError = error.localizedDescription
            terminateAfterProtocolError(generation: generation)
        }
    }

    private func terminateForClosedStdout(generation: Int) {
        guard
            generation == self.generation,
            protocolError == nil,
            process?.isRunning == true
        else { return }
        protocolError = "JSON-RPC stdout closed unexpectedly."
        terminateAfterProtocolError(generation: generation)
    }

    private func processTerminated(status: Int32, generation: Int) async {
        guard generation == self.generation else { return }
        forceKillTask?.cancel()
        writeTask?.cancel()
        closeStdinOffActor()
        await stdoutReaderTask?.value
        await stderrReaderTask?.value
        guard generation == self.generation else { return }
        let tail = [protocolError, stderrTail.string.isEmpty ? nil : stderrTail.string]
            .compactMap { $0 }
            .joined(separator: "\n")
        let intentionalStop = intentionalStopGeneration == generation
        await stdinCloseTask?.value
        permanentlyStopped = true
        clearProcessHandles()
        intentionalStopGeneration = nil
        if !intentionalStop {
            eventContinuation.yield(.terminated(exitCode: status, stderrTail: tail))
        }
        eventContinuation.finish()
    }

    private func terminateAfterProtocolError(generation: Int) {
        guard
            generation == self.generation,
            let process,
            process.isRunning
        else { return }

        writeTask?.cancel()
        closeStdinOffActor()
        process.terminate()
        scheduleForceKill(for: process)
    }

    private func closeStdinOffActor() {
        guard let stdinHandle else { return }
        self.stdinHandle = nil
        stdinCloseTask = Task.detached {
            try? stdinHandle.close()
        }
    }

    private func scheduleForceKill(for process: Process) {
        forceKillTask?.cancel()
        let pid = process.processIdentifier
        let gracePeriod = shutdownGracePeriod
        forceKillTask = Task.detached {
            do {
                try await Task.sleep(for: gracePeriod)
            } catch {
                return
            }
            kill(pid, SIGKILL)
        }
    }

    private func clearProcessHandles() {
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdinHandle = nil
        writeTask?.cancel()
        writeTask = nil
        stdinCloseTask?.cancel()
        stdinCloseTask = nil
        forceKillTask?.cancel()
        forceKillTask = nil
        stdoutHandle = nil
        stderrHandle = nil
        stdoutReaderTask = nil
        stderrReaderTask = nil
        terminationTask = nil
        terminationMonitorTask = nil
        process = nil
    }
}

enum CodexCLI {
    static func version(
        executableURL: URL,
        workingDirectoryURL: URL,
        environment: [String: String],
        timeout: Duration = .seconds(5)
    ) async throws -> String {
        let result = try await CapturedProcess.run(
            executableURL: executableURL,
            arguments: ["--version"],
            currentDirectoryURL: workingDirectoryURL,
            environment: environment,
            timeout: timeout
        )
        let output = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.terminationStatus == 0 else {
            let error = String(decoding: result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProcessTransportError.versionCheckFailed(
                result.terminationStatus,
                error
            )
        }
        return output
    }
}

extension CodexAppServer {
    nonisolated static func live(
        runtimeContext: CodexRuntimeContext,
        executablePath: String = "/opt/homebrew/bin/codex",
        cwd: String = "/Users/lecktang/Documents/desktop-pet"
    ) -> CodexAppServer {
        let executableURL = URL(fileURLWithPath: executablePath)
        let workingDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        return CodexAppServer(
            transport: ProcessRPCTransport(
                executableURL: executableURL,
                workingDirectoryURL: workingDirectoryURL,
                environmentProvider: {
                    try await runtimeContext.environment()
                }
            ),
            versionProvider: {
                try await runtimeContext.version()
            }
        )
    }
}
