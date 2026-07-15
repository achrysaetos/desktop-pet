import Foundation

enum RPCTransportEvent: Equatable, Sendable {
    case line(Data)
    case terminated(exitCode: Int32, stderrTail: String)
}

protocol RPCTransport: Sendable {
    var events: AsyncStream<RPCTransportEvent> { get }

    func start() async throws
    func send(_ data: Data) async throws
    func stop() async
}
