import AppKit
import CoreFoundation
import Foundation
import WebKit

enum VoicePeerState: String, Equatable, Sendable {
    case connecting
    case connected
    case disconnected
    case failed
    case closed
}

enum VoiceMediaEvent: Equatable, Sendable {
    case captureStarted(generation: UInt64)
    case peerState(generation: UInt64, state: VoicePeerState)
    case captureStopped(generation: UInt64)
    case failure(generation: UInt64, message: String)
    case contentProcessTerminated(generation: UInt64)
}

enum VoiceMediaHostError: Error, Equatable, LocalizedError, Sendable {
    case resourceUnavailable
    case pageUnavailable
    case invalidBridgeMessage
    case oversizedBridgeMessage
    case invalidOffer
    case invalidAnswer
    case staleGeneration
    case javascript(operation: String)
    case captureDidNotRelease

    var errorDescription: String? {
        switch self {
        case .resourceUnavailable:
            "Voice media resources are unavailable."
        case .pageUnavailable:
            "The voice media page is unavailable."
        case .invalidBridgeMessage:
            "The voice media bridge returned an invalid message."
        case .oversizedBridgeMessage:
            "The voice media bridge message exceeded its size limit."
        case .invalidOffer:
            "The voice media page returned an invalid offer."
        case .invalidAnswer:
            "The voice media answer is invalid."
        case .staleGeneration:
            "The voice media generation is stale."
        case let .javascript(operation):
            "The voice media operation failed (\(operation))."
        case .captureDidNotRelease:
            "Microphone capture did not release before the cleanup deadline."
        }
    }
}

@MainActor
protocol VoiceMediaHosting: AnyObject {
    var generation: UInt64 { get }
    func requestOffer() async throws -> String
    func applyAnswer(_ sdp: String) async throws
    func setMuted(_ muted: Bool) async throws
    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never>
    func closeTransport() -> Task<Void, Never>
    func dispose()
}

@MainActor
protocol VoiceMediaViewMounting: AnyObject {
    func mountVoiceMediaView(_ view: NSView)
    func unmountVoiceMediaView(_ view: NSView)
}

@MainActor
protocol VoiceWebViewOperating: AnyObject {
    var microphoneCaptureState: WKMediaCaptureState { get }
    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async
    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any?
}

typealias VoiceHostSleeping = @Sendable (Duration) async throws -> Void
typealias VoiceWebViewOperationsFactory = @MainActor (
    WKWebView
) -> any VoiceWebViewOperating

private typealias VoiceSetMicrophoneCaptureStateImplementation =
    @convention(c) (
        AnyObject,
        Selector,
        WKMediaCaptureState,
        @convention(block) @escaping () -> Void
    ) -> Void

private final class VoiceJavaScriptCallbackOutcome: @unchecked Sendable {
    private enum Value {
        case success(Any?)
        case failure(any Error)
    }

    private let value: Value

    init(result: Result<Any?, any Error>) {
        switch result {
        case let .success(value):
            self.value = .success(value)
        case let .failure(error):
            self.value = .failure(error)
        }
    }

    func get() throws -> Any? {
        switch value {
        case let .success(value):
            return value
        case let .failure(error):
            throw error
        }
    }
}

@MainActor
final class VoiceWebViewOperations: VoiceWebViewOperating {
    private weak var webView: WKWebView?
    private static let setMicrophoneCaptureStateSelector = NSSelectorFromString(
        "setMicrophoneCaptureState:completionHandler:"
    )

    init(webView: WKWebView) {
        self.webView = webView
    }

    var microphoneCaptureState: WKMediaCaptureState {
        webView?.microphoneCaptureState ?? .none
    }

    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
        await withCheckedContinuation { continuation in
            guard
                let webView,
                webView.responds(
                    to: Self.setMicrophoneCaptureStateSelector
                )
            else {
                continuation.resume()
                return
            }
            let implementation = unsafeBitCast(
                webView.method(
                    for: Self.setMicrophoneCaptureStateSelector
                ),
                to: VoiceSetMicrophoneCaptureStateImplementation.self
            )
            implementation(
                webView,
                Self.setMicrophoneCaptureStateSelector,
                state
            ) {
                continuation.resume()
            }
        }
    }

    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any? {
        let outcome = await withCheckedContinuation { continuation in
            guard let webView else {
                continuation.resume(
                    returning: VoiceJavaScriptCallbackOutcome(
                        result: .failure(
                            VoiceMediaHostError.pageUnavailable
                        )
                    )
                )
                return
            }
            webView.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: frame,
                in: contentWorld
            ) { result in
                continuation.resume(
                    returning: VoiceJavaScriptCallbackOutcome(
                        result: result.map(Optional.some)
                    )
                )
            }
        }
        return try outcome.get()
    }
}

struct VoiceCapturePermissionContext: Equatable {
    let armedGeneration: UInt64?
    let currentGeneration: UInt64
    let isCurrentWebView: Bool
    let isMainFrame: Bool
    let frameURL: URL?
    let documentURL: URL
    let originProtocol: String
    let captureType: WKMediaCaptureType
}

enum VoiceCapturePermissionPolicy {
    static func decision(
        for context: VoiceCapturePermissionContext
    ) -> WKPermissionDecision {
        guard
            context.isCurrentWebView,
            context.armedGeneration == context.currentGeneration,
            context.isMainFrame,
            context.originProtocol == "file",
            context.captureType == .microphone,
            context.frameURL?.standardizedFileURL
                == context.documentURL.standardizedFileURL
        else { return .deny }
        return .grant
    }
}

struct VoiceCapturePermissionGate {
    let generation: UInt64
    let documentURL: URL
    private(set) var armedGeneration: UInt64?

    mutating func arm() {
        armedGeneration = generation
    }

    mutating func disarm() {
        armedGeneration = nil
    }

    mutating func consumeDecision(
        isCurrentWebView: Bool,
        isMainFrame: Bool,
        frameURL: URL?,
        originProtocol: String,
        captureType: WKMediaCaptureType
    ) -> WKPermissionDecision {
        let context = VoiceCapturePermissionContext(
            armedGeneration: armedGeneration,
            currentGeneration: generation,
            isCurrentWebView: isCurrentWebView,
            isMainFrame: isMainFrame,
            frameURL: frameURL,
            documentURL: documentURL,
            originProtocol: originProtocol,
            captureType: captureType
        )
        armedGeneration = nil
        return VoiceCapturePermissionPolicy.decision(for: context)
    }
}

enum VoiceBridgeMessageDecodeResult: Equatable {
    case event(VoiceMediaEvent)
    case stale
    case invalid
    case oversized
}

enum VoiceBridgeMessageDecoder {
    private static let maximumMessageBytes = 272 * 1024
    private static let maximumControlTextBytes = 8 * 1024

    static func decode(
        _ body: Any,
        currentGeneration: UInt64
    ) -> VoiceBridgeMessageDecodeResult {
        guard let dictionary = body as? [String: Any] else { return .invalid }
        let fieldByteLimits: [String: Int] = [
            "generation": 20,
            "type": 128,
            "state": 128,
            "message": maximumMessageBytes,
            "operation": 128,
            "name": 128
        ]
        guard
            Set(dictionary.keys).isSubset(of: Set(fieldByteLimits.keys)),
            dictionary.count <= 5
        else { return .invalid }
        for (key, value) in dictionary {
            guard
                let text = value as? String,
                let limit = fieldByteLimits[key]
            else { return .invalid }
            guard text.utf8.count <= limit else { return .oversized }
        }
        guard
            JSONSerialization.isValidJSONObject(dictionary),
            let encoded = try? JSONSerialization.data(withJSONObject: dictionary)
        else { return .invalid }
        guard encoded.count <= maximumMessageBytes else { return .oversized }
        guard
            let generationString = dictionary["generation"] as? String,
            isCanonicalGeneration(generationString),
            let generation = UInt64(generationString)
        else { return .invalid }
        guard generation == currentGeneration else { return .stale }
        guard let type = dictionary["type"] as? String else { return .invalid }

        switch type {
        case "captureStarted":
            guard hasExactKeys(dictionary, ["generation", "type"]) else {
                return .invalid
            }
            return .event(.captureStarted(generation: generation))
        case "peerState":
            guard
                hasExactKeys(dictionary, ["generation", "state", "type"]),
                let rawState = dictionary["state"] as? String,
                let state = VoicePeerState(rawValue: rawState)
            else { return .invalid }
            return .event(.peerState(generation: generation, state: state))
        case "captureStopped":
            guard hasExactKeys(dictionary, ["generation", "type"]) else {
                return .invalid
            }
            return .event(.captureStopped(generation: generation))
        case "failure":
            let keys = Set(dictionary.keys)
            guard
                keys == ["generation", "message", "operation", "type"]
                    || keys == ["generation", "message", "name", "operation", "type"],
                let operation = dictionary["operation"] as? String,
                isSafeIdentifier(operation),
                let rawMessage = dictionary["message"] as? String
            else { return .invalid }
            if let name = dictionary["name"] {
                guard let name = name as? String, isSafeIdentifier(name) else {
                    return .invalid
                }
            }
            return .event(
                .failure(
                    generation: generation,
                    message: sanitizedControlText(rawMessage)
                )
            )
        default:
            return .invalid
        }
    }

    private static func isCanonicalGeneration(_ value: String) -> Bool {
        guard
            !value.isEmpty,
            value == "0" || (
                value.first.map { ("1"..."9").contains($0) } == true
                    && value.dropFirst().allSatisfy(\.isNumber)
            ),
            let generation = UInt64(value)
        else { return false }
        return String(generation) == value
    }

    private static func hasExactKeys(
        _ dictionary: [String: Any],
        _ keys: Set<String>
    ) -> Bool {
        Set(dictionary.keys) == keys
    }

    private static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128 else { return false }
        return value.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57)
                || ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122)
                || $0 == "."
                || $0 == "-"
                || $0 == "_"
        }
    }

    private static func sanitizedControlText(_ value: String) -> String {
        var result = ""
        var byteCount = 0
        for scalar in value.unicodeScalars {
            let safeScalar: Unicode.Scalar
            if scalar.value < 0x20 || scalar.value == 0x7f {
                safeScalar = " "
            } else {
                safeScalar = scalar
            }
            let bytes = String(safeScalar).utf8.count
            guard byteCount + bytes <= maximumControlTextBytes else { break }
            result.unicodeScalars.append(safeScalar)
            byteCount += bytes
        }
        return result.isEmpty ? "Voice media operation failed." : result
    }
}

struct VoiceJavaScriptInvocation {
    let body: String
    let arguments: [String: Any]
}

enum VoiceJavaScriptCommand {
    case bootstrap
    case start(generation: UInt64)
    case applyAnswer(generation: UInt64, sdp: String)
    case setMuted(generation: UInt64, muted: Bool)
    case stopMedia(generation: UInt64)
    case closeTransport(generation: UInt64)

    var invocation: VoiceJavaScriptInvocation {
        switch self {
        case .bootstrap:
            VoiceJavaScriptInvocation(
                body: """
                if (!globalThis.desktopPetVoice) {
                  await new Promise((resolve) => {
                    const ready = () => resolve();
                    globalThis.addEventListener(
                      "desktopPetVoiceReady",
                      ready,
                      { once: true }
                    );
                    if (globalThis.desktopPetVoice) {
                      globalThis.removeEventListener(
                        "desktopPetVoiceReady",
                        ready
                      );
                      resolve();
                    }
                  });
                }
                const voice = globalThis.desktopPetVoice;
                const devices = navigator.mediaDevices;
                const descriptor = devices
                  ? Object.getOwnPropertyDescriptor(devices, "getDisplayMedia")
                  : undefined;
                return !!voice
                  && typeof voice.start === "function"
                  && typeof voice.applyAnswer === "function"
                  && typeof voice.setMuted === "function"
                  && typeof voice.stopMedia === "function"
                  && typeof voice.closeTransport === "function"
                  && !!devices
                  && Object.prototype.hasOwnProperty.call(devices, "getDisplayMedia")
                  && descriptor?.value === undefined
                  && descriptor?.writable === false
                  && descriptor?.configurable === false;
                """,
                arguments: [:]
            )
        case let .start(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.start(generation)",
                arguments: ["generation": String(generation)]
            )
        case let .applyAnswer(generation, sdp):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.applyAnswer(generation, sdp)",
                arguments: ["generation": String(generation), "sdp": sdp]
            )
        case let .setMuted(generation, muted):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.setMuted(generation, muted)",
                arguments: ["generation": String(generation), "muted": muted]
            )
        case let .stopMedia(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.stopMedia(generation)",
                arguments: ["generation": String(generation)]
            )
        case let .closeTransport(generation):
            VoiceJavaScriptInvocation(
                body: "return await globalThis.desktopPetVoice.closeTransport(generation)",
                arguments: ["generation": String(generation)]
            )
        }
    }
}

@MainActor
final class VoiceWebViewHost: NSObject, VoiceMediaHosting {
    typealias EventHandler = @MainActor (VoiceMediaEvent) -> Void

    static let handlerName = "desktopPetVoice"
    private static let maximumSDPBytes = 256 * 1024

    let generation: UInt64
    let documentURL: URL
    private(set) var webView: WKWebView?
    private(set) var currentNavigation: WKNavigation?

    private weak var mount: (any VoiceMediaViewMounting)?
    private var eventHandler: EventHandler?
    private let operations: any VoiceWebViewOperating
    private let sleep: VoiceHostSleeping
    private let cleanupTimeout: Duration
    private let readiness = VoicePageReadiness()
    private var permissionGate: VoiceCapturePermissionGate
    private var scriptMessageHandler: VoiceWeakScriptMessageHandler?
    private var navigationAuthorizationAvailable = true
    private var pendingOperations: [
        ObjectIdentifier: VoicePendingOperation
    ] = [:]
    private var localReleaseAttempt: VoiceLocalReleaseAttempt?
    private var localStopTask: Task<Result<Void, VoiceMediaHostError>, Never>?
    private var closeTask: Task<Void, Never>?
    private var disposeTask: Task<Void, Never>?
    private var downloads: Set<WKDownload> = []
    private var startInvoked = false
    private var ending = false
    private var closeCompleted = false
    private var disposeRequested = false
    private var destroyed = false

    static var displayCaptureGuardSource: String {
        """
        (() => {
          const devices = navigator.mediaDevices;
          if (!devices) return;
          try {
            Object.defineProperty(devices, "getDisplayMedia", {
              value: undefined,
              writable: false,
              configurable: false,
              enumerable: false,
            });
          } catch {}
        })();
        """
    }

    init?(
        generation: UInt64,
        bundle: Bundle,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping EventHandler,
        operationsFactory: @escaping VoiceWebViewOperationsFactory,
        sleep: @escaping VoiceHostSleeping,
        cleanupTimeout: Duration = .seconds(1)
    ) {
        guard let documentURL = Self.resourceURL(in: bundle) else { return nil }
        let controller = WKUserContentController()
        let handler = VoiceWeakScriptMessageHandler(generation: generation)
        controller.add(
            handler,
            contentWorld: .page,
            name: Self.handlerName
        )
        let configuration = Self.makeConfiguration(
            userContentController: controller
        )
        let mediaView = VoiceMediaWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        Self.configureSurface(mediaView)
        let operations = operationsFactory(mediaView)

        self.generation = generation
        self.documentURL = documentURL.standardizedFileURL
        self.webView = mediaView
        self.mount = mount
        self.eventHandler = eventHandler
        self.operations = operations
        self.sleep = sleep
        self.cleanupTimeout = cleanupTimeout
        permissionGate = VoiceCapturePermissionGate(
            generation: generation,
            documentURL: documentURL
        )
        scriptMessageHandler = handler
        super.init()

        handler.owner = self
        mediaView.navigationDelegate = self
        mediaView.uiDelegate = self
        mediaView.isInspectable = false
        mount.mountVoiceMediaView(mediaView)
        currentNavigation = mediaView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )
    }

    isolated deinit {
        localStopTask?.cancel()
        closeTask?.cancel()
        disposeTask?.cancel()
        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        localReleaseAttempt?.contentProcessReleased()
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
        eventHandler = nil
    }

    static func makeConfiguration(
        userContentController: WKUserContentController
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContentController
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isTextInteractionEnabled = false
        configuration.preferences.isElementFullscreenEnabled = false
        userContentController.addUserScript(
            WKUserScript(
                source: displayCaptureGuardSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            )
        )
        return configuration
    }

    static func resourceURL(in bundle: Bundle) -> URL? {
        guard
            let resourceRoot = bundle.resourceURL?.standardizedFileURL,
            resourceRoot.isFileURL
        else { return nil }
        let directory = resourceRoot
            .appendingPathComponent("Voice", isDirectory: true)
            .standardizedFileURL
        guard isDirectoryWithoutSymlink(directory) else { return nil }
        let names = ["voice.html", "voice-runtime.mjs", "voice-page.mjs"]
        guard
            let inventory = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: []
            ),
            inventory.count == names.count,
            Set(inventory.map(\.lastPathComponent)) == Set(names)
        else { return nil }
        for name in names {
            let candidate = directory.appendingPathComponent(name).standardizedFileURL
            guard
                candidate.deletingLastPathComponent() == directory,
                isRegularFileWithoutSymlink(candidate),
                candidate.resolvingSymlinksInPath().deletingLastPathComponent()
                    == directory.resolvingSymlinksInPath()
            else { return nil }
        }
        let documentURL = directory.appendingPathComponent("voice.html").standardizedFileURL
        guard
            bundle.url(
                forResource: "voice",
                withExtension: "html",
                subdirectory: "Voice"
            )?.standardizedFileURL == documentURL
        else { return nil }
        return documentURL
    }

    func requestOffer() async throws -> String {
        try ensureMayStart()
        try await readiness.wait()
        try ensureMayStart()

        let bootstrap = VoiceJavaScriptCommand.bootstrap.invocation
        let bootstrapResult: Any?
        do {
            bootstrapResult = try await execute(bootstrap)
        } catch is CancellationError {
            throw VoiceMediaHostError.pageUnavailable
        } catch let error as VoiceMediaHostError {
            throw error
        } catch {
            throw VoiceMediaHostError.javascript(operation: "bootstrap")
        }
        guard Self.isTrue(bootstrapResult) else {
            throw VoiceMediaHostError.javascript(operation: "bootstrap")
        }
        try ensureMayStart()

        permissionGate.arm()
        startInvoked = true
        let start = VoiceJavaScriptCommand.start(generation: generation).invocation
        let result: Any?
        do {
            result = try await execute(start)
        } catch {
            permissionGate.disarm()
            if ending || destroyed || disposeRequested {
                throw VoiceMediaHostError.pageUnavailable
            }
            throw VoiceMediaHostError.javascript(operation: "start")
        }
        permissionGate.disarm()
        guard !ending, !destroyed, !disposeRequested else {
            throw VoiceMediaHostError.staleGeneration
        }
        guard
            let offer = result as? [String: Any],
            Set(offer.keys) == ["sdp"],
            let sdp = offer["sdp"] as? String,
            !sdp.isEmpty,
            sdp.utf8.count <= Self.maximumSDPBytes
        else { throw VoiceMediaHostError.invalidOffer }
        return sdp
    }

    func applyAnswer(_ sdp: String) async throws {
        guard
            !sdp.isEmpty,
            sdp.utf8.count <= Self.maximumSDPBytes
        else { throw VoiceMediaHostError.invalidAnswer }
        try ensureActive()
        let invocation = VoiceJavaScriptCommand.applyAnswer(
            generation: generation,
            sdp: sdp
        ).invocation
        do {
            _ = try await execute(invocation)
        } catch {
            if ending || destroyed || disposeRequested {
                throw VoiceMediaHostError.staleGeneration
            }
            throw VoiceMediaHostError.javascript(operation: "applyAnswer")
        }
        try ensureActive()
    }

    func setMuted(_ muted: Bool) async throws {
        try ensureActive()
        let invocation = VoiceJavaScriptCommand.setMuted(
            generation: generation,
            muted: muted
        ).invocation
        do {
            _ = try await execute(invocation)
        } catch {
            if ending || destroyed || disposeRequested {
                throw VoiceMediaHostError.staleGeneration
            }
            throw VoiceMediaHostError.javascript(operation: "setMuted")
        }
        try ensureActive()
    }

    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never> {
        if let localStopTask { return localStopTask }

        ending = true
        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        cancelPendingOperations(with: .pageUnavailable)
        let requiresScriptAcknowledgement = startInvoked && webView != nil
        let task: Task<Result<Void, VoiceMediaHostError>, Never> = Task {
            @MainActor [weak self] in
            guard let self else {
                return Result.failure(.resourceUnavailable)
            }
            return await self.performLocalRelease(
                requiresScriptAcknowledgement: requiresScriptAcknowledgement
            )
        }
        localStopTask = task
        return task
    }

    func closeTransport() -> Task<Void, Never> {
        if let closeTask { return closeTask }
        guard startInvoked, webView != nil, !destroyed else {
            closeCompleted = true
            let task = Task<Void, Never> {}
            closeTask = task
            return task
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let invocation = VoiceJavaScriptCommand.closeTransport(
                generation: self.generation
            ).invocation
            let operation = self.begin(invocation)
            let deadline = Task { @MainActor [sleep = self.sleep, cleanupTimeout = self.cleanupTimeout, weak operation] in
                try? await sleep(cleanupTimeout)
                guard !Task.isCancelled else { return }
                operation?.settle(
                    .failure(
                        VoiceMediaHostError.javascript(
                            operation: "closeTransport"
                        )
                    )
                )
            }
            _ = try? await operation.value()
            deadline.cancel()
            self.pendingOperations.removeValue(
                forKey: ObjectIdentifier(operation)
            )
            self.closeCompleted = true
            if self.disposeRequested {
                self.finishDisposal()
            }
        }
        closeTask = task
        return task
    }

    func dispose() {
        guard !disposeRequested else { return }
        disposeRequested = true
        permissionGate.disarm()
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        let close = closeTransport()
        if closeCompleted || !startInvoked || webView == nil {
            finishDisposal()
            return
        }
        disposeTask = Task { @MainActor [weak self] in
            await close.value
            self?.finishDisposal()
        }
    }

    private func performLocalRelease(
        requiresScriptAcknowledgement: Bool
    ) async -> Result<Void, VoiceMediaHostError> {
        guard !destroyed else { return .success(()) }
        let attempt = VoiceLocalReleaseAttempt(
            operations: operations,
            requiresScriptAcknowledgement: requiresScriptAcknowledgement
        )
        localReleaseAttempt = attempt

        Task { @MainActor [weak operations, weak attempt] in
            guard let operations, let attempt else { return }
            await operations.setMicrophoneCaptureState(.muted)
            await operations.setMicrophoneCaptureState(.none)
            attempt.nativeMutationFinished()
        }

        if requiresScriptAcknowledgement {
            let invocation = VoiceJavaScriptCommand.stopMedia(
                generation: generation
            ).invocation
            Task { @MainActor [weak self, weak attempt] in
                guard let self, let attempt else { return }
                do {
                    _ = try await self.execute(invocation)
                    attempt.scriptAcknowledged()
                } catch {
                    attempt.scriptFailed()
                }
            }
        } else {
            attempt.scriptAcknowledged()
        }

        let deadline = Task { @MainActor [sleep, cleanupTimeout, weak attempt] in
            try? await sleep(cleanupTimeout)
            guard !Task.isCancelled else { return }
            attempt?.deadlineReached()
        }
        let result = await attempt.value()
        deadline.cancel()
        localReleaseAttempt = nil
        if case .failure = result {
            forceDestroyWebView()
        }
        return result
    }

    private func execute(
        _ invocation: VoiceJavaScriptInvocation
    ) async throws -> Any? {
        guard !destroyed, webView != nil else {
            throw VoiceMediaHostError.pageUnavailable
        }
        let operation = begin(invocation)
        defer {
            pendingOperations.removeValue(
                forKey: ObjectIdentifier(operation)
            )
        }
        return try await operation.value()
    }

    private func begin(
        _ invocation: VoiceJavaScriptInvocation
    ) -> VoicePendingOperation {
        let operation = VoicePendingOperation()
        pendingOperations[ObjectIdentifier(operation)] = operation
        Task { @MainActor [weak operations, weak operation] in
            guard let operation else { return }
            guard let operations else {
                operation.settle(
                    .failure(VoiceMediaHostError.pageUnavailable)
                )
                return
            }
            do {
                let value = try await operations.callAsyncJavaScript(
                    invocation.body,
                    arguments: invocation.arguments,
                    in: nil,
                    contentWorld: .page
                )
                operation.settle(.success(value))
            } catch {
                operation.settle(.failure(error))
            }
        }
        return operation
    }

    private func cancelPendingOperations(with error: VoiceMediaHostError) {
        for operation in pendingOperations.values {
            operation.settle(.failure(error))
        }
        pendingOperations.removeAll()
    }

    private func ensureMayStart() throws {
        guard
            !startInvoked,
            !ending,
            !destroyed,
            !disposeRequested,
            webView != nil
        else { throw VoiceMediaHostError.staleGeneration }
    }

    private func ensureActive() throws {
        guard
            startInvoked,
            !ending,
            !destroyed,
            !disposeRequested,
            webView != nil
        else { throw VoiceMediaHostError.staleGeneration }
    }

    private func finishDisposal() {
        disposeTask?.cancel()
        disposeTask = nil
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
        eventHandler = nil
    }

    private func forceDestroyWebView() {
        guard !destroyed else { return }
        localReleaseAttempt?.contentProcessReleased()
        cancelPendingOperations(with: .pageUnavailable)
        finishWebViewTeardown()
    }

    private func finishWebViewTeardown() {
        guard let webView else {
            destroyed = true
            return
        }
        destroyed = true
        currentNavigation = nil
        navigationAuthorizationAvailable = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.handlerName,
            contentWorld: .page
        )
        scriptMessageHandler?.owner = nil
        scriptMessageHandler = nil
        for download in downloads {
            download.delegate = nil
            download.cancel(nil)
        }
        downloads.removeAll()
        mount?.unmountVoiceMediaView(webView)
        self.webView = nil
    }

    func receive(
        _ message: WKScriptMessage,
        generation callbackGeneration: UInt64
    ) {
        guard
            !ending,
            !destroyed,
            !disposeRequested,
            callbackGeneration == generation,
            message.webView === webView,
            message.name == Self.handlerName,
            message.frameInfo.isMainFrame,
            message.world === WKContentWorld.page,
            message.frameInfo.request.url?.standardizedFileURL == documentURL
        else { return }
        switch VoiceBridgeMessageDecoder.decode(
            message.body,
            currentGeneration: generation
        ) {
        case let .event(event):
            eventHandler?(event)
        case .stale, .invalid, .oversized:
            break
        }
    }

    private static func configureSurface(_ webView: WKWebView) {
        webView.underPageBackgroundColor = .clear
        webView.wantsLayer = true
        webView.layer?.backgroundColor = NSColor.clear.cgColor
        webView.layer?.isOpaque = false
        webView.setAccessibilityElement(false)
        webView.setAccessibilityChildren([])
    }

    private static func isTrue(_ value: Any?) -> Bool {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return false }
        return number.boolValue
    }

    private static func isRegularFileWithoutSymlink(_ url: URL) -> Bool {
        guard
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func isDirectoryWithoutSymlink(_ url: URL) -> Bool {
        guard
            let values = try? url.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

extension VoiceWebViewHost: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationActionPolicy
        ) -> Void
    ) {
        let isExpectedInitialDocument =
            self.webView === webView
            && navigationAuthorizationAvailable
            && navigationAction.targetFrame?.isMainFrame == true
            && navigationAction.request.url?.standardizedFileURL == documentURL
        navigationAuthorizationAvailable = false
        decisionHandler(isExpectedInitialDocument ? .allow : .cancel)
        if !isExpectedInitialDocument {
            readiness.fail(VoiceMediaHostError.pageUnavailable)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationResponsePolicy
        ) -> Void
    ) {
        let allowed =
            self.webView === webView
            && navigationResponse.isForMainFrame
            && navigationResponse.canShowMIMEType
            && navigationResponse.response.url?.standardizedFileURL
                == documentURL
        decisionHandler(allowed ? .allow : .cancel)
        if !allowed {
            readiness.fail(VoiceMediaHostError.pageUnavailable)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        guard
            self.webView === webView,
            navigation === currentNavigation,
            webView.url?.standardizedFileURL == documentURL,
            !destroyed,
            !disposeRequested
        else { return }
        readiness.succeed()
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(webView, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(webView, navigation: navigation)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (
            URLSession.AuthChallengeDisposition,
            URLCredential?
        ) -> Void
    ) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView, !destroyed else { return }
        eventHandler?(.contentProcessTerminated(generation: generation))
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        localReleaseAttempt?.contentProcessReleased()
        forceDestroyWebView()
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        cancel(download)
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        cancel(download)
    }

    private func handleNavigationFailure(
        _ webView: WKWebView,
        navigation: WKNavigation?
    ) {
        guard
            self.webView === webView,
            navigation === currentNavigation,
            !destroyed
        else { return }
        readiness.fail(VoiceMediaHostError.pageUnavailable)
        ending = true
        permissionGate.disarm()
        cancelPendingOperations(with: .pageUnavailable)
    }

    private func cancel(_ download: WKDownload) {
        downloads.insert(download)
        download.delegate = self
        download.cancel { @MainActor [weak self, weak download] _ in
            guard let self, let download else { return }
            download.delegate = nil
            self.downloads.remove(download)
        }
    }
}

extension VoiceWebViewHost: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        completionHandler(nil)
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (
            WKPermissionDecision
        ) -> Void
    ) {
        decisionHandler(
            permissionGate.consumeDecision(
                isCurrentWebView: self.webView === webView,
                isMainFrame: frame.isMainFrame,
                frameURL: frame.request.url,
                originProtocol: origin.protocol,
                captureType: type
            )
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension VoiceWebViewHost: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        completionHandler(nil)
        download.delegate = nil
        downloads.remove(download)
    }

    func download(
        _ download: WKDownload,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        decisionHandler: @escaping @MainActor @Sendable (
            WKDownload.RedirectPolicy
        ) -> Void
    ) {
        decisionHandler(.cancel)
    }

    func download(
        _ download: WKDownload,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (
            URLSession.AuthChallengeDisposition,
            URLCredential?
        ) -> Void
    ) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func download(
        _ download: WKDownload,
        didFailWithError error: any Error,
        resumeData: Data?
    ) {
        download.delegate = nil
        downloads.remove(download)
    }

    func downloadDidFinish(_ download: WKDownload) {
        download.delegate = nil
        downloads.remove(download)
    }
}

@MainActor
private final class VoiceMediaWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var acceptsFirstResponder: Bool {
        false
    }
}

@MainActor
private final class VoiceWeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: VoiceWebViewHost?
    let generation: UInt64

    init(generation: UInt64) {
        self.generation = generation
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        owner?.receive(message, generation: generation)
    }
}

@MainActor
private final class VoicePendingOperation {
    private enum Outcome: @unchecked Sendable {
        case value(Any?)
        case failure(any Error)
    }

    private var continuation: CheckedContinuation<Outcome, Never>?
    private var outcome: Outcome?

    func value() async throws -> Any? {
        if let outcome {
            return try value(from: outcome)
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.settle(.failure(CancellationError()))
            }
        }
        return try value(from: outcome)
    }

    func settle(_ result: Result<Any?, any Error>) {
        guard outcome == nil else { return }
        let outcome: Outcome
        switch result {
        case let .success(value):
            outcome = .value(value)
        case let .failure(error):
            outcome = .failure(error)
        }
        self.outcome = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    private func value(from outcome: Outcome) throws -> Any? {
        switch outcome {
        case let .value(value):
            return value
        case let .failure(error):
            throw error
        }
    }
}

@MainActor
private final class VoicePageReadiness {
    private enum State {
        case pending
        case ready
        case failed(VoiceMediaHostError)
    }

    private var state = State.pending
    private var continuations: [
        UUID: CheckedContinuation<Void, any Error>
    ] = [:]

    func wait() async throws {
        switch state {
        case .ready:
            return
        case let .failed(error):
            throw error
        case .pending:
            break
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                switch state {
                case .ready:
                    continuation.resume()
                case let .failed(error):
                    continuation.resume(throwing: error)
                case .pending:
                    continuations[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(id)
            }
        }
    }

    func succeed() {
        settle(.ready)
    }

    func fail(_ error: VoiceMediaHostError) {
        settle(.failed(error))
    }

    private func settle(_ state: State) {
        guard case .pending = self.state else { return }
        self.state = state
        let pending = continuations.values
        continuations.removeAll()
        for continuation in pending {
            switch state {
            case .ready:
                continuation.resume()
            case let .failed(error):
                continuation.resume(throwing: error)
            case .pending:
                break
            }
        }
    }

    private func cancel(_ id: UUID) {
        continuations.removeValue(forKey: id)?.resume(
            throwing: CancellationError()
        )
    }
}

@MainActor
private final class VoiceLocalReleaseAttempt {
    private weak var operations: (any VoiceWebViewOperating)?
    private let requiresScriptAcknowledgement: Bool
    private var nativeFinished = false
    private var scriptFinished = false
    private var processReleased = false
    private var result: Result<Void, VoiceMediaHostError>?
    private var continuation: CheckedContinuation<
        Result<Void, VoiceMediaHostError>,
        Never
    >?

    init(
        operations: any VoiceWebViewOperating,
        requiresScriptAcknowledgement: Bool
    ) {
        self.operations = operations
        self.requiresScriptAcknowledgement = requiresScriptAcknowledgement
    }

    func value() async -> Result<Void, VoiceMediaHostError> {
        if let result { return result }
        return await withCheckedContinuation {
            continuation = $0
            reevaluate()
        }
    }

    func nativeMutationFinished() {
        nativeFinished = true
        reevaluate()
    }

    func scriptAcknowledged() {
        scriptFinished = true
        reevaluate()
    }

    func scriptFailed() {
        scriptFinished = false
    }

    func contentProcessReleased() {
        processReleased = true
        settle(.success(()))
    }

    func deadlineReached() {
        reevaluate()
        if result == nil {
            settle(.failure(.captureDidNotRelease))
        }
    }

    private func reevaluate() {
        if processReleased {
            settle(.success(()))
            return
        }
        guard
            nativeFinished,
            operations?.microphoneCaptureState == WKMediaCaptureState.none,
            !requiresScriptAcknowledgement || scriptFinished
        else { return }
        settle(.success(()))
    }

    private func settle(_ result: Result<Void, VoiceMediaHostError>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(returning: result)
        continuation = nil
    }
}
