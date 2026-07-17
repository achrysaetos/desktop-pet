import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterRuntimeHostedTests: XCTestCase {
    func testBundledRuntimeLoadsModelsAndRecoversLatestSnapshot() async throws {
        let host = try XCTUnwrap(
            CharacterWebViewHost(
                frame: NSRect(x: 0, y: 0, width: 240, height: 360),
                bundle: .main
            )
        )
        defer { host.dispose() }

        host.replaceSnapshot(snapshot(revision: 1, avatar: .female))

        let initiallyReady = await waitUntil {
            host.status == .ready && !host.hasPendingBridgeTask
        }
        guard initiallyReady else {
            XCTFail("The bundled female character did not become ready.")
            return
        }
        let initialRuntimeIsUsable = await runtimeIsUsable(in: host.webView)
        XCTAssertTrue(initialRuntimeIsUsable)

        let originalWebView = host.webView
        host.replaceSnapshot(snapshot(revision: 2, avatar: .male))

        let maleSnapshotApplied = await waitUntil {
            host.status == .ready && !host.hasPendingBridgeTask
        }
        XCTAssertTrue(maleSnapshotApplied)
        XCTAssertTrue(host.webView === originalWebView)

        host.webViewWebContentProcessDidTerminate(originalWebView)

        let recovered = await waitUntil {
            host.webView !== originalWebView
                && host.status == .ready
                && !host.hasPendingBridgeTask
        }
        guard recovered else {
            XCTFail("The replacement WebView did not replay the latest snapshot.")
            return
        }
        let recoveredRuntimeIsUsable = await runtimeIsUsable(in: host.webView)
        XCTAssertTrue(recoveredRuntimeIsUsable)
    }

    private func runtimeIsUsable(in webView: WKWebView) async -> Bool {
        let result = try? await webView.callAsyncJavaScript(
            """
            return typeof globalThis.desktopPetCharacter?.setSnapshot === "function"
              && document.querySelectorAll("canvas").length === 1;
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return CharacterBridgeResult.isAccepted(result)
    }

    private func waitUntil(
        timeoutIterations: Int = 1_500,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func snapshot(
        revision: UInt64,
        avatar: CharacterAvatar
    ) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: avatar,
            scale: .medium,
            panelSide: nil
        )
    }
}
