import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterWebViewHostTests: XCTestCase {
    func testConfigurationIsEphemeralAndDisablesAmbientCapabilities() {
        let configuration = CharacterWebViewHost.makeConfiguration()

        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
    }

    func testProductionPageUsesBundleRelativeCharacterSubdirectory() {
        XCTAssertEqual(CharacterWebViewHost.resourceSubdirectory, "Character")
    }

    func testBridgeScriptsAreFixedAndCarryDataOnlyThroughArguments() throws {
        let snapshot = CharacterSnapshot(
            revision: 918_273,
            mode: .working,
            isStreaming: true,
            hasActiveTool: true,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .male,
            scale: .large,
            panelSide: .left
        )
        let event = CharacterEvent(
            sequence: 998_877,
            importance: .attention,
            kind: .requestArrived
        )
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.2, y: 0.8))

        XCTAssertEqual(
            CharacterBridgeInvocation.command(.snapshot(snapshot, initial: false)).body,
            "return await globalThis.desktopPetCharacter.setSnapshot(snapshot);"
        )
        XCTAssertEqual(
            CharacterBridgeInvocation.command(.event(event)).body,
            "return await globalThis.desktopPetCharacter.dispatchEvent(event);"
        )
        XCTAssertEqual(
            CharacterBridgeInvocation.command(.pointer(pointer)).body,
            "return await globalThis.desktopPetCharacter.setPointer(pointer);"
        )
        XCTAssertFalse(
            CharacterBridgeInvocation.command(.snapshot(snapshot, initial: false)).body
                .contains("918273")
        )
        XCTAssertFalse(
            CharacterBridgeInvocation.command(.event(event)).body.contains("998877")
        )
        XCTAssertEqual(
            CharacterBridgeInvocation.dispose.body,
            """
            return await Promise.race([
              Promise.resolve().then(() => globalThis.desktopPetCharacter?.dispose?.()),
              new Promise((resolve) => setTimeout(() => resolve(false), 500))
            ]);
            """
        )
        XCTAssertTrue(CharacterBridgeInvocation.dispose.arguments.isEmpty)
    }

    func testCallbackSourceAllowsCurrentDocumentBootstrapOnlyForReadyAndLoadFailure() {
        var source = CharacterCallbackSource(
            webViewMatches: true,
            handlerMatches: true,
            isMainFrame: true,
            isPageWorld: true,
            pageURLMatches: true,
            documentGenerationMatches: true,
            navigationMatches: true,
            hasCurrentRuntime: true
        )
        XCTAssertTrue(source.isTrusted(for: .contextLost))

        source.isMainFrame = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        source.isMainFrame = true
        source.isPageWorld = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        source.isPageWorld = true
        source.hasCurrentRuntime = false
        XCTAssertFalse(source.isTrusted(for: .contextLost))
        XCTAssertTrue(source.isTrusted(for: .ready(runtimeID: "runtime")))
        XCTAssertTrue(
            source.isTrusted(for: .loadFailed(category: .asset, diagnostic: "missing"))
        )

        source.documentGenerationMatches = false
        XCTAssertFalse(
            source.isTrusted(for: .loadFailed(category: .asset, diagnostic: "stale"))
        )
    }

    func testNavigationSourceRequiresCurrentViewGenerationAndNavigation() {
        var source = CharacterNavigationSource(
            webViewMatches: true,
            documentGenerationMatches: true,
            navigationMatches: true
        )
        XCTAssertTrue(source.isCurrent)
        source.navigationMatches = false
        XCTAssertFalse(source.isCurrent)
        source.navigationMatches = true
        source.documentGenerationMatches = false
        XCTAssertFalse(source.isCurrent)
    }

    func testWebProcessRecoveryReplacesTheWebViewInsideStableContainer() throws {
        let pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("html")
        try "<html></html>".write(to: pageURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: pageURL) }
        let host = CharacterWebViewHost(
            frame: NSRect(x: 0, y: 0, width: 120, height: 160),
            pagePolicy: CharacterPagePolicy(
                pageURL: pageURL,
                readAccessURL: pageURL.deletingLastPathComponent()
            )
        )
        let container = host.view
        let original = host.webView

        host.webViewWebContentProcessDidTerminate(original)

        XCTAssertTrue(container === host.view)
        XCTAssertFalse(original === host.webView)
        XCTAssertEqual(host.view.subviews.count, 1)
        XCTAssertTrue(host.view.subviews.first === host.webView)
        XCTAssertNil(original.navigationDelegate)
        XCTAssertNil(original.uiDelegate)
        host.dispose()
    }

    func testBridgeAcceptsOnlyLiteralBooleanTrue() {
        XCTAssertTrue(CharacterBridgeResult.isAccepted(true))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(false))
        XCTAssertFalse(CharacterBridgeResult.isAccepted("true"))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(1))
        XCTAssertFalse(CharacterBridgeResult.isAccepted(nil))
    }

    func testContextLossStaysLoadingUntilRestoredSnapshotSynchronizes() async throws {
        let fixture = try makeBridgeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        host.replaceSnapshot(snapshot(revision: 1))

        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-1"))
        let initiallyReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(initiallyReady)

        host.handleTrustedRendererMessage(.contextLost)
        let becameLoading = await waitUntil { host.status == .loading }
        XCTAssertTrue(becameLoading)

        host.handleTrustedRendererMessage(.contextRestored)
        let restoredReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(restoredReady)
    }

    func testContextLossSerializesRestoredResyncBehindInvalidatedBridge() async throws {
        let fixture = try makeBridgeFixture(snapshotControlled: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)
        host.replaceSnapshot(snapshot(revision: 1))
        host.handleTrustedRendererMessage(.ready(runtimeID: "runtime-1"))
        let firstBridgePending = await waitUntil { host.hasPendingBridgeTask }
        XCTAssertTrue(firstBridgePending)
        let firstResolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: host) == 1
        }
        XCTAssertTrue(firstResolverRegistered)
        let firstResolverCount = await snapshotResolverCount(in: host)
        XCTAssertEqual(firstResolverCount, 1)

        host.handleTrustedRendererMessage(.contextLost)

        XCTAssertTrue(host.hasPendingBridgeTask)
        host.handleTrustedRendererMessage(.contextRestored)
        XCTAssertTrue(host.hasPendingBridgeTask)
        try? await Task.sleep(for: .milliseconds(50))
        let resolverCountBeforeOldCompletion = await snapshotResolverCount(in: host)
        XCTAssertEqual(resolverCountBeforeOldCompletion, 1)

        await resolveSnapshot(at: 0, in: host)
        let restoredResolverRegistered = await waitUntil {
            await self.snapshotResolverCount(in: host) == 2
        }
        XCTAssertTrue(restoredResolverRegistered)
        let restoredResolverCount = await snapshotResolverCount(in: host)
        XCTAssertEqual(restoredResolverCount, 2)
        XCTAssertEqual(host.status, .loading)
        XCTAssertTrue(host.hasPendingBridgeTask)

        await resolveSnapshot(at: 1, in: host)
        let becameReady = await waitUntil { host.status == .ready }
        XCTAssertTrue(becameReady)
    }

    func testSamePageReloadIsDeniedAndRecoversWithFreshWebView() async throws {
        let fixture = try makeBridgeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let initialPageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(initialPageLoaded)
        let original = host.webView

        original.loadFileURL(
            fixture.pageURL,
            allowingReadAccessTo: fixture.pageURL.deletingLastPathComponent()
        )

        let replacedWebView = await waitUntil { host.webView !== original }
        XCTAssertTrue(replacedWebView)
        XCTAssertNil(original.navigationDelegate)
        let replacementPageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(replacementPageLoaded)
    }

    func testDisposeTaskCompletesWhenRendererNeverResolves() async throws {
        let fixture = try makeBridgeFixture(disposeNeverResolves: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)

        host.dispose()

        XCTAssertTrue(host.hasPendingDisposeTask)
        let completed = await waitUntil(timeoutIterations: 150) { !host.hasPendingDisposeTask }
        XCTAssertTrue(completed)
    }

    func testDisposeTaskDoesNotRetainHostWhileRendererNeverResolves() async throws {
        var fixture: (host: CharacterWebViewHost, pageURL: URL)? = try makeBridgeFixture(
            disposeNeverResolves: true
        )
        let pageURL = try XCTUnwrap(fixture?.pageURL)
        defer { try? FileManager.default.removeItem(at: pageURL) }
        var host: CharacterWebViewHost? = try XCTUnwrap(fixture?.host)
        fixture = nil
        let pageLoaded = await waitUntilPageLoaded(in: try XCTUnwrap(host))
        XCTAssertTrue(pageLoaded)
        weak let weakHost = host

        host?.dispose()
        host = nil

        let released = await waitUntil { weakHost == nil }
        XCTAssertTrue(released)
    }

    func testTerminalFallbackDetachesDocumentRejectsLateCallbacksAndRetriesFresh()
        async throws
    {
        let fixture = try makeBridgeFixture(snapshotNeverResolves: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        defer { host.dispose() }
        let delegate = CharacterWebViewHostDelegateSpy()
        host.delegate = delegate

        host.webViewWebContentProcessDidTerminate(host.webView)
        let replacementLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(replacementLoaded)
        host.replaceSnapshot(snapshot(revision: 42))
        host.handleTrustedRendererMessage(.ready(runtimeID: "replacement-runtime"))
        let bridgeBecamePending = await waitUntil { host.hasPendingBridgeTask }
        XCTAssertTrue(bridgeBecamePending)
        let failedDocument = host.webView

        host.webViewWebContentProcessDidTerminate(failedDocument)

        XCTAssertEqual(host.status, .fallback)
        XCTAssertFalse(host.hasPendingBridgeTask)
        XCTAssertTrue(host.view.subviews.isEmpty)
        XCTAssertNil(failedDocument.navigationDelegate)
        XCTAssertNil(failedDocument.uiDelegate)
        let receivedBeforeLateCallbacks = delegate.messages

        host.handleTrustedRendererMessage(.ready(runtimeID: "late-runtime"))
        host.handleTrustedRendererMessage(.contextRestored)

        XCTAssertEqual(host.status, .fallback)
        XCTAssertEqual(delegate.messages, receivedBeforeLateCallbacks)
        XCTAssertTrue(host.view.subviews.isEmpty)

        host.retry()

        XCTAssertEqual(host.status, .loading)
        XCTAssertFalse(host.webView === failedDocument)
        XCTAssertEqual(host.view.subviews.count, 1)
        XCTAssertTrue(host.view.subviews.first === host.webView)
    }

    private func makeBridgeFixture(
        disposeNeverResolves: Bool = false,
        snapshotNeverResolves: Bool = false,
        snapshotControlled: Bool = false
    ) throws -> (host: CharacterWebViewHost, pageURL: URL) {
        let disposeBody = disposeNeverResolves
            ? "return new Promise(() => {});"
            : "return true;"
        let snapshotBody: String
        if snapshotControlled {
            snapshotBody = "return new Promise((resolve) => snapshotResolvers.push(resolve));"
        } else if snapshotNeverResolves {
            snapshotBody = "return new Promise(() => {});"
        } else {
            snapshotBody = "return true;"
        }
        let html = """
        <html><body><script>
        globalThis.snapshotResolvers = [];
        globalThis.desktopPetCharacter = {
          setSnapshot: async () => { \(snapshotBody) },
          setPointer: async () => true,
          dispatchEvent: async () => true,
          dispose: async () => { \(disposeBody) }
        };
        </script></body></html>
        """
        let pageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("html")
        try html.write(to: pageURL, atomically: true, encoding: .utf8)
        return (
            CharacterWebViewHost(
                frame: NSRect(x: 0, y: 0, width: 120, height: 160),
                pagePolicy: CharacterPagePolicy(
                    pageURL: pageURL,
                    readAccessURL: pageURL.deletingLastPathComponent()
                )
            ),
            pageURL
        )
    }

    private func snapshotResolverCount(in host: CharacterWebViewHost) async -> Int? {
        let result = try? await host.webView.callAsyncJavaScript(
            "return globalThis.snapshotResolvers.length;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return (result as? NSNumber)?.intValue
    }

    private func resolveSnapshot(at index: Int, in host: CharacterWebViewHost) async {
        _ = try? await host.webView.callAsyncJavaScript(
            "globalThis.snapshotResolvers[index](true); return true;",
            arguments: ["index": index],
            in: nil,
            contentWorld: .page
        )
    }

    private func waitUntilPageLoaded(in host: CharacterWebViewHost) async -> Bool {
        await waitUntil {
            let result = try? await host.webView.callAsyncJavaScript(
                "return document.readyState === 'complete' && !!globalThis.desktopPetCharacter;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            return CharacterBridgeResult.isAccepted(result)
        }
    }

    private func waitUntil(
        timeoutIterations: Int = 100,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func snapshot(revision: UInt64) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            panelSide: nil
        )
    }
}

@MainActor
private final class CharacterWebViewHostDelegateSpy: CharacterWebViewHostDelegate {
    private(set) var messages: [CharacterRendererMessage] = []

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        messages.append(message)
    }
}
