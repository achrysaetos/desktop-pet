import Foundation
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterRuntimeHostedTests: XCTestCase {
    func testBundledRuntimeLoadsBothLocalDevelopmentAvatars() async throws {
        let runtime = try CharacterRuntimeResource.bundled()
        let femaleURL = runtime.rootURL.appendingPathComponent("models/female.vrm")
        let maleURL = runtime.rootURL.appendingPathComponent("models/male.vrm")
        guard FileManager.default.isReadableFile(atPath: femaleURL.path),
              FileManager.default.isReadableFile(atPath: maleURL.path) else {
            throw XCTSkip("Local-development avatars are not installed")
        }

        let host = CharacterWebViewHost(runtime: runtime)
        var callbacks: [CharacterCallback] = []
        host.onCallback = { callbacks.append($0) }
        defer {
            Task { @MainActor in
                await host.dispose()
            }
        }

        await host.commandBridge.configure(.init(
            avatar: .female,
            reduceMotion: false,
            maximumPixelRatio: 1
        ))
        try await waitUntil(timeout: .seconds(30)) {
            host.state == .ready || Self.isFallback(host.state)
        }
        guard host.state == .ready else {
            XCTFail("Bundled runtime failed to configure female avatar: \(callbacks)")
            await host.dispose()
            return
        }

        await host.commandBridge.configure(.init(
            avatar: .male,
            reduceMotion: true,
            maximumPixelRatio: 1
        ))
        try await Task.sleep(for: .milliseconds(100))
        guard host.state == .ready, let webView = host.webView else {
            XCTFail("Bundled runtime failed to configure male avatar: \(callbacks)")
            await host.dispose()
            return
        }
        let hasFacade = try await webView.evaluateJavaScript(
            "typeof globalThis.desktopPetCharacter?.receive === 'function'"
        )
        XCTAssertEqual(hasFacade as? Bool, true)
        XCTAssertFalse(callbacks.contains { callback in
            if case .error = callback {
                true
            } else {
                false
            }
        })

        await host.dispose()
    }

    private func waitUntil(
        timeout: Duration,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition())
    }

    private static func isFallback(_ state: CharacterWebViewState) -> Bool {
        if case .nativeFallback = state {
            true
        } else {
            false
        }
    }
}
