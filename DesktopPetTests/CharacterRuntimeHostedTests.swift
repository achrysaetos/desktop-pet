import Foundation
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterRuntimeHostedTests: XCTestCase {
    func testBundledRuntimeLoadsBothLocalDevelopmentAvatars() async throws {
        let runtime = try CharacterRuntimeResource.bundled()
        let host = CharacterWebViewHost(runtime: runtime)
        var appliedConfigurations: [CharacterConfiguration] = []
        var rejectedConfigurations: [CharacterConfiguration] = []
        var rendererErrors: [CharacterErrorCallback] = []
        host.commandBridge.onConfigurationApplied = {
            appliedConfigurations.append($0)
        }
        host.commandBridge.onConfigurationRejected = { configuration, _ in
            rejectedConfigurations.append(configuration)
        }
        host.onCallback = { callback in
            if case let .error(error) = callback {
                rendererErrors.append(error)
            }
        }
        defer {
            Task { @MainActor in
                await host.dispose()
            }
        }

        let femaleConfiguration = CharacterConfiguration(
            avatar: .female,
            reduceMotion: false,
            maximumPixelRatio: 1
        )
        await host.commandBridge.configure(femaleConfiguration)
        try await waitUntil(timeout: .seconds(30)) {
            appliedConfigurations.contains(femaleConfiguration)
                || rejectedConfigurations.contains(femaleConfiguration)
                || Self.isFallback(host.state)
        }
        guard appliedConfigurations.contains(femaleConfiguration),
              host.state == .ready,
              let activeWebView = host.webView else {
            XCTFail("Bundled runtime failed to configure female avatar: \(rendererErrors)")
            await host.dispose()
            return
        }
        let activeGeneration = host.loadGeneration
        let bodyOverflow = try await activeWebView.evaluateJavaScript(
            "getComputedStyle(document.body).overflow"
        )
        let scrollbarDisplay = try await activeWebView.evaluateJavaScript(
            "getComputedStyle(document.documentElement, '::-webkit-scrollbar').display"
        )
        XCTAssertEqual(bodyOverflow as? String, "hidden")
        XCTAssertEqual(scrollbarDisplay as? String, "none")

        let cornerAlpha = try await transparentCornerAlpha(of: activeWebView)
        XCTAssertLessThan(
            cornerAlpha,
            0.1,
            "The hosted character surface must composite transparently"
        )

        let maleConfiguration = CharacterConfiguration(
            avatar: .male,
            reduceMotion: false,
            maximumPixelRatio: 1
        )
        await host.commandBridge.configure(maleConfiguration)
        try await waitUntil(timeout: .seconds(30)) {
            appliedConfigurations.contains(maleConfiguration)
                || rejectedConfigurations.contains(maleConfiguration)
                || Self.isFallback(host.state)
        }
        guard appliedConfigurations.contains(maleConfiguration),
              host.state == .ready else {
            XCTFail("Bundled runtime failed to configure male avatar: \(rendererErrors)")
            await host.dispose()
            return
        }

        await host.commandBridge.react(.init(reaction: .playfulDanceArms, sequence: 1))
        await host.commandBridge.react(.init(reaction: .playfulDanceSnake, sequence: 2))
        await host.commandBridge.react(.init(reaction: .acknowledge, sequence: 3))
        await host.commandBridge.react(.init(reaction: .rejection, sequence: 4))
        await host.commandBridge.setIntent(.init(
            base: .waitingForApproval,
            mood: .concerned,
            speaking: true,
            attention: .controlsPanel
        ))
        await host.commandBridge.setIntent(.init(
            base: .ready,
            mood: .neutral,
            speaking: false,
            attention: .none
        ))

        XCTAssertEqual(host.state, .ready)
        XCTAssertEqual(host.loadGeneration, activeGeneration)
        XCTAssertTrue(host.webView === activeWebView)
        XCTAssertTrue(rendererErrors.isEmpty, "Renderer errors: \(rendererErrors)")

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

    private func transparentCornerAlpha(of webView: WKWebView) async throws -> CGFloat {
        let frame = NSRect(x: 0, y: 0, width: 240, height: 360)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        webView.frame = frame
        webView.autoresizingMask = [.width, .height]
        panel.contentView = webView
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            webView.removeFromSuperview()
        }

        try await Task.sleep(for: .milliseconds(250))
        let image = try await snapshot(of: webView)
        guard let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              bitmap.pixelsWide > 1,
              bitmap.pixelsHigh > 1 else {
            throw AppearanceError.unreadableSnapshot
        }

        let corners = [
            NSPoint(x: 0, y: 0),
            NSPoint(x: bitmap.pixelsWide - 1, y: 0),
            NSPoint(x: 0, y: bitmap.pixelsHigh - 1),
            NSPoint(x: bitmap.pixelsWide - 1, y: bitmap.pixelsHigh - 1),
        ]
        return corners
            .compactMap { bitmap.colorAt(x: Int($0.x), y: Int($0.y))?.alphaComponent }
            .max() ?? 1
    }

    private func snapshot(of webView: WKWebView) async throws -> NSImage {
        return try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(
                        throwing: error ?? AppearanceError.unreadableSnapshot
                    )
                }
            }
        }
    }

    private static func isFallback(_ state: CharacterWebViewState) -> Bool {
        if case .nativeFallback = state {
            true
        } else {
            false
        }
    }

    private enum AppearanceError: Error {
        case unreadableSnapshot
    }
}
