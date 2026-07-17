import AppKit
import Foundation
import Testing
import WebKit
@testable import DesktopPet

@MainActor
struct CharacterWebViewHostTests {
    @Test
    func runtimeRootCanonicalizesPathsAndRejectsEscapes() throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let runtime = try CharacterRuntimeResource(rootURL: fixture.rootURL)

        #expect(runtime.contains(runtime.indexURL))
        #expect(runtime.contains(fixture.rootURL.appendingPathComponent("assets/runtime.js")))
        #expect(!runtime.contains(fixture.rootURL.deletingLastPathComponent().appendingPathComponent("escape.js")))
        #expect(!runtime.contains(URL(string: "https://example.com/runtime.js")!))
    }

    @Test
    func runtimeRootRejectsIndexSymlinkThatEscapesTheCanonicalRoot() throws {
        let fixture = try EscapingIndexFixture()
        defer { fixture.remove() }

        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterRuntimeResource(rootURL: fixture.rootURL)
        }
    }

    @Test
    func runtimeRootRejectsCSPThatAddsAnExternalNetworkSource() throws {
        let fixture = try RuntimeFixture(
            contentSecurityPolicy: lockedCSP.replacingOccurrences(
                of: "connect-src 'self'",
                with: "connect-src 'self' https://example.com"
            )
        )
        defer { fixture.remove() }

        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterRuntimeResource(rootURL: fixture.rootURL)
        }
    }

    @Test
    func navigationPolicyAllowsOnlyMainFrameRuntimeFiles() throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let runtime = try CharacterRuntimeResource(rootURL: fixture.rootURL)
        let policy = CharacterNavigationPolicy(runtime: runtime)

        #expect(policy.allows(url: runtime.indexURL, isMainFrame: true, isDownload: false))
        #expect(!policy.allows(url: runtime.indexURL, isMainFrame: false, isDownload: false))
        #expect(!policy.allows(url: runtime.indexURL, isMainFrame: true, isDownload: true))
        #expect(!policy.allows(url: URL(string: "https://example.com")!, isMainFrame: true, isDownload: false))
        #expect(!policy.allows(url: URL(string: "desktop-pet://open")!, isMainFrame: true, isDownload: false))
    }

    @Test
    func callbackDecoderRequiresMainFrameCanonicalSourceAndProtocolValidation() throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let runtime = try CharacterRuntimeResource(rootURL: fixture.rootURL)
        let validReady: [String: Any] = [
            "capabilities": CharacterOperation.allCases.map(\.rawValue),
            "protocolVersion": 1,
            "type": "ready",
        ]

        let callback = try CharacterCallbackDecoder.decode(
            body: validReady,
            sourceURL: runtime.indexURL,
            isMainFrame: true,
            runtime: runtime,
            allowMetrics: false
        )
        #expect(callback == .ready(.init(capabilities: CharacterOperation.allCases.map(\.rawValue))))

        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterCallbackDecoder.decode(
                body: validReady,
                sourceURL: URL(string: "https://example.com")!,
                isMainFrame: true,
                runtime: runtime,
                allowMetrics: false
            )
        }
        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterCallbackDecoder.decode(
                body: ["type": "ready"],
                sourceURL: runtime.indexURL,
                isMainFrame: true,
                runtime: runtime,
                allowMetrics: false
            )
        }
        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterCallbackDecoder.decode(
                body: validReady,
                sourceURL: runtime.indexURL,
                isMainFrame: false,
                runtime: runtime,
                allowMetrics: false
            )
        }
        #expect(throws: CharacterWebViewHostError.self) {
            try CharacterCallbackDecoder.decode(
                body: [
                    "capabilities": CharacterOperation.allCases.map(\.rawValue),
                    "padding": String(repeating: "x", count: 4 * 1024),
                    "protocolVersion": 1,
                    "type": "ready",
                ],
                sourceURL: runtime.indexURL,
                isMainFrame: true,
                runtime: runtime,
                allowMetrics: false
            )
        }
    }

    @Test
    func configurationIsEphemeralAndBridgeBodyUsesOnlyArgumentNames() async throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL, automaticallyLoad: false)

        #expect(!host.webView.configuration.websiteDataStore.isPersistent)
        #expect(WKCharacterJavaScriptCaller.functionBody.contains("operation"))
        #expect(WKCharacterJavaScriptCaller.functionBody.contains("payload"))
        #expect(!WKCharacterJavaScriptCaller.functionBody.contains("\\("))
        await host.dispose()
    }

    @Test
    func processFailureRecoversOnceThenFallsBackUntilRetry() async throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL, automaticallyLoad: false)

        let initialGeneration = host.loadGeneration
        host.rendererProcessDidFailForTesting()
        #expect(host.loadGeneration == initialGeneration + 1)
        #expect(host.state == .loading)

        host.commandCallDidFailForTesting(generation: initialGeneration)
        #expect(host.loadGeneration == initialGeneration + 1)
        #expect(host.state == .loading)

        host.rendererProcessDidFailForTesting()
        #expect(host.loadGeneration == initialGeneration + 1)
        #expect(host.state == .nativeFallback(.webContentTerminated))

        host.retry()
        #expect(host.loadGeneration == initialGeneration + 2)
        #expect(host.state == .loading)

        await host.dispose()
        #expect(host.state == .disposed)
    }

    @Test
    func contextLossUsesOneRecoveryAndIgnoresStaleCallbacks() async throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(
            runtimeRootURL: fixture.rootURL,
            automaticallyLoad: false
        )
        let initialGeneration = host.loadGeneration
        var callbackCount = 0
        host.onCallback = { _ in callbackCount += 1 }
        let contextLoss: [String: Any] = [
            "code": "context_lost",
            "message": "WebGL context lost",
            "protocolVersion": 1,
            "recoverable": true,
            "type": "error",
        ]

        host.receiveCallback(
            body: contextLoss,
            sourceURL: fixture.rootURL.appendingPathComponent("index.html"),
            isMainFrame: true,
            generation: initialGeneration
        )
        #expect(host.state == .loading)
        #expect(host.loadGeneration == initialGeneration + 1)
        #expect(callbackCount == 1)

        host.receiveCallback(
            body: validReadyCallback,
            sourceURL: fixture.rootURL.appendingPathComponent("index.html"),
            isMainFrame: true,
            generation: initialGeneration
        )
        await Task.yield()
        #expect(host.state == .loading)
        #expect(callbackCount == 1)

        host.receiveCallback(
            body: contextLoss,
            sourceURL: fixture.rootURL.appendingPathComponent("index.html"),
            isMainFrame: true,
            generation: host.loadGeneration
        )
        #expect(host.state == .nativeFallback(.webGLContextLost))
        #expect(host.webView == nil)

        let fallbackGeneration = host.loadGeneration
        host.retry()
        #expect(host.state == .loading)
        #expect(host.loadGeneration == fallbackGeneration + 1)
        await host.dispose()

        let disposedGeneration = host.loadGeneration
        host.rendererProcessDidFailForTesting()
        host.retry()
        #expect(host.state == .disposed)
        #expect(host.loadGeneration == disposedGeneration)
    }

    @Test
    func attachedSurfaceSwapsRecoveredAndRetriedWebViews() async throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL, automaticallyLoad: false)
        let surface = NSView()
        var publishedWebViews: [WKWebView?] = []

        host.onWebViewChange = { webView in
            publishedWebViews.append(webView)
            if let webView {
                surface.addSubview(webView)
            }
        }

        let initialWebView = try #require(host.webView)
        #expect(initialWebView.superview === surface)

        host.webViewWebContentProcessDidTerminate(initialWebView)
        let recoveredWebView = try #require(host.webView)
        #expect(recoveredWebView !== initialWebView)
        #expect(initialWebView.superview == nil)
        #expect(recoveredWebView.superview === surface)

        host.webViewWebContentProcessDidTerminate(recoveredWebView)
        #expect(host.state == .nativeFallback(.webContentTerminated))
        #expect(recoveredWebView.superview == nil)
        #expect(surface.subviews.isEmpty)

        host.retry()
        let retriedWebView = try #require(host.webView)
        #expect(retriedWebView !== recoveredWebView)
        #expect(retriedWebView.superview === surface)
        #expect(publishedWebViews.count == 5)
        #expect(publishedWebViews[0] === initialWebView)
        #expect(publishedWebViews[1] == nil)
        #expect(publishedWebViews[2] === recoveredWebView)
        #expect(publishedWebViews[3] == nil)
        #expect(publishedWebViews[4] === retriedWebView)

        await host.dispose()
        #expect(retriedWebView.superview == nil)
        #expect(surface.subviews.isEmpty)
        #expect(publishedWebViews.count == 6)
        #expect(publishedWebViews[5] == nil)
    }

    @Test
    func malformedCallbackMakesFallbackTerminalUntilRetry() async throws {
        let fixture = try RuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL, automaticallyLoad: false)
        let generation = host.loadGeneration

        host.receiveCallback(
            body: ["type": "ready"],
            sourceURL: fixture.rootURL.appendingPathComponent("index.html"),
            isMainFrame: true,
            generation: generation
        )
        #expect(host.state == .nativeFallback(.securityViolation))

        host.receiveCallback(
            body: validReadyCallback,
            sourceURL: fixture.rootURL.appendingPathComponent("index.html"),
            isMainFrame: true,
            generation: generation
        )
        await Task.yield()
        #expect(host.state == .nativeFallback(.securityViolation))

        host.retry()
        #expect(host.state == .loading)
        #expect(host.loadGeneration == generation + 1)
        await host.dispose()
    }

    @Test
    func hostedWebViewCompletesHandshakeFlushesTypedCommandAndBlocksNetwork() async throws {
        let fixture = try HostedRuntimeFixture()
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL)

        await host.commandBridge.configure(.init(
            avatar: .female,
            reduceMotion: true,
            maximumPixelRatio: 1
        ))
        try await waitUntil { host.state == .ready }

        let rawCommand = try await host.webView.evaluateJavaScript("globalThis.lastCommand")
        let command = try #require(rawCommand as? [String: Any])
        let payload = try #require(command["payload"] as? [String: Any])
        #expect(command["operation"] as? String == "configure")
        #expect(payload["avatar"] as? String == "female")
        #expect((payload["protocolVersion"] as? NSNumber)?.intValue == 1)

        await host.commandBridge.configure(.init(
            avatar: .male,
            reduceMotion: false,
            maximumPixelRatio: 1.25
        ))
        await host.commandBridge.setVisibility(false)
        await host.commandBridge.setVisibility(true)

        let rawCommands = try await host.webView.evaluateJavaScript("globalThis.commands")
        let commands = try #require(rawCommands as? [[String: Any]])
        #expect(commands.map { $0["operation"] as? String } == [
            "configure",
            "configure",
            "setVisibility",
            "setVisibility",
        ])
        #expect((commands[0]["payload"] as? [String: Any])?["avatar"] as? String == "female")
        #expect((commands[1]["payload"] as? [String: Any])?["avatar"] as? String == "male")
        #expect((commands[2]["payload"] as? [String: Any])?["visible"] as? Bool == false)
        #expect((commands[3]["payload"] as? [String: Any])?["visible"] as? Bool == true)

        try await waitUntil {
            (try? await host.webView.evaluateJavaScript("globalThis.networkResult") as? String)
                == "denied"
        }
        await host.dispose()
    }

    @Test
    func hostedRejectedAvatarSwitchKeepsActiveAvatarAndWebView() async throws {
        let fixture = try HostedRuntimeFixture(rejectedAvatar: .male)
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL)

        await host.commandBridge.configure(.init(
            avatar: .female,
            reduceMotion: false,
            maximumPixelRatio: 1
        ))
        try await waitUntil { host.state == .ready }
        let activeWebView = try #require(host.webView)
        let activeGeneration = host.loadGeneration

        await host.commandBridge.configure(.init(
            avatar: .male,
            reduceMotion: true,
            maximumPixelRatio: 1.25
        ))
        try await Task.sleep(for: .milliseconds(100))

        #expect(host.state == .ready)
        #expect(host.loadGeneration == activeGeneration)
        #expect(host.webView === activeWebView)
        let activeAvatar = try await activeWebView.evaluateJavaScript("globalThis.activeAvatar")
        #expect(activeAvatar as? String == "female")

        await host.commandBridge.setVisibility(false)
        let operation = try await activeWebView.evaluateJavaScript(
            "globalThis.commands.at(-1).operation"
        )
        #expect(operation as? String == "setVisibility")
        await host.dispose()
    }

    @Test
    func hostedRejectedInitialAvatarEntersFallback() async throws {
        let fixture = try HostedRuntimeFixture(rejectedAvatar: .female)
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL)

        await host.commandBridge.configure(.init(
            avatar: .female,
            reduceMotion: false,
            maximumPixelRatio: 1
        ))
        try await waitUntil {
            host.state == .nativeFallback(.rendererError("avatar_configuration_failed"))
        }

        #expect(host.webView == nil)
        await host.dispose()
    }

    @Test
    func disposeDismantlesWebViewWhenCommandNeverResolves() async throws {
        let fixture = try HostedRuntimeFixture(suspendedOperation: .setIntent)
        defer { fixture.remove() }
        let host = try CharacterWebViewHost(runtimeRootURL: fixture.rootURL)

        await host.commandBridge.configure(.init(
            avatar: .female,
            reduceMotion: false,
            maximumPixelRatio: 1
        ))
        try await waitUntil { host.state == .ready }
        let activeWebView = try #require(host.webView)

        let commandTask = Task {
            await host.commandBridge.setIntent(.init(
                base: .ready,
                mood: .curious,
                speaking: false,
                attention: .none
            ))
        }
        try await waitUntil {
            (try? await activeWebView.evaluateJavaScript(
                "globalThis.commandIsSuspended === true"
            ) as? Bool) == true
        }

        let disposeTask = Task { await host.dispose() }
        try await Task.sleep(for: .milliseconds(350))
        let didDismantle = host.webView == nil
        #expect(host.state == .disposed)
        #expect(didDismantle)

        if !didDismantle {
            _ = try? await activeWebView.evaluateJavaScript(
                "globalThis.resumeSuspendedCommand()"
            )
        }
        await disposeTask.value
        commandTask.cancel()
    }

    private var validReadyCallback: [String: Any] {
        [
            "capabilities": CharacterOperation.allCases.map(\.rawValue),
            "protocolVersion": 1,
            "type": "ready",
        ]
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !(await condition()), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await condition())
    }
}

private struct RuntimeFixture {
    let rootURL: URL

    init(
        contentSecurityPolicy: String = lockedCSP
    ) throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharacterWebViewHostTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: rootURL.appendingPathComponent("assets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <title>Test Runtime</title>
        """.write(to: rootURL.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct EscapingIndexFixture {
    let rootURL: URL
    private let containerURL: URL

    init() throws {
        containerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharacterWebViewHostEscapeTests-\(UUID().uuidString)", isDirectory: true)
        rootURL = containerURL.appendingPathComponent("CharacterRuntime", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let outsideIndex = containerURL.appendingPathComponent("outside.html")
        try """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="\(lockedCSP)">
        """.write(to: outsideIndex, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: rootURL.appendingPathComponent("index.html"),
            withDestinationURL: outsideIndex
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: containerURL)
    }
}

private struct HostedRuntimeFixture {
    let rootURL: URL

    init(
        rejectedAvatar: CharacterAvatar? = nil,
        suspendedOperation: CharacterOperation? = nil
    ) throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharacterWebViewHostedTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try """
        <!doctype html>
        <meta http-equiv="Content-Security-Policy" content="\(lockedCSP)">
        <script src="runtime.js"></script>
        """.write(to: rootURL.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let capabilities = CharacterOperation.allCases
            .map { "\"\($0.rawValue)\"" }
            .joined(separator: ",")
        let rejectedAvatarLiteral = rejectedAvatar.map { "\"\($0.rawValue)\"" } ?? "null"
        let suspendedOperationLiteral = suspendedOperation.map { "\"\($0.rawValue)\"" } ?? "null"
        try """
        globalThis.activeAvatar = null;
        globalThis.commandIsSuspended = false;
        globalThis.resumeSuspendedCommand = () => {};
        globalThis.desktopPetCharacter = Object.freeze({
          receive: async (operation, payload) => {
            if (operation === "configure" && payload.avatar === \(rejectedAvatarLiteral)) {
              window.webkit.messageHandlers.desktopPetRenderer.postMessage({
                type: "error",
                protocolVersion: 1,
                code: "avatar_configuration_failed",
                message: "avatar unusable",
                recoverable: true
              });
              throw new Error("avatar unusable");
            }
            const command = JSON.parse(JSON.stringify({ operation, payload }));
            globalThis.lastCommand = command;
            globalThis.commands.push(command);
            if (operation === "configure") {
              globalThis.activeAvatar = payload.avatar;
            }
            if (operation === \(suspendedOperationLiteral)) {
              globalThis.commandIsSuspended = true;
              await new Promise((resolve) => {
                globalThis.resumeSuspendedCommand = () => {
                  globalThis.commandIsSuspended = false;
                  resolve();
                };
              });
            }
            return { applied: true };
          }
        });
        globalThis.commands = [];
        globalThis.networkResult = "pending";
        fetch("https://example.com/")
          .then(() => { globalThis.networkResult = "allowed"; })
          .catch(() => { globalThis.networkResult = "denied"; });
        window.webkit.messageHandlers.desktopPetRenderer.postMessage({
          type: "ready",
          protocolVersion: 1,
          capabilities: [\(capabilities)]
        });
        """.write(to: rootURL.appendingPathComponent("runtime.js"), atomically: true, encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private let lockedCSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; connect-src 'self' blob: desktop-pet-asset:; object-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'; worker-src 'none'"
