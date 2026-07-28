import Foundation
@testable import DesktopPet

actor ScriptedRPCTransport: RPCTransport {
    nonisolated let outgoing: AsyncStream<RPCMessage>

    private let outgoingContinuation: AsyncStream<RPCMessage>.Continuation
    private let startInfo: RPCTransportStartInfo
    private var eventHandler: (@Sendable (RPCTransportEvent) async -> Void)?

    init(startInfo: RPCTransportStartInfo) {
        self.startInfo = startInfo
        var continuation: AsyncStream<RPCMessage>.Continuation!
        outgoing = AsyncStream(bufferingPolicy: .bufferingOldest(64)) {
            continuation = $0
        }
        outgoingContinuation = continuation
    }

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        self.eventHandler = eventHandler
        return startInfo
    }

    func send(_ data: Data) async throws {
        let message = try RPCMessageCodec.decode(data)
        switch outgoingContinuation.yield(message) {
        case .enqueued:
            break
        case .dropped:
            throw ScriptedRPCTransportError.outgoingBufferOverflow
        case .terminated:
            throw ScriptedRPCTransportError.outgoingStreamTerminated
        @unknown default:
            throw ScriptedRPCTransportError.outgoingStreamTerminated
        }
    }

    func stop() async {
        eventHandler = nil
    }

    func receive(_ message: RPCMessage) async throws {
        let data: Data
        switch message {
        case let .response(id, result):
            data = try RPCWireEncoder.response(id: id, result: result)
        case let .failure(id, error):
            data = try RPCWireEncoder.failure(id: id, error: error)
        case let .request(id, method, params):
            data = try RPCWireEncoder.request(id: id, method: method, params: params)
        case let .notification(method, params):
            data = try RPCWireEncoder.notification(method: method, params: params)
        }
        await eventHandler?(.line(data))
    }

    func terminate(exitCode: Int32, stderr: String) async {
        await eventHandler?(
            .terminated(exitCode: exitCode, stderrTail: stderr)
        )
    }
}

private enum ScriptedRPCTransportError: Error {
    case outgoingBufferOverflow
    case outgoingStreamTerminated
}
