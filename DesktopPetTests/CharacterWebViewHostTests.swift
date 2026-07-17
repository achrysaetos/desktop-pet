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
            "return await globalThis.desktopPetCharacter?.dispose?.();"
        )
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

    func testDisposeTaskIsCanceledWhenRendererNeverResolves() async throws {
        let fixture = try makeBridgeFixture(disposeNeverResolves: true)
        defer { try? FileManager.default.removeItem(at: fixture.pageURL) }
        let host = fixture.host
        let pageLoaded = await waitUntilPageLoaded(in: host)
        XCTAssertTrue(pageLoaded)

        host.dispose()

        XCTAssertTrue(host.hasPendingDisposeTask)
        let canceled = await waitUntil(timeoutIterations: 150) { !host.hasPendingDisposeTask }
        XCTAssertTrue(canceled)
    }

    private func makeBridgeFixture(
        disposeNeverResolves: Bool = false
    ) throws -> (host: CharacterWebViewHost, pageURL: URL) {
        let disposeBody = disposeNeverResolves
            ? "return new Promise(() => {});"
            : "return true;"
        let html = """
        <html><body><script>
        globalThis.desktopPetCharacter = {
          setSnapshot: async () => true,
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
