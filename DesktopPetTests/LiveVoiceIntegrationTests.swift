import AppKit
import Combine
import XCTest
@testable import DesktopPet

@MainActor
final class LiveVoiceIntegrationTests: XCTestCase {
    func testStartToRequestedCloseUsesOneExactRealtimeWireContract() async throws {
        let transport = IntegrationRPCTransport()
        let server = CodexAppServer(transport: transport)
        let media = IntegrationMediaHarness()
        let coordinator = LiveVoiceCoordinator(
            hostFactory: { generation, _, eventHandler in
                media.makeHost(
                    generation: generation,
                    eventHandler: eventHandler
                )
            }
        )
        let mediaMount = IntegrationMediaMount()
        coordinator.installMediaMount(mediaMount)

        let connect = Task {
            try await server.connect { event in
                guard case let .realtime(realtime) = event else { return }
                await MainActor.run {
                    coordinator.consume(
                        realtime,
                        selectedThreadID: "voice-thread"
                    )
                }
            }
        }

        let initialize = try decodeRequest(
            await transport.nextOutgoing()
        )
        XCTAssertEqual(initialize.method, "initialize")
        XCTAssertEqual(
            initialize.params,
            CodexRequestFactory.initializeParams(realtimeEnabled: true)
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: initialize.id,
                result: .object([
                    "codexHome": .string("/Users/test/.codex"),
                    "platformFamily": .string("unix"),
                    "platformOs": .string("macos"),
                    "userAgent": .string("codex-app-server/0.145.0"),
                ])
            )
        )
        let initialized = try decodeMessage(
            await transport.nextOutgoing()
        )
        XCTAssertEqual(
            initialized,
            .notification(method: "initialized", params: .object([:]))
        )
        let connectionInfo = try await connect.value
        XCTAssertEqual(connectionInfo.liveVoiceAvailability, .available)

        XCTAssertTrue(
            coordinator.start(
                context: LiveVoiceStartContext(
                    connectionIsReady: true,
                    availability: .available,
                    threadID: "voice-thread",
                    isSwitchingThread: false,
                    isSubmittingInput: false,
                    isTurnActive: false
                ),
                remote: server
            )
        )
        let host = try XCTUnwrap(media.host)
        host.emit(.captureStarted(generation: host.generation))

        let start = try decodeRequest(
            await transport.nextOutgoing()
        )
        XCTAssertEqual(start.method, "thread/realtime/start")
        XCTAssertEqual(
            start.params,
            .object([
                "threadId": .string("voice-thread"),
                "version": .string("v3"),
                "outputModality": .string("audio"),
                "transport": .object([
                    "type": .string("webrtc"),
                    "sdp": .string("v=0\r\no=desktop-pet-offer"),
                ]),
            ])
        )

        let listening = expectation(description: "voice reaches listening")
        var listeningSubscription: AnyCancellable?
        listeningSubscription = coordinator.$presentation
            .filter { $0.state == .listening(muted: false) }
            .sink { _ in listening.fulfill() }

        await transport.receive(
            try RPCWireEncoder.notification(
                method: "thread/realtime/started",
                params: .object([
                    "threadId": .string("voice-thread"),
                    "realtimeSessionId": .string("voice-thread"),
                    "version": .string("v3"),
                ])
            )
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: start.id,
                result: .object([:])
            )
        )
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "thread/realtime/sdp",
                params: .object([
                    "threadId": .string("voice-thread"),
                    "sdp": .string("v=0\r\no=codex-answer"),
                ])
            )
        )
        await fulfillment(of: [host.answerApplied], timeout: 1)
        host.emit(
            .peerState(
                generation: host.generation,
                state: .connected
            )
        )
        await fulfillment(of: [listening], timeout: 1)
        XCTAssertEqual(host.appliedAnswers, ["v=0\r\no=codex-answer"])

        let idle = expectation(description: "requested close reaches idle")
        var idleSubscription: AnyCancellable?
        idleSubscription = coordinator.$presentation
            .filter { $0.state == .idle }
            .sink { _ in idle.fulfill() }

        coordinator.end(reason: .user)
        let stop = try decodeRequest(
            await transport.nextOutgoing()
        )
        XCTAssertEqual(host.stopAndDisposeCount, 1)
        XCTAssertEqual(stop.method, "thread/realtime/stop")
        XCTAssertEqual(
            stop.params,
            .object(["threadId": .string("voice-thread")])
        )
        await transport.receive(
            try RPCWireEncoder.response(
                id: stop.id,
                result: .object([:])
            )
        )
        await transport.receive(
            try RPCWireEncoder.notification(
                method: "thread/realtime/closed",
                params: .object([
                    "threadId": .string("voice-thread"),
                    "reason": .string("requested"),
                ])
            )
        )
        await fulfillment(of: [idle], timeout: 1)

        withExtendedLifetime((listeningSubscription, idleSubscription)) {}
        await server.disconnect()
    }

    private func decodeRequest(
        _ data: Data?
    ) throws -> (id: RPCID, method: String, params: JSONValue) {
        let message = try decodeMessage(data)
        guard case let .request(id, method, params) = message else {
            throw IntegrationTestError.expectedRequest
        }
        return (id, method, params)
    }

    private func decodeMessage(_ data: Data?) throws -> RPCMessage {
        guard let data else {
            throw IntegrationTestError.outgoingEnded
        }
        return try RPCMessageCodec.decode(data)
    }
}

private actor IntegrationRPCTransport: RPCTransport {
    private var eventHandler:
        (@Sendable (RPCTransportEvent) async -> Void)?
    private var outgoing: [Data] = []
    private var outgoingWaiter: CheckedContinuation<Data, Never>?

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        self.eventHandler = eventHandler
        return RPCTransportStartInfo(
            launchMode: .realtimeV3,
            preflight: .verified
        )
    }

    func send(_ data: Data) async throws {
        if let outgoingWaiter {
            self.outgoingWaiter = nil
            outgoingWaiter.resume(returning: data)
        } else {
            outgoing.append(data)
        }
    }

    func stop() {
        eventHandler = nil
    }

    func receive(_ data: Data) async {
        await eventHandler?(.line(data))
    }

    func nextOutgoing() async -> Data {
        if !outgoing.isEmpty {
            return outgoing.removeFirst()
        }
        return await withCheckedContinuation { continuation in
            precondition(outgoingWaiter == nil)
            outgoingWaiter = continuation
        }
    }
}

@MainActor
private final class IntegrationMediaHarness {
    private(set) var host: IntegrationMediaHost?

    func makeHost(
        generation: UInt64,
        eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) -> IntegrationMediaHost {
        let host = IntegrationMediaHost(
            generation: generation,
            eventHandler: eventHandler
        )
        self.host = host
        return host
    }
}

@MainActor
private final class IntegrationMediaHost: VoiceMediaHosting {
    let generation: UInt64
    let answerApplied = XCTestExpectation(
        description: "answer applied to media host"
    )
    private(set) var appliedAnswers: [String] = []
    private(set) var stopAndDisposeCount = 0

    private let eventHandler: VoiceWebViewHost.EventHandler

    init(
        generation: UInt64,
        eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) {
        self.generation = generation
        self.eventHandler = eventHandler
    }

    func requestOffer() async throws -> String {
        "v=0\r\no=desktop-pet-offer"
    }

    func applyAnswer(_ sdp: String) async throws {
        appliedAnswers.append(sdp)
        answerApplied.fulfill()
    }

    func setMuted(_: Bool) async throws {}

    func stopAndDispose()
        -> Task<Result<Void, VoiceMediaHostError>, Never>
    {
        stopAndDisposeCount += 1
        return Task { .success(()) }
    }

    func emit(_ event: VoiceMediaEvent) {
        eventHandler(event)
    }
}

@MainActor
private final class IntegrationMediaMount: VoiceMediaViewMounting {
    func mountVoiceMediaView(_: NSView) {}
    func unmountVoiceMediaView(_: NSView) {}
}

private enum IntegrationTestError: Error {
    case expectedRequest
    case outgoingEnded
}
