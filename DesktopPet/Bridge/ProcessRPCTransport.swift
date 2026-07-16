import Foundation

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

enum LoginShellEnvironment {
    private static let sentinel = Data("__CODEX_ENV_START__\0".utf8)

    static func resolve(
        shellURL: URL = URL(fileURLWithPath: "/bin/zsh"),
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> [String: String] {
        let output = try await Subprocess.run(
            executableURL: shellURL,
            arguments: [
                "-lic",
                "/usr/bin/printf '__CODEX_ENV_START__\\0'; /usr/bin/env -0",
            ],
            environment: inherited,
            timeout: .seconds(10)
        )
        guard output.status == 0 else {
            throw ProcessTransportError.loginShellFailed(output.status)
        }

        var result = inherited
        for (key, value) in parse(output.stdout) {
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

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutReaderTask: Task<Void, Never>?
    private var stderrReaderTask: Task<Void, Never>?
    private var stdoutFramer = JSONLineFramer()
    private var stderrTail: BoundedDataTail
    private var generation = 0

    init(
        executableURL: URL,
        workingDirectoryURL: URL,
        maxStderrBytes: Int = 64 * 1024,
        environmentProvider: @escaping @Sendable () async throws -> [String: String] = {
            try await LoginShellEnvironment.resolve()
        }
    ) {
        self.executableURL = executableURL
        self.workingDirectoryURL = workingDirectoryURL
        self.environmentProvider = environmentProvider
        stderrTail = BoundedDataTail(limit: maxStderrBytes)

        var continuation: AsyncStream<RPCTransportEvent>.Continuation!
        events = AsyncStream {
            continuation = $0
        }
        eventContinuation = continuation
    }

    func start() async throws {
        guard process == nil else { throw ProcessTransportError.alreadyRunning }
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

        generation += 1
        let activeGeneration = generation
        stdoutFramer = JSONLineFramer()
        stderrTail = BoundedDataTail(limit: stderrTail.limit)

        let child = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        child.executableURL = executableURL
        child.arguments = ["app-server", "--stdio"]
        child.currentDirectoryURL = workingDirectoryURL
        let environment = try await environmentProvider()
        try Task.checkCancellation()
        guard activeGeneration == generation else { throw CancellationError() }
        child.environment = environment
        child.standardInput = stdinPipe
        child.standardOutput = stdoutPipe
        child.standardError = stderrPipe

        child.terminationHandler = { [weak self] terminatedProcess in
            let status = terminatedProcess.terminationStatus
            Task { await self?.processTerminated(status: status, generation: activeGeneration) }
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

        stdoutReaderTask = Task.detached { [weak self] in
            let handle = stdoutPipe.fileHandleForReading
            while !Task.isCancelled {
                let data = handle.availableData
                guard !data.isEmpty else { return }
                await self?.consumeStdout(data, generation: activeGeneration)
            }
        }
        stderrReaderTask = Task.detached { [weak self] in
            let handle = stderrPipe.fileHandleForReading
            while !Task.isCancelled {
                let data = handle.availableData
                guard !data.isEmpty else { return }
                await self?.consumeStderr(data, generation: activeGeneration)
            }
        }
    }

    func send(_ data: Data) async throws {
        guard let stdinHandle, process?.isRunning == true else {
            throw ProcessTransportError.notRunning
        }
        try stdinHandle.write(contentsOf: data)
    }

    func stop() async {
        generation += 1
        guard let child = process else {
            clearProcessHandles()
            return
        }
        try? stdinHandle?.close()
        stdinHandle = nil
        await Subprocess.terminate(child, gracePeriod: .seconds(1))

        let stdoutTask = stdoutReaderTask
        let stderrTask = stderrReaderTask
        await stdoutTask?.value
        await stderrTask?.value
        clearProcessHandles()
    }

    private func consumeStdout(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        for line in stdoutFramer.append(data) {
            eventContinuation.yield(.line(Data(line.utf8)))
        }
    }

    private func consumeStderr(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        stderrTail.append(data)
    }

    private func processTerminated(status: Int32, generation: Int) async {
        guard generation == self.generation else { return }
        let stdoutTask = stdoutReaderTask
        let stderrTask = stderrReaderTask
        await stdoutTask?.value
        await stderrTask?.value
        guard generation == self.generation else { return }
        let tail = stderrTail.string
        clearProcessHandles()
        eventContinuation.yield(.terminated(exitCode: status, stderrTail: tail))
    }

    private func clearProcessHandles() {
        stdoutReaderTask?.cancel()
        stderrReaderTask?.cancel()
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        stdoutReaderTask = nil
        stderrReaderTask = nil
        process = nil
    }
}

enum CodexCLI {
    static func version(
        executableURL: URL,
        workingDirectoryURL: URL
    ) async throws -> String {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executableURL
        process.arguments = ["--version"]
        process.currentDirectoryURL = workingDirectoryURL
        process.environment = try await LoginShellEnvironment.resolve()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()

        let output = String(
            decoding: stdout.fileHandleForReading.readDataToEndOfFile(),
            as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let error = String(
                decoding: stderr.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProcessTransportError.versionCheckFailed(
                process.terminationStatus,
                error
            )
        }
        return output
    }
}

extension CodexAppServer {
    nonisolated static func live(
        executablePath: String = "/opt/homebrew/bin/codex",
        cwd: String = "/Users/lecktang/Documents/desktop-pet"
    ) -> CodexAppServer {
        let executableURL = URL(fileURLWithPath: executablePath)
        let workingDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        return CodexAppServer(
            transport: ProcessRPCTransport(
                executableURL: executableURL,
                workingDirectoryURL: workingDirectoryURL
            ),
            versionProvider: {
                try await CodexCLI.version(
                    executableURL: executableURL,
                    workingDirectoryURL: workingDirectoryURL
                )
            }
        )
    }
}
