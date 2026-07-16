import Darwin
import Foundation

enum Subprocess {
    struct Output: Equatable, Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    enum Error: Swift.Error, Equatable, LocalizedError, Sendable {
        case timedOut(String)

        var errorDescription: String? {
            switch self {
            case let .timedOut(command):
                "\(command) timed out."
            }
        }
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectoryURL: URL? = nil,
        timeout: Duration,
        terminationGracePeriod: Duration = .seconds(1)
    ) async throws -> Output {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        if let environment { process.environment = environment }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdoutTask = Task.detached {
            try stdoutPipe.fileHandleForReading.readToEnd() ?? Data()
        }
        let stderrTask = Task.detached {
            try stderrPipe.fileHandleForReading.readToEnd() ?? Data()
        }

        let completed: Bool
        do {
            completed = try await waitForExit(process, timeout: timeout)
        } catch {
            await terminate(process, gracePeriod: terminationGracePeriod)
            _ = try? await stdoutTask.value
            _ = try? await stderrTask.value
            throw error
        }

        if !completed {
            await terminate(process, gracePeriod: terminationGracePeriod)
        }
        let stdout = try await stdoutTask.value
        let stderr = try await stderrTask.value
        guard completed else { throw Error.timedOut(executableURL.path) }
        return Output(
            status: process.terminationStatus,
            stdout: stdout,
            stderr: stderr
        )
    }

    static func terminate(
        _ process: Process,
        gracePeriod: Duration = .seconds(1)
    ) async {
        guard process.isRunning else { return }
        process.terminate()

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: gracePeriod)
        while process.isRunning, clock.now < deadline {
            await pause()
        }
        guard process.isRunning else { return }

        _ = Darwin.kill(process.processIdentifier, SIGKILL)
        while process.isRunning {
            await pause()
        }
    }

    private static func waitForExit(
        _ process: Process,
        timeout: Duration
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while process.isRunning, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return !process.isRunning
    }

    private static func pause() async {
        await Task.detached {
            try? await Task.sleep(for: .milliseconds(10))
        }.value
    }
}
