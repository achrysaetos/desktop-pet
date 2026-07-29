import AppKit
import CoreFoundation
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class VoiceWebViewHostTests: XCTestCase {
    func testConfigurationIsDedicatedEphemeralAndHasNoInjectedScripts() {
        let controller = WKUserContentController()
        let configuration = VoiceWebViewHost.makeConfiguration(
            userContentController: controller
        )

        XCTAssertTrue(configuration.userContentController === controller)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, [])
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
        XCTAssertFalse(
            configuration.preferences.javaScriptCanOpenWindowsAutomatically
        )
        XCTAssertFalse(configuration.preferences.isTextInteractionEnabled)
        XCTAssertFalse(configuration.preferences.isElementFullscreenEnabled)
        XCTAssertTrue(controller.userScripts.isEmpty)
    }

    func testResourceValidationRequiresOnlyCanonicalPageAndRuntime() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }

        XCTAssertEqual(
            VoiceWebViewHost.resourceURL(in: fixture.bundle)?.standardizedFileURL,
            fixture.voiceDirectory
                .appendingPathComponent("voice.html")
                .standardizedFileURL
        )

        try "ignored".write(
            to: fixture.voiceDirectory.appendingPathComponent("extra.txt"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertNotNil(VoiceWebViewHost.resourceURL(in: fixture.bundle))

        try FileManager.default.removeItem(
            at: fixture.voiceDirectory.appendingPathComponent("voice-runtime.mjs")
        )
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: fixture.bundle))
    }

    func testResourceValidationRejectsSymlinkedRuntime() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let runtimeURL = fixture.voiceDirectory
            .appendingPathComponent("voice-runtime.mjs")
        let outsideURL = fixture.root.appendingPathComponent("outside.mjs")
        try FileManager.default.removeItem(at: runtimeURL)
        try "outside".write(
            to: outsideURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createSymbolicLink(
            at: runtimeURL,
            withDestinationURL: outsideURL
        )

        XCTAssertNil(VoiceWebViewHost.resourceURL(in: fixture.bundle))
    }

    func testPermissionGateGrantsOneExactMainFrameMicrophoneRequest() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let documentURL = fixture.voiceDirectory
            .appendingPathComponent("voice.html")
        var gate = VoiceCapturePermissionGate(
            generation: 31,
            documentURL: documentURL
        )

        gate.arm()
        XCTAssertEqual(
            gate.consumeDecision(
                isCurrentWebView: true,
                isMainFrame: true,
                frameURL: documentURL,
                originProtocol: "file",
                captureType: .microphone
            ),
            .grant
        )
        XCTAssertEqual(
            gate.consumeDecision(
                isCurrentWebView: true,
                isMainFrame: true,
                frameURL: documentURL,
                originProtocol: "file",
                captureType: .microphone
            ),
            .deny
        )

        gate.arm()
        XCTAssertEqual(
            gate.consumeDecision(
                isCurrentWebView: true,
                isMainFrame: false,
                frameURL: documentURL,
                originProtocol: "file",
                captureType: .microphone
            ),
            .deny
        )
        gate.arm()
        XCTAssertEqual(
            gate.consumeDecision(
                isCurrentWebView: true,
                isMainFrame: true,
                frameURL: documentURL,
                originProtocol: "https",
                captureType: .microphone
            ),
            .deny
        )
        gate.arm()
        XCTAssertEqual(
            gate.consumeDecision(
                isCurrentWebView: true,
                isMainFrame: true,
                frameURL: documentURL,
                originProtocol: "file",
                captureType: .cameraAndMicrophone
            ),
            .deny
        )
    }

    func testBridgeDecoderAcceptsOnlyDeclaredGenerationBoundEvents() {
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .event(.captureStarted(generation: 42))
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                [
                    "generation": "42",
                    "type": "peerState",
                    "state": "connected",
                ],
                currentGeneration: 42
            ),
            .event(.peerState(generation: 42, state: .connected))
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "captureStopped"],
                currentGeneration: 42
            ),
            .event(.captureStopped(generation: 42))
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                [
                    "generation": "42",
                    "type": "failure",
                    "operation": "media",
                    "message": "Media operation failed.",
                ],
                currentGeneration: 42
            ),
            .event(
                .failure(
                    generation: 42,
                    message: "Media operation failed."
                )
            )
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "41", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .stale
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "042", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .invalid
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "future"],
                currentGeneration: 42
            ),
            .invalid
        )
    }

    func testBridgeDecoderRejectsFailureMessageOverEightKiB() {
        let exactLimit = [
            "generation": "9",
            "type": "failure",
            "operation": "media",
            "message": String(repeating: "x", count: 8 * 1024),
        ]
        guard
            case let .event(.failure(_, accepted)) =
                VoiceBridgeMessageDecoder.decode(
                    exactLimit,
                    currentGeneration: 9
                )
        else {
            return XCTFail("Expected an 8 KiB failure message to be accepted")
        }
        XCTAssertEqual(accepted.utf8.count, 8 * 1024)

        let oversized = [
            "generation": "9",
            "type": "failure",
            "operation": "media",
            "message": String(repeating: "x", count: 8 * 1024 + 1),
        ]
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                oversized,
                currentGeneration: 9
            ),
            .oversized
        )
    }

    func testCommandsKeepSDPInBoundArguments() {
        let sdp = "v=0\r\na=ice-ufrag:never-interpolate-this"
        let invocation = VoiceJavaScriptCommand.applyAnswer(
            generation: 77,
            sdp: sdp
        ).invocation

        XCTAssertEqual(
            invocation.body,
            "return await globalThis.desktopPetVoice.applyAnswer(generation, sdp)"
        )
        XCTAssertEqual(invocation.arguments["generation"] as? String, "77")
        XCTAssertEqual(invocation.arguments["sdp"] as? String, sdp)
        XCTAssertFalse(invocation.body.contains(sdp))
    }

    func testOfferAnswerAndMuteUseTypedStructuredCalls() async throws {
        let fixture = try makeHost()
        defer { fixture.bundleFixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "v=0\r\no=offer"]),
            .success(true),
            .success(true),
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )

        let offer = try await fixture.host.requestOffer()
        XCTAssertEqual(offer, "v=0\r\no=offer")
        try await fixture.host.applyAnswer("v=0\r\no=answer")
        try await fixture.host.setMuted(true)

        XCTAssertEqual(
            fixture.operations.calls.map(\.contentWorld),
            Array(repeating: WKContentWorld.page, count: 4)
        )
        XCTAssertTrue(fixture.operations.calls.allSatisfy { $0.frame == nil })
        XCTAssertEqual(
            fixture.operations.calls[2].arguments["sdp"] as? String,
            "v=0\r\no=answer"
        )
        _ = await fixture.host.stopAndDispose().value
    }

    func testStopAndDisposeIsIdempotent() async throws {
        let fixture = try await makeStartedHost()
        defer { fixture.bundleFixture.remove() }
        fixture.operations.captureState = .active

        let first = fixture.host.stopAndDispose()
        let second = fixture.host.stopAndDispose()

        assertSuccess(await first.value)
        assertSuccess(await second.value)
        XCTAssertEqual(
            fixture.operations.captureStateRequests,
            [.muted, .none]
        )
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body
                    == VoiceJavaScriptCommand.stopMedia(
                        generation: 5
                    ).invocation.body
            }.count,
            1
        )
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body
                    == VoiceJavaScriptCommand.closeTransport(
                        generation: 5
                    ).invocation.body
            }.count,
            1
        )
        XCTAssertNil(fixture.host.webView)
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)
    }

    func testCleanupTimeoutDestroysWebViewAndReportsCaptureDidNotRelease()
        async throws
    {
        let sleeper = VoiceManualSleeper()
        let fixture = try await makeStartedHost(sleeper: sleeper)
        defer { fixture.bundleFixture.remove() }
        fixture.operations.captureState = .active
        fixture.operations.captureBehavior = .pending

        let cleanup = fixture.host.stopAndDispose()
        await waitUntil {
            fixture.operations.captureStateRequests == [.muted]
                && fixture.operations.calls.contains {
                    $0.body
                        == VoiceJavaScriptCommand.closeTransport(
                            generation: 5
                        ).invocation.body
                }
        }
        await sleeper.resumeCurrentOrNextSleep()

        assertFailure(
            await cleanup.value,
            equals: .captureDidNotRelease
        )
        XCTAssertNil(fixture.host.webView)
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)

        fixture.operations.captureBehavior = .immediate
        fixture.operations.resolveCaptureRequests()
    }

    func testCanonicalVoicePageLoadsRuntimeDirectly() async throws {
        let documentURL = try XCTUnwrap(
            VoiceWebViewHost.resourceURL(in: .main)
        )
        let html = try String(contentsOf: documentURL, encoding: .utf8)
        XCTAssertTrue(
            html.contains("<script src=\"voice-runtime.mjs\"></script>")
        )
        XCTAssertFalse(html.contains("<script type=\"module\">"))

        let controller = WKUserContentController()
        let sink = VoiceMessageSink()
        controller.add(
            sink,
            contentWorld: .page,
            name: VoiceWebViewHost.handlerName
        )
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: VoiceWebViewHost.makeConfiguration(
                userContentController: controller
            )
        )
        let load = VoiceLoadDelegate(documentURL: documentURL)
        webView.navigationDelegate = load
        webView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )

        await fulfillment(of: [load.finished], timeout: 5)
        let result = try await webView.callAsyncJavaScript(
            VoiceJavaScriptCommand.bootstrap.invocation.body,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        XCTAssertTrue(isTrue(result))

        controller.removeScriptMessageHandler(
            forName: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    private func makeStartedHost(
        sleeper: VoiceManualSleeper? = nil
    ) async throws -> VoiceHostFixture {
        let fixture = try makeHost(sleeper: sleeper)
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .success(true),
            .success(true),
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        return fixture
    }

    private func makeHost(
        sleeper: VoiceManualSleeper? = nil
    ) throws -> VoiceHostFixture {
        let bundleFixture = try VoiceBundleFixture()
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        let host = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { duration in
                    if let sleeper {
                        try await sleeper.sleep(duration)
                    } else {
                        try await Task.sleep(for: duration)
                    }
                }
            )
        )
        return VoiceHostFixture(
            host: host,
            bundleFixture: bundleFixture,
            mount: mount,
            operations: operations
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Condition did not become true")
    }

    private func assertSuccess(
        _ result: Result<Void, VoiceMediaHostError>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case let .failure(error) = result {
            XCTFail(
                "Expected success, received \(error)",
                file: file,
                line: line
            )
        }
    }

    private func assertFailure(
        _ result: Result<Void, VoiceMediaHostError>,
        equals expected: VoiceMediaHostError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case let .failure(error) = result else {
            return XCTFail("Expected failure", file: file, line: line)
        }
        XCTAssertEqual(error, expected, file: file, line: line)
    }

    private func isTrue(_ value: Any?) -> Bool {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }
}

@MainActor
private final class VoiceMountSpy: VoiceMediaViewMounting {
    private(set) var mountedViews: [NSView] = []
    private(set) var unmountedViews: [ObjectIdentifier] = []

    func mountVoiceMediaView(_ view: NSView) {
        mountedViews.append(view)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        mountedViews.removeAll { $0 === view }
        unmountedViews.append(ObjectIdentifier(view))
    }
}

@MainActor
private final class VoiceOperationsFake: VoiceWebViewOperating {
    struct Call {
        let body: String
        let arguments: [String: Any]
        let frame: WKFrameInfo?
        let contentWorld: WKContentWorld
    }

    enum Response {
        case success(Any?)
        case failure(any Error)
        case pending
    }

    enum CaptureBehavior {
        case immediate
        case pending
    }

    private enum PendingOutcome: @unchecked Sendable {
        case value(Any?)
        case failure(any Error)
    }

    var captureState: WKMediaCaptureState = .none
    var microphoneCaptureState: WKMediaCaptureState { captureState }
    var results: [Response] = []
    var captureBehavior = CaptureBehavior.immediate
    private(set) var calls: [Call] = []
    private(set) var captureStateRequests: [WKMediaCaptureState] = []
    private var callContinuations: [
        CheckedContinuation<PendingOutcome, Never>
    ] = []
    private var captureContinuations: [CheckedContinuation<Void, Never>] = []

    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
        captureStateRequests.append(state)
        if captureBehavior == .pending {
            await withCheckedContinuation {
                captureContinuations.append($0)
            }
        }
        captureState = state
    }

    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any? {
        calls.append(
            Call(
                body: body,
                arguments: arguments,
                frame: frame,
                contentWorld: contentWorld
            )
        )
        let response = results.isEmpty ? .success(true) : results.removeFirst()
        switch response {
        case let .success(value):
            return value
        case let .failure(error):
            throw error
        case .pending:
            let outcome = await withCheckedContinuation {
                callContinuations.append($0)
            }
            switch outcome {
            case let .value(value):
                return value
            case let .failure(error):
                throw error
            }
        }
    }

    func resolveCaptureRequests() {
        let continuations = captureContinuations
        captureContinuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }
}

private actor VoiceManualSleeper {
    private struct Request {
        let id: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var nextID: UInt64 = 0
    private var requests: [Request] = []
    private var resumePermits = 0

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        if resumePermits > 0 {
            resumePermits -= 1
            return
        }
        nextID &+= 1
        let id = nextID
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                requests.append(Request(id: id, continuation: $0))
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    func resumeCurrentOrNextSleep() {
        guard !requests.isEmpty else {
            resumePermits += 1
            return
        }
        let pending = requests
        requests.removeAll()
        for request in pending {
            request.continuation.resume()
        }
    }

    private func cancel(id: UInt64) {
        guard
            let index = requests.firstIndex(where: { $0.id == id })
        else { return }
        requests.remove(at: index).continuation.resume(
            throwing: CancellationError()
        )
    }
}

@MainActor
private final class VoiceLoadDelegate: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "voice runtime loaded")
    private let documentURL: URL

    init(documentURL: URL) {
        self.documentURL = documentURL.standardizedFileURL
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        if webView.url?.standardizedFileURL == documentURL {
            finished.fulfill()
        }
    }
}

@MainActor
private final class VoiceMessageSink: NSObject, WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {}
}

@MainActor
private struct VoiceHostFixture {
    let host: VoiceWebViewHost
    let bundleFixture: VoiceBundleFixture
    let mount: VoiceMountSpy
    let operations: VoiceOperationsFake
}

private final class VoiceBundleFixture: @unchecked Sendable {
    let root: URL
    let bundle: Bundle
    let voiceDirectory: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "VoiceBundle-\(UUID().uuidString)",
                isDirectory: true
            )
        let bundleURL = root.appendingPathComponent(
            "Fixture.bundle",
            isDirectory: true
        )
        let contents = bundleURL.appendingPathComponent(
            "Contents",
            isDirectory: true
        )
        let resources = contents.appendingPathComponent(
            "Resources",
            isDirectory: true
        )
        voiceDirectory = resources.appendingPathComponent(
            "Voice",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: voiceDirectory,
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier":
                "com.desktop-pet.voice-fixture.\(UUID().uuidString)",
            "CFBundleName": "VoiceFixture",
            "CFBundlePackageType": "BNDL",
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(
            to: contents.appendingPathComponent("Info.plist")
        )
        try "<html></html>".write(
            to: voiceDirectory.appendingPathComponent("voice.html"),
            atomically: true,
            encoding: .utf8
        )
        try "export {};".write(
            to: voiceDirectory.appendingPathComponent("voice-runtime.mjs"),
            atomically: true,
            encoding: .utf8
        )
        bundle = try XCTUnwrap(Bundle(url: bundleURL))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
