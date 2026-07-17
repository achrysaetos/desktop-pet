import AppKit
import Foundation
import WebKit

enum CharacterWebViewHostError: Error, Equatable {
    case missingRuntime
    case insecureRuntime
    case rejectedCallbackSource
    case malformedCallback
}

struct CharacterRuntimeResource: Equatable {
    let rootURL: URL
    let indexURL: URL

    init(rootURL: URL) throws {
        let canonicalRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: canonicalRoot.path,
            isDirectory: &isDirectory
        ), isDirectory.boolValue else {
            throw CharacterWebViewHostError.missingRuntime
        }

        let canonicalIndex = canonicalRoot
            .appendingPathComponent("index.html", isDirectory: false)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard canonicalIndex.path.hasPrefix(canonicalRoot.path + "/"),
              FileManager.default.isReadableFile(atPath: canonicalIndex.path) else {
            throw CharacterWebViewHostError.missingRuntime
        }

        let html = try String(contentsOf: canonicalIndex, encoding: .utf8)
        guard Self.contentSecurityPolicyDirectives(in: html) == Self.requiredCSPDirectives else {
            throw CharacterWebViewHostError.insecureRuntime
        }

        self.rootURL = canonicalRoot
        self.indexURL = canonicalIndex
    }

    static func bundled(in bundle: Bundle = .main) throws -> CharacterRuntimeResource {
        guard let resourceURL = bundle.resourceURL else {
            throw CharacterWebViewHostError.missingRuntime
        }
        return try CharacterRuntimeResource(
            rootURL: resourceURL.appendingPathComponent("CharacterRuntime", isDirectory: true)
        )
    }

    func contains(_ candidateURL: URL) -> Bool {
        guard candidateURL.isFileURL else { return false }
        let candidate = candidateURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = rootURL.path
        return candidate.path == rootPath || candidate.path.hasPrefix(rootPath + "/")
    }

    private static let requiredCSPDirectives: [String: [String]] = [
        "default-src": ["'none'"],
        "script-src": ["'self'"],
        "style-src": ["'self'"],
        "img-src": ["'self'", "data:", "blob:"],
        "connect-src": ["'self'", "blob:", "desktop-pet-asset:"],
        "object-src": ["'none'"],
        "base-uri": ["'none'"],
        "form-action": ["'none'"],
        "frame-src": ["'none'"],
        "worker-src": ["'none'"],
    ]

    private static func contentSecurityPolicyDirectives(
        in html: String
    ) -> [String: [String]]? {
        let lowercasedHTML = html.lowercased()
        guard let httpEquivRange = lowercasedHTML.range(
            of: "http-equiv=\"content-security-policy\""
        ),
        let tagStart = lowercasedHTML[..<httpEquivRange.lowerBound].lastIndex(of: "<"),
        let tagEnd = lowercasedHTML[httpEquivRange.upperBound...].firstIndex(of: ">") else {
            return nil
        }

        let tag = lowercasedHTML[tagStart...tagEnd]
        guard let contentStart = tag.range(of: "content=\"")?.upperBound,
              let contentEnd = tag[contentStart...].firstIndex(of: "\"") else {
            return nil
        }

        var directives: [String: [String]] = [:]
        for rawDirective in tag[contentStart..<contentEnd].split(separator: ";") {
            let tokens = rawDirective
                .split(whereSeparator: \Character.isWhitespace)
                .map(String.init)
            guard let name = tokens.first,
                  tokens.count > 1,
                  directives[name] == nil else {
                return nil
            }
            directives[name] = Array(tokens.dropFirst())
        }
        return directives
    }
}

struct CharacterNavigationPolicy {
    let runtime: CharacterRuntimeResource

    func allows(url: URL?, isMainFrame: Bool, isDownload: Bool) -> Bool {
        guard isMainFrame, !isDownload, let url else { return false }
        return runtime.contains(url)
    }
}

enum CharacterCallbackDecoder {
    static func decode(
        body: Any,
        sourceURL: URL?,
        isMainFrame: Bool,
        runtime: CharacterRuntimeResource,
        allowMetrics: Bool
    ) throws -> CharacterCallback {
        guard isMainFrame,
              let sourceURL,
              runtime.contains(sourceURL) else {
            throw CharacterWebViewHostError.rejectedCallbackSource
        }
        guard JSONSerialization.isValidJSONObject(body) else {
            throw CharacterWebViewHostError.malformedCallback
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw CharacterWebViewHostError.malformedCallback
        }

        do {
            return try CharacterProtocolV1.validateCallback(data, allowMetrics: allowMetrics)
        } catch {
            throw CharacterWebViewHostError.malformedCallback
        }
    }
}

@MainActor
final class WKCharacterJavaScriptCaller: CharacterJavaScriptCalling {
    static let functionBody = """
    const character = globalThis.desktopPetCharacter;
    if (!character || typeof character.receive !== "function") {
      throw new Error("Character runtime is unavailable");
    }
    try {
      await character.receive(operation, payload);
      return { status: "applied" };
    } catch (error) {
      if (operation !== "configure") {
        throw error;
      }
      const rawMessage = error instanceof Error ? error.message : String(error);
      return {
        status: "rejected",
        code: "avatar_configuration_failed",
        message: rawMessage.slice(0, 512)
      };
    }
    """

    weak var webView: WKWebView?
    var generation = 0

    func call(_ command: SerializedCharacterCommand) async throws {
        let callGeneration = generation
        guard let webView else {
            throw CharacterJavaScriptCallFailure(
                generation: callGeneration,
                underlying: CharacterWebViewHostError.missingRuntime
            )
        }
        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(
                Self.functionBody,
                arguments: command.arguments,
                in: nil,
                contentWorld: .page
            )
        } catch {
            throw CharacterJavaScriptCallFailure(
                generation: callGeneration,
                underlying: error
            )
        }

        if let response = result as? [String: Any],
           response["status"] as? String == "rejected",
           response["code"] as? String == "avatar_configuration_failed" {
            throw CharacterCommandRejection.avatarConfigurationFailed(
                response["message"] as? String ?? "Avatar configuration failed",
                retainedActiveAvatar: false
            )
        }
    }
}

private struct CharacterJavaScriptCallFailure: Error {
    let generation: Int
    let underlying: Error
}

enum CharacterWebViewFailure: Equatable {
    case webContentTerminated
    case webGLContextLost
    case rendererError(String)
    case commandBridgeFailed
    case loadFailed
    case securityViolation
}

enum CharacterWebViewState: Equatable {
    case loading
    case ready
    case nativeFallback(CharacterWebViewFailure)
    case disposed
}

private enum CharacterWebViewTransparency {
    static func disableBackgroundDrawing(
        in configuration: WKWebViewConfiguration
    ) -> Bool {
        // WKWebView has no public macOS API for transparent page composition.
        // Guard the WebKit SPI and fail closed to the native fallback if it changes.
        let selector = NSSelectorFromString("_setDrawsBackground:")
        guard configuration.responds(to: selector),
              let implementation = configuration.method(for: selector) else {
            return false
        }

        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let setter = unsafeBitCast(implementation, to: Setter.self)
        setter(configuration, selector, false)
        return true
    }
}

@MainActor
final class CharacterWebViewHost: NSObject {
    static let messageHandlerName = "desktopPetRenderer"
    private static let disposalGracePeriod = Duration.milliseconds(200)

    private(set) var webView: WKWebView!
    private(set) var state: CharacterWebViewState = .loading
    private(set) var loadGeneration = 0
    let commandBridge: CharacterCommandBridge

    var onStateChange: ((CharacterWebViewState) -> Void)?
    var onCallback: ((CharacterCallback) -> Void)?
    var onWebViewChange: ((WKWebView?) -> Void)? {
        didSet {
            onWebViewChange?(webView)
        }
    }

    private let runtime: CharacterRuntimeResource
    private let navigationPolicy: CharacterNavigationPolicy
    private let assetSchemeHandler: CharacterRuntimeAssetSchemeHandler
    private let caller: WKCharacterJavaScriptCaller
    private let webViewFactory: (WKWebViewConfiguration) -> WKWebView
    private let automaticallyLoad: Bool
    private var recoveryAvailable = true
    private var messageProxy: CharacterScriptMessageProxy?

    convenience init(bundle: Bundle = .main) throws {
        try self.init(runtime: CharacterRuntimeResource.bundled(in: bundle))
    }

    convenience init(
        runtimeRootURL: URL,
        automaticallyLoad: Bool = true
    ) throws {
        try self.init(
            runtime: CharacterRuntimeResource(rootURL: runtimeRootURL),
            automaticallyLoad: automaticallyLoad
        )
    }

    init(
        runtime: CharacterRuntimeResource,
        automaticallyLoad: Bool = true,
        webViewFactory: @escaping (WKWebViewConfiguration) -> WKWebView = {
            WKWebView(frame: .zero, configuration: $0)
        }
    ) {
        self.runtime = runtime
        navigationPolicy = CharacterNavigationPolicy(runtime: runtime)
        assetSchemeHandler = CharacterRuntimeAssetSchemeHandler(rootURL: runtime.rootURL)
        caller = WKCharacterJavaScriptCaller()
        commandBridge = CharacterCommandBridge(caller: caller)
        self.webViewFactory = webViewFactory
        self.automaticallyLoad = automaticallyLoad
        super.init()

        commandBridge.onFailure = { [weak self] error in
            self?.handleCommandFailure(error)
        }
        rebuildWebView()
    }

    func retry() {
        guard state != .disposed else { return }
        recoveryAvailable = true
        transition(to: .loading)
        commandBridge.markNotReady()
        rebuildWebView()
    }

    func dispose() async {
        guard state != .disposed else { return }
        transition(to: .disposed)
        let gate = CharacterDisposalGate()
        let gracefulDisposal = Task { @MainActor [commandBridge] in
            await commandBridge.dispose()
            gate.finish()
        }
        let disposalTimeout = Task { @MainActor in
            try? await Task.sleep(for: Self.disposalGracePeriod)
            guard !Task.isCancelled else { return }
            gate.finish()
        }
        await gate.wait()
        gracefulDisposal.cancel()
        disposalTimeout.cancel()
        dismantleCurrentWebView()
        caller.webView = nil
    }

    func rendererProcessDidFailForTesting() {
        handleRecoverableFailure(.webContentTerminated)
    }

    func commandCallDidFailForTesting(generation: Int) {
        handleCommandFailure(CharacterJavaScriptCallFailure(
            generation: generation,
            underlying: CharacterWebViewHostError.missingRuntime
        ))
    }

    private func rebuildWebView() {
        dismantleCurrentWebView()
        loadGeneration += 1

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            assetSchemeHandler,
            forURLScheme: CharacterRuntimeAssetResolver.scheme
        )
        guard CharacterWebViewTransparency.disableBackgroundDrawing(
            in: configuration
        ) else {
            enterFallback(.rendererError("transparent_composition_unavailable"))
            return
        }

        let proxy = CharacterScriptMessageProxy(
            target: self,
            generation: loadGeneration
        )
        configuration.userContentController.add(
            proxy,
            contentWorld: .page,
            name: Self.messageHandlerName
        )
        messageProxy = proxy

        let newWebView = webViewFactory(configuration)
        newWebView.navigationDelegate = self
        newWebView.uiDelegate = self
        newWebView.underPageBackgroundColor = .clear
        #if DEBUG
        newWebView.isInspectable = true
        #else
        newWebView.isInspectable = false
        #endif

        webView = newWebView
        caller.generation = loadGeneration
        caller.webView = newWebView
        onWebViewChange?(newWebView)
        if automaticallyLoad {
            newWebView.loadFileURL(
                runtime.indexURL,
                allowingReadAccessTo: runtime.rootURL
            )
        }
    }

    private func dismantleCurrentWebView() {
        guard let webView else { return }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.messageHandlerName,
            contentWorld: .page
        )
        webView.stopLoading()
        webView.removeFromSuperview()
        messageProxy = nil
        caller.webView = nil
        self.webView = nil
        onWebViewChange?(nil)
    }

    fileprivate func receive(_ message: WKScriptMessage, generation: Int) {
        receiveCallback(
            body: message.body,
            sourceURL: message.frameInfo.request.url,
            isMainFrame: message.frameInfo.isMainFrame,
            generation: generation
        )
    }

    func receiveCallback(
        body: Any,
        sourceURL: URL?,
        isMainFrame: Bool,
        generation: Int
    ) {
        guard generation == loadGeneration, acceptsCallbacks else { return }

        let callback: CharacterCallback
        do {
            callback = try CharacterCallbackDecoder.decode(
                body: body,
                sourceURL: sourceURL,
                isMainFrame: isMainFrame,
                runtime: runtime,
                allowMetrics: Self.allowsMetrics
            )
        } catch {
            enterFallback(.securityViolation)
            return
        }

        onCallback?(callback)
        switch callback {
        case .ready:
            Task { [weak self] in
                guard let self else { return }
                await self.completeHandshake(generation: generation)
            }
        case let .error(error):
            if Self.configurationResultErrorCodes.contains(error.code) {
                return
            }
            if error.recoverable {
                handleRecoverableFailure(
                    error.code == "context_lost"
                        ? .webGLContextLost
                        : .rendererError(error.code)
                )
            } else {
                enterFallback(.rendererError(error.code))
            }
        case .metrics:
            break
        }
    }

    private func completeHandshake(generation: Int) async {
        guard generation == loadGeneration, acceptsCallbacks else { return }
        await commandBridge.markReady()
        guard generation == loadGeneration, acceptsCallbacks else { return }
        transition(to: .ready)
    }

    private func handleRecoverableFailure(_ failure: CharacterWebViewFailure) {
        guard acceptsCallbacks else { return }
        commandBridge.markNotReady()
        if recoveryAvailable {
            recoveryAvailable = false
            transition(to: .loading)
            rebuildWebView()
        } else {
            transition(to: .nativeFallback(failure))
            dismantleCurrentWebView()
        }
    }

    private func handleCommandFailure(_ error: Error) {
        if let rejection = error as? CharacterCommandRejection,
           case let .avatarConfigurationFailed(_, retainedActiveAvatar) = rejection {
            if !retainedActiveAvatar {
                enterFallback(.rendererError("avatar_configuration_failed"))
            }
            return
        }
        if let callFailure = error as? CharacterJavaScriptCallFailure,
           callFailure.generation != loadGeneration {
            return
        }
        handleRecoverableFailure(.commandBridgeFailed)
    }

    private func enterFallback(_ failure: CharacterWebViewFailure) {
        guard acceptsCallbacks else { return }
        commandBridge.markNotReady()
        transition(to: .nativeFallback(failure))
        dismantleCurrentWebView()
    }

    private var acceptsCallbacks: Bool {
        switch state {
        case .loading, .ready:
            true
        case .nativeFallback, .disposed:
            false
        }
    }

    private func transition(to newState: CharacterWebViewState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    private static var allowsMetrics: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private static let configurationResultErrorCodes: Set<String> = [
        "avatar_configuration_failed",
        "avatar_configuration_superseded",
    ]
}

@MainActor
private final class CharacterDisposalGate {
    private var didFinish = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !didFinish else { return }
        await withCheckedContinuation { continuation in
            if didFinish {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
        }
    }

    func finish() {
        guard !didFinish else { return }
        didFinish = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class CharacterScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: CharacterWebViewHost?
    let generation: Int

    init(target: CharacterWebViewHost, generation: Int) {
        self.target = target
        self.generation = generation
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.receive(message, generation: generation)
    }
}

extension CharacterWebViewHost: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        let allowed = navigationPolicy.allows(
            url: navigationAction.request.url,
            isMainFrame: isMainFrame,
            isDownload: navigationAction.shouldPerformDownload
        )
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        guard webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        let allowed = navigationPolicy.allows(
            url: navigationResponse.response.url,
            isMainFrame: navigationResponse.isForMainFrame,
            isDownload: !navigationResponse.canShowMIMEType
        )
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        handleRecoverableFailure(.webContentTerminated)
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        guard webView === self.webView else { return }
        handleRecoverableFailure(.loadFailed)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        guard webView === self.webView else { return }
        handleRecoverableFailure(.loadFailed)
    }
}

extension CharacterWebViewHost: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }
}
