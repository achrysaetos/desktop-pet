import AppKit
import CoreFoundation
import WebKit
import XCTest
@testable import DesktopPet

@MainActor
final class VoiceWebViewHostTests: XCTestCase {
    private static let guardSource = """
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

    func testConfigurationIsDedicatedEphemeralAndInstallsExactDisplayGuard() {
        let controller = WKUserContentController()
        let configuration = VoiceWebViewHost.makeConfiguration(
            userContentController: controller
        )

        XCTAssertTrue(configuration.userContentController === controller)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, [])
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertFalse(configuration.preferences.isTextInteractionEnabled)
        XCTAssertFalse(configuration.preferences.isElementFullscreenEnabled)

        let script = controller.userScripts.first
        XCTAssertEqual(controller.userScripts.count, 1)
        XCTAssertEqual(script?.source, Self.guardSource)
        XCTAssertEqual(script?.injectionTime, .atDocumentStart)
        XCTAssertTrue(script?.isForMainFrameOnly == true)
    }

    func testAppDeclaresMicrophoneUsageDescription() {
        XCTAssertEqual(
            Bundle(for: VoiceWebViewHost.self).object(
                forInfoDictionaryKey: "NSMicrophoneUsageDescription"
            ) as? String,
            "Desktop Pet uses your microphone only during a Live Voice session you start."
        )
    }

    func testResourceValidationRequiresExactRegularVoiceSiblings() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }

        XCTAssertEqual(
            VoiceWebViewHost.resourceURL(in: fixture.bundle)?.standardizedFileURL,
            fixture.voiceDirectory
                .appendingPathComponent("voice.html")
                .standardizedFileURL
        )

        try FileManager.default.removeItem(
            at: fixture.voiceDirectory.appendingPathComponent("voice-page.mjs")
        )
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: fixture.bundle))
    }

    func testResourceValidationRejectsSymlinksAndNonregularResources() throws {
        let symlinkFixture = try VoiceBundleFixture()
        defer { symlinkFixture.remove() }
        let pageURL = symlinkFixture.voiceDirectory
            .appendingPathComponent("voice-page.mjs")
        let outsideURL = symlinkFixture.root.appendingPathComponent("outside.mjs")
        try FileManager.default.removeItem(at: pageURL)
        try "outside".write(to: outsideURL, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: pageURL, withDestinationURL: outsideURL)
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: symlinkFixture.bundle))

        let directoryFixture = try VoiceBundleFixture()
        defer { directoryFixture.remove() }
        let runtimeURL = directoryFixture.voiceDirectory
            .appendingPathComponent("voice-runtime.mjs")
        try FileManager.default.removeItem(at: runtimeURL)
        try FileManager.default.createDirectory(
            at: runtimeURL,
            withIntermediateDirectories: false
        )
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: directoryFixture.bundle))
    }

    func testResourceValidationRejectsExtraFilesAndDirectories() throws {
        let fileFixture = try VoiceBundleFixture()
        defer { fileFixture.remove() }
        try "unexpected".write(
            to: fileFixture.voiceDirectory.appendingPathComponent("extra.txt"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: fileFixture.bundle))

        let directoryFixture = try VoiceBundleFixture()
        defer { directoryFixture.remove() }
        try FileManager.default.createDirectory(
            at: directoryFixture.voiceDirectory
                .appendingPathComponent("Unexpected", isDirectory: true),
            withIntermediateDirectories: false
        )
        XCTAssertNil(VoiceWebViewHost.resourceURL(in: directoryFixture.bundle))
    }

    func testInvalidResourceReturnsNilBeforeMounting() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        try FileManager.default.removeItem(
            at: fixture.voiceDirectory.appendingPathComponent("voice.html")
        )
        let mount = VoiceMountSpy()

        let host = VoiceWebViewHost(
            generation: 1,
            bundle: fixture.bundle,
            mount: mount,
            eventHandler: { _ in },
            operationsFactory: { _ in VoiceOperationsFake() },
            sleep: { _ in }
        )

        XCTAssertNil(host)
        XCTAssertTrue(mount.mountedViews.isEmpty)
    }

    func testMountedMediaSurfaceIsOnePointTransparentInertAndInaccessible() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        let host = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 7,
                bundle: fixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        defer { host.dispose() }

        let view = try XCTUnwrap(mount.mountedViews.first)
        let webView = try XCTUnwrap(view as? WKWebView)
        XCTAssertEqual(mount.mountedViews.count, 1)
        XCTAssertEqual(webView.frame.size, NSSize(width: 1, height: 1))
        XCTAssertNil(webView.hitTest(NSPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(webView.isAccessibilityElement())
        XCTAssertEqual(webView.accessibilityChildren()?.count, 0)
        XCTAssertEqual(webView.underPageBackgroundColor?.alphaComponent, 0)
    }

    func testCapturePolicyGrantsOnlyExactCurrentOneShotMicrophoneContext() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let documentURL = fixture.voiceDirectory.appendingPathComponent("voice.html")
        let valid = VoiceCapturePermissionContext(
            armedGeneration: 91,
            currentGeneration: 91,
            isCurrentWebView: true,
            isMainFrame: true,
            frameURL: documentURL,
            documentURL: documentURL,
            originProtocol: "file",
            captureType: .microphone
        )

        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: valid), .grant)

        var denied = valid
        denied = replacing(denied, captureType: .camera)
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, captureType: .cameraAndMicrophone)
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, isMainFrame: false)
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, armedGeneration: 90)
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(
            valid,
            frameURL: documentURL.deletingLastPathComponent()
                .appendingPathComponent("foreign.html")
        )
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, originProtocol: "https")
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, armedGeneration: .some(nil))
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
        denied = replacing(valid, isCurrentWebView: false)
        XCTAssertEqual(VoiceCapturePermissionPolicy.decision(for: denied), .deny)
    }

    func testPermissionGateConsumesArmBeforeBothGrantAndDenial() throws {
        let fixture = try VoiceBundleFixture()
        defer { fixture.remove() }
        let documentURL = fixture.voiceDirectory.appendingPathComponent("voice.html")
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
                isMainFrame: true,
                frameURL: documentURL,
                originProtocol: "file",
                captureType: .camera
            ),
            .deny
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
    }

    func testHostMediaCaptureDelegateEnforcesOneShotAndWebViewProvenance() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        defer { bundleFixture.remove() }
        let fixture = try makeHost(bundleFixture: bundleFixture)
        defer { fixture.host.dispose() }
        let probe = try await captureWebKitProbe(at: fixture.host.documentURL)
        fixture.operations.results = [.success(true), .pending]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        let offer = Task { try? await fixture.host.requestOffer() }
        await waitUntil { fixture.operations.calls.count == 2 }

        var firstDecision: WKPermissionDecision?
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            firstDecision = $0
        }
        var repeatedDecision: WKPermissionDecision?
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            repeatedDecision = $0
        }

        XCTAssertEqual(firstDecision, .grant)
        XCTAssertEqual(repeatedDecision, .deny)
        fixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await offer.value

        let foreignFixture = try makeHost(bundleFixture: bundleFixture)
        defer { foreignFixture.host.dispose() }
        foreignFixture.operations.results = [.success(true), .pending]
        foreignFixture.host.webView(
            try XCTUnwrap(foreignFixture.host.webView),
            didFinish: foreignFixture.host.currentNavigation
        )
        let foreignOffer = Task { try? await foreignFixture.host.requestOffer() }
        await waitUntil { foreignFixture.operations.calls.count == 2 }
        var foreignDecision: WKPermissionDecision?
        foreignFixture.host.webView(
            probe.webView,
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            foreignDecision = $0
        }
        var validAfterForeignDecision: WKPermissionDecision?
        foreignFixture.host.webView(
            try XCTUnwrap(foreignFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            validAfterForeignDecision = $0
        }

        XCTAssertEqual(foreignDecision, .deny)
        XCTAssertEqual(validAfterForeignDecision, .deny)
        foreignFixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await foreignOffer.value

        let cameraFixture = try makeHost(bundleFixture: bundleFixture)
        defer { cameraFixture.host.dispose() }
        cameraFixture.operations.results = [.success(true), .pending]
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            didFinish: cameraFixture.host.currentNavigation
        )
        let cameraOffer = Task { try? await cameraFixture.host.requestOffer() }
        await waitUntil { cameraFixture.operations.calls.count == 2 }
        var cameraDecision: WKPermissionDecision?
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .camera
        ) {
            cameraDecision = $0
        }
        var validAfterCameraDecision: WKPermissionDecision?
        cameraFixture.host.webView(
            try XCTUnwrap(cameraFixture.host.webView),
            requestMediaCapturePermissionFor: probe.message.frameInfo.securityOrigin,
            initiatedByFrame: probe.message.frameInfo,
            type: .microphone
        ) {
            validAfterCameraDecision = $0
        }

        XCTAssertEqual(cameraDecision, .deny)
        XCTAssertEqual(validAfterCameraDecision, .deny)
        cameraFixture.operations.resolvePendingCalls(
            with: .success(["sdp": "v=0\r\no=offer"])
        )
        _ = await cameraOffer.value
    }

    func testBridgeDecoderAcceptsOnlyCanonicalGenerationAndDeclaredEvents() {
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
                    "state": "connected"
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

        for generation: Any in [
            42,
            "-1",
            "+1",
            "01",
            " 1",
            "18446744073709551616"
        ] {
            XCTAssertEqual(
                VoiceBridgeMessageDecoder.decode(
                    ["generation": generation, "type": "captureStarted"],
                    currentGeneration: 42
                ),
                .invalid
            )
        }
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "41", "type": "captureStarted"],
                currentGeneration: 42
            ),
            .stale
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                ["generation": "42", "type": "future"],
                currentGeneration: 42
            ),
            .invalid
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(
                [
                    "generation": "42",
                    "type": "peerState",
                    "state": "future"
                ],
                currentGeneration: 42
            ),
            .invalid
        )
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode("not a dictionary", currentGeneration: 42),
            .invalid
        )
    }

    func testBridgeDecoderBoundsAndSanitizesFailureWithoutEchoingPayload() {
        let unsafe = String(repeating: "é", count: 5_000) + "\u{0000}secret"
        let result = VoiceBridgeMessageDecoder.decode(
            [
                "generation": "9",
                "type": "failure",
                "operation": "media",
                "message": unsafe
            ],
            currentGeneration: 9
        )
        guard case let .event(.failure(_, message)) = result else {
            return XCTFail("Expected a bounded failure event")
        }
        XCTAssertLessThanOrEqual(message.utf8.count, 8 * 1024)
        XCTAssertFalse(message.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f })

        let oversized = [
            "generation": "9",
            "type": "failure",
            "operation": "media",
            "message": String(repeating: "x", count: 272 * 1024)
        ]
        XCTAssertEqual(
            VoiceBridgeMessageDecoder.decode(oversized, currentGeneration: 9),
            .oversized
        )
    }

    func testCommandsUseFixedBodiesAndArgumentDataOnly() {
        let sdp = "v=0\r\na=ice-ufrag:never-interpolate-this"
        let cases: [(VoiceJavaScriptCommand, String)] = [
            (
                .start(generation: 77),
                "return await globalThis.desktopPetVoice.start(generation)"
            ),
            (
                .applyAnswer(generation: 77, sdp: sdp),
                "return await globalThis.desktopPetVoice.applyAnswer(generation, sdp)"
            ),
            (
                .setMuted(generation: 77, muted: true),
                "return await globalThis.desktopPetVoice.setMuted(generation, muted)"
            ),
            (
                .stopMedia(generation: 77),
                "return await globalThis.desktopPetVoice.stopMedia(generation)"
            ),
            (
                .closeTransport(generation: 77),
                "return await globalThis.desktopPetVoice.closeTransport(generation)"
            )
        ]

        for (command, expectedBody) in cases {
            let invocation = command.invocation
            XCTAssertEqual(invocation.body, expectedBody)
            XCTAssertEqual(invocation.arguments["generation"] as? String, "77")
            XCTAssertFalse(invocation.body.contains(sdp))
        }
        XCTAssertEqual(
            VoiceJavaScriptCommand.applyAnswer(
                generation: 77,
                sdp: sdp
            ).invocation.arguments["sdp"] as? String,
            sdp
        )
        XCTAssertEqual(
            VoiceJavaScriptCommand.setMuted(
                generation: 77,
                muted: true
            ).invocation.arguments["muted"] as? Bool,
            true
        )
    }

    func testHostReceiveDirectlyRejectsWrongMessageProvenance() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let webView = try XCTUnwrap(fixture.host.webView)
        await waitUntilLoaded(webView, at: fixture.host.documentURL)
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(
            forName: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )

        let exactMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )
        fixture.host.receive(exactMessage, generation: 5)
        XCTAssertEqual(
            fixture.receivedEvents,
            [.captureStarted(generation: 5)]
        )

        fixture.host.receive(exactMessage, generation: 6)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let wrongNameMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: "unexpectedVoiceHandler",
            contentWorld: .page
        )
        fixture.host.receive(wrongNameMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let wrongWorldMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .defaultClient
        )
        fixture.host.receive(wrongWorldMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let foreignProbe = try await captureWebKitProbe(
            at: fixture.host.documentURL
        )
        fixture.host.receive(foreignProbe.message, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)

        let foreignPage = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-foreign-\(UUID().uuidString)")
            .appendingPathExtension("html")
        try "<html></html>".write(
            to: foreignPage,
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: foreignPage) }
        let foreignLoad = VoiceAnyLoadDelegate()
        webView.navigationDelegate = foreignLoad
        webView.loadFileURL(
            foreignPage,
            allowingReadAccessTo: foreignPage.deletingLastPathComponent()
        )
        await fulfillment(of: [foreignLoad.finished], timeout: 5)
        let wrongURLMessage = try await captureMessage(
            on: webView,
            controller: controller,
            name: VoiceWebViewHost.handlerName,
            contentWorld: .page
        )
        fixture.host.receive(wrongURLMessage, generation: 5)
        XCTAssertEqual(fixture.receivedEvents.count, 1)
    }

    func testNavigationDelegatesDirectlyEnforceInitialDocumentPolicies() async throws {
        let exactFixture = try VoiceBundleFixture(copyProductionResources: true)
        defer { exactFixture.remove() }
        let exactURL = exactFixture.voiceDirectory
            .appendingPathComponent("voice.html")
        let exactProbe = try await captureWebKitProbe(at: exactURL)
        let foreignURL = exactFixture.root.appendingPathComponent("foreign.html")
        try "<html></html>".write(
            to: foreignURL,
            atomically: true,
            encoding: .utf8
        )
        let foreignProbe = try await captureWebKitProbe(at: foreignURL)

        let exactHost = try makeHost(bundleFixture: exactFixture)
        defer { exactHost.host.dispose() }
        var firstActionPolicy: WKNavigationActionPolicy?
        exactHost.host.webView(
            try XCTUnwrap(exactHost.host.webView),
            decidePolicyFor: exactProbe.action
        ) {
            firstActionPolicy = $0
        }
        var repeatedActionPolicy: WKNavigationActionPolicy?
        exactHost.host.webView(
            try XCTUnwrap(exactHost.host.webView),
            decidePolicyFor: exactProbe.action
        ) {
            repeatedActionPolicy = $0
        }
        XCTAssertEqual(firstActionPolicy, .allow)
        XCTAssertEqual(repeatedActionPolicy, .cancel)

        let wrongActionHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongActionHost.host.dispose() }
        var wrongActionPolicy: WKNavigationActionPolicy?
        wrongActionHost.host.webView(
            try XCTUnwrap(wrongActionHost.host.webView),
            decidePolicyFor: foreignProbe.action
        ) {
            wrongActionPolicy = $0
        }
        XCTAssertEqual(wrongActionPolicy, .cancel)

        let wrongWebViewHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongWebViewHost.host.dispose() }
        var wrongWebViewActionPolicy: WKNavigationActionPolicy?
        wrongWebViewHost.host.webView(
            foreignProbe.webView,
            decidePolicyFor: exactProbe.action
        ) {
            wrongWebViewActionPolicy = $0
        }
        XCTAssertEqual(wrongWebViewActionPolicy, .cancel)

        let exactResponseHost = try makeHost(bundleFixture: exactFixture)
        defer { exactResponseHost.host.dispose() }
        var exactResponsePolicy: WKNavigationResponsePolicy?
        exactResponseHost.host.webView(
            try XCTUnwrap(exactResponseHost.host.webView),
            decidePolicyFor: exactProbe.response
        ) {
            exactResponsePolicy = $0
        }
        XCTAssertEqual(exactResponsePolicy, .allow)

        let wrongResponseHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongResponseHost.host.dispose() }
        var wrongResponsePolicy: WKNavigationResponsePolicy?
        wrongResponseHost.host.webView(
            try XCTUnwrap(wrongResponseHost.host.webView),
            decidePolicyFor: foreignProbe.response
        ) {
            wrongResponsePolicy = $0
        }
        XCTAssertEqual(wrongResponsePolicy, .cancel)

        let wrongResponseWebViewHost = try makeHost(bundleFixture: exactFixture)
        defer { wrongResponseWebViewHost.host.dispose() }
        var wrongResponseWebViewPolicy: WKNavigationResponsePolicy?
        wrongResponseWebViewHost.host.webView(
            foreignProbe.webView,
            decidePolicyFor: exactProbe.response
        ) {
            wrongResponseWebViewPolicy = $0
        }
        XCTAssertEqual(wrongResponseWebViewPolicy, .cancel)
    }

    func testUIDialogOpenPanelAndAuthenticationDelegatesFailClosedDirectly() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let probe = try await captureWebKitProbe(at: fixture.host.documentURL)
        let webView = try XCTUnwrap(fixture.host.webView)

        XCTAssertNil(
            fixture.host.webView(
                webView,
                createWebViewWith: WKWebViewConfiguration(),
                for: probe.action,
                windowFeatures: WKWindowFeatures()
            )
        )

        var openPanelURLs: [URL]?
        fixture.host.webView(
            webView,
            runOpenPanelWith: WKOpenPanelParameters(),
            initiatedByFrame: probe.message.frameInfo
        ) {
            openPanelURLs = $0
        }
        XCTAssertNil(openPanelURLs)

        var alertCompleted = false
        fixture.host.webView(
            webView,
            runJavaScriptAlertPanelWithMessage: "unexpected",
            initiatedByFrame: probe.message.frameInfo
        ) {
            alertCompleted = true
        }
        XCTAssertTrue(alertCompleted)

        var confirmResult: Bool?
        fixture.host.webView(
            webView,
            runJavaScriptConfirmPanelWithMessage: "unexpected",
            initiatedByFrame: probe.message.frameInfo
        ) {
            confirmResult = $0
        }
        XCTAssertEqual(confirmResult, false)

        var promptCompleted = false
        var promptResult: String? = "not-completed"
        fixture.host.webView(
            webView,
            runJavaScriptTextInputPanelWithPrompt: "unexpected",
            defaultText: "unsafe",
            initiatedByFrame: probe.message.frameInfo
        ) {
            promptCompleted = true
            promptResult = $0
        }
        XCTAssertTrue(promptCompleted)
        XCTAssertNil(promptResult)

        let challenge = makeAuthenticationChallenge()
        var disposition: URLSession.AuthChallengeDisposition?
        var credential: URLCredential?
        fixture.host.webView(webView, didReceive: challenge) {
            disposition = $0
            credential = $1
        }
        XCTAssertEqual(disposition, .cancelAuthenticationChallenge)
        XCTAssertNil(credential)
    }

    func testDownloadDelegatesCancelConversionsAndFailClosedDirectly() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let probe = try await captureWebKitProbe(at: fixture.host.documentURL)
        let webView = try XCTUnwrap(fixture.host.webView)

        let actionCapture = try await captureDownload(conversion: .action)
        let actionDownload = actionCapture.download
        fixture.host.webView(
            webView,
            navigationAction: probe.action,
            didBecome: actionDownload
        )
        XCTAssertTrue(actionDownload.delegate === fixture.host)
        fixture.host.download(
            actionDownload,
            didFailWithError: VoiceProbeError.failed,
            resumeData: nil
        )
        XCTAssertNil(actionDownload.delegate)

        let responseCapture = try await captureDownload(conversion: .response)
        let responseDownload = responseCapture.download
        fixture.host.webView(
            webView,
            navigationResponse: probe.response,
            didBecome: responseDownload
        )
        XCTAssertTrue(responseDownload.delegate === fixture.host)

        var destinationCompleted = false
        var destination: URL? = fixture.host.documentURL
        fixture.host.download(
            responseDownload,
            decideDestinationUsing: probe.response.response,
            suggestedFilename: "unexpected"
        ) {
            destinationCompleted = true
            destination = $0
        }
        XCTAssertTrue(destinationCompleted)
        XCTAssertNil(destination)
        XCTAssertNil(responseDownload.delegate)

        var redirectPolicy: WKDownload.RedirectPolicy?
        fixture.host.download(
            responseDownload,
            willPerformHTTPRedirection: HTTPURLResponse(
                url: fixture.host.documentURL,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": "https://invalid.example"]
            )!,
            newRequest: URLRequest(url: fixture.host.documentURL)
        ) {
            redirectPolicy = $0
        }
        XCTAssertEqual(redirectPolicy, .cancel)

        var challengeDisposition: URLSession.AuthChallengeDisposition?
        var challengeCredential: URLCredential?
        fixture.host.download(
            responseDownload,
            didReceive: makeAuthenticationChallenge()
        ) {
            challengeDisposition = $0
            challengeCredential = $1
        }
        XCTAssertEqual(
            challengeDisposition,
            .cancelAuthenticationChallenge
        )
        XCTAssertNil(challengeCredential)

        responseDownload.delegate = fixture.host
        fixture.host.downloadDidFinish(responseDownload)
        XCTAssertNil(responseDownload.delegate)
    }

    func testOfferAnswerAndMuteUseStructuredCommandsAndEnforceSDPLimits() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "v=0\r\no=offer"])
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
            fixture.operations.calls.map(\.body),
            [
                VoiceJavaScriptCommand.bootstrap.invocation.body,
                VoiceJavaScriptCommand.start(generation: 5).invocation.body,
                VoiceJavaScriptCommand.applyAnswer(
                    generation: 5,
                    sdp: ""
                ).invocation.body,
                VoiceJavaScriptCommand.setMuted(
                    generation: 5,
                    muted: true
                ).invocation.body
            ]
        )
        XCTAssertEqual(
            fixture.operations.calls[2].arguments["sdp"] as? String,
            "v=0\r\no=answer"
        )
        let callCount = fixture.operations.calls.count
        do {
            try await fixture.host.applyAnswer(
                String(repeating: "x", count: 256 * 1024 + 1)
            )
            XCTFail("Expected oversized answer rejection")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .invalidAnswer)
        }
        XCTAssertEqual(fixture.operations.calls.count, callCount)
    }

    func testOversizedOrMalformedOfferIsRejectedWithoutContentInError() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        fixture.operations.results = [
            .success(true),
            .success(["sdp": String(repeating: "s", count: 256 * 1024 + 1)])
        ]

        do {
            _ = try await fixture.host.requestOffer()
            XCTFail("Expected oversized offer rejection")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .invalidOffer)
            XCTAssertFalse(String(describing: error).contains("ssss"))
        }
    }

    func testStopStartsScriptReleaseEvenWhenNativeMutationIsHungAndTimesOut() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active
        fixture.operations.setCaptureBehavior = .pending

        let stop = fixture.host.stopLocalMedia()
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body == VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            }
        }
        XCTAssertEqual(fixture.operations.captureStateRequests.first, .muted)

        await sleeper.resumeCurrentOrNextSleep()
        assertFailure(await stop.value, equals: .captureDidNotRelease)
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)
        XCTAssertNil(fixture.host.webView)
        fixture.operations.resolveCaptureRequests()
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testRepeatedStopIsIdempotentAndSuccessfulReleaseRetainsTransport() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .success(true),
            .success(true)
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active

        let first = fixture.host.stopLocalMedia()
        let second = fixture.host.stopLocalMedia()
        assertSuccess(await first.value)
        assertSuccess(await second.value)
        XCTAssertNotNil(fixture.host.webView)
        XCTAssertTrue(fixture.mount.unmountedViews.isEmpty)
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body == VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            }.count,
            1
        )

        await fixture.host.closeTransport().value
        XCTAssertEqual(
            fixture.operations.calls.filter {
                $0.body
                    == VoiceJavaScriptCommand.closeTransport(
                        generation: 5
                    ).invocation.body
            }.count,
            1
        )
    }

    func testStopBeforePageReadySettlesOfferWithoutRuntimeAcknowledgement() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.captureState = .active

        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await Task.yield()
        let result = await fixture.host.stopLocalMedia().value

        assertSuccess(result)
        do {
            _ = try await offer.value
            XCTFail("Expected pending offer to be cancelled")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }
        XCTAssertFalse(
            fixture.operations.calls.contains {
                $0.body == VoiceJavaScriptCommand.stopMedia(generation: 5).invocation.body
            }
        )
    }

    func testStopCancelsPendingStartAndSuppressesLateCompletion() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [.success(true), .pending, .success(true)]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body == VoiceJavaScriptCommand.start(generation: 5).invocation.body
            }
        }
        fixture.operations.captureState = .active

        assertSuccess(await fixture.host.stopLocalMedia().value)
        do {
            _ = try await offer.value
            XCTFail("Expected pending start cancellation")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }
        fixture.operations.resolvePendingCalls(
            with: .success(["sdp": "late-secret-offer"])
        )
        await Task.yield()
        XCTAssertTrue(fixture.receivedEvents.isEmpty)
    }

    func testStopCancelsPendingBootstrapWithoutStartingRuntime() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [.pending]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body == VoiceJavaScriptCommand.bootstrap.invocation.body
            }
        }

        assertSuccess(await fixture.host.stopLocalMedia().value)
        do {
            _ = try await offer.value
            XCTFail("Expected pending bootstrap cancellation")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }
        fixture.operations.resolvePendingCalls(with: .success(true))
        await Task.yield()
        XCTAssertFalse(
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.start(
                        generation: 5
                    ).invocation.body
            }
        )
    }

    func testNavigationFailureSettlesPendingReadiness() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        let offer = Task { @MainActor in
            try await fixture.host.requestOffer()
        }
        await Task.yield()

        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFailProvisionalNavigation: fixture.host.currentNavigation,
            withError: URLError(.cannotOpenFile)
        )

        do {
            _ = try await offer.value
            XCTFail("Expected navigation failure")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .pageUnavailable)
        }
    }

    func testStopCancelsPendingAnswerAtHostBoundary() async throws {
        let fixture = try makeHost()
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"])
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.results = [.pending, .success(true)]
        let answer = Task { @MainActor in
            try await fixture.host.applyAnswer("answer")
        }
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.applyAnswer(
                        generation: 5,
                        sdp: ""
                    ).invocation.body
            }
        }

        assertSuccess(await fixture.host.stopLocalMedia().value)
        do {
            try await answer.value
            XCTFail("Expected pending answer cancellation")
        } catch {
            XCTAssertEqual(error as? VoiceMediaHostError, .staleGeneration)
        }
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testCloseTimeoutPermitsDisposalWhenWebKitNeverCompletes() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .success(true),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        assertSuccess(await fixture.host.stopLocalMedia().value)
        let close = fixture.host.closeTransport()
        await waitUntil {
            fixture.operations.calls.contains {
                $0.body
                    == VoiceJavaScriptCommand.closeTransport(
                        generation: 5
                    ).invocation.body
            }
        }
        fixture.host.dispose()

        await sleeper.resumeCurrentOrNextSleep()
        await close.value
        await waitUntil { fixture.host.webView == nil }
        XCTAssertEqual(fixture.mount.unmountedViews.count, 1)
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testProcessTerminationEmitsBoundedEventAndReleasesPendingStop() async throws {
        let sleeper = VoiceManualSleeper()
        let fixture = try makeHost(sleeper: sleeper)
        defer { fixture.remove() }
        fixture.operations.results = [
            .success(true),
            .success(["sdp": "offer"]),
            .pending
        ]
        fixture.host.webView(
            try XCTUnwrap(fixture.host.webView),
            didFinish: fixture.host.currentNavigation
        )
        _ = try await fixture.host.requestOffer()
        fixture.operations.captureState = .active
        fixture.operations.setCaptureBehavior = .pending
        let stop = fixture.host.stopLocalMedia()
        await waitUntil { !fixture.operations.captureStateRequests.isEmpty }

        let webView = try XCTUnwrap(fixture.host.webView)
        fixture.host.webViewWebContentProcessDidTerminate(webView)

        assertSuccess(await stop.value)
        XCTAssertTrue(
            fixture.receivedEvents.contains(
                VoiceMediaEvent.contentProcessTerminated(generation: 5)
            )
        )
        fixture.operations.resolveCaptureRequests()
        fixture.operations.resolvePendingCalls(with: .success(true))
    }

    func testDisposeUnmountsOnceClearsDelegatesAndDoesNotRetainHost() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        var host: VoiceWebViewHost? = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        let webView = try XCTUnwrap(host?.webView)
        weak var weakHost: VoiceWebViewHost?
        weakHost = host

        host?.dispose()
        host = nil
        for _ in 0..<10 where weakHost != nil {
            await Task.yield()
        }

        XCTAssertNil(weakHost)
        XCTAssertNil(webView.navigationDelegate)
        XCTAssertNil(webView.uiDelegate)
        XCTAssertEqual(mount.unmountedViews.count, 1)
        bundleFixture.remove()
    }

    func testDeinitFailClosesActiveHostWithoutExplicitDispose() async throws {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        operations.results = [
            .success(true),
            .success(["sdp": "v=0\r\no=active-offer"])
        ]
        operations.captureState = .active
        var host: VoiceWebViewHost? = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { _ in },
                operationsFactory: { _ in operations },
                sleep: { _ in }
            )
        )
        host?.webView(
            try XCTUnwrap(host?.webView),
            didFinish: host?.currentNavigation
        )
        let offer = try await host?.requestOffer()
        XCTAssertEqual(offer, "v=0\r\no=active-offer")
        let weakHost = VoiceWeakHostBox(host)
        let weakWebView = VoiceWeakWebViewBox(host?.webView)

        host = nil
        for _ in 0..<100 where weakHost.value != nil || weakWebView.value != nil {
            await Task.yield()
        }

        XCTAssertNil(weakHost.value)
        XCTAssertTrue(mount.mountedViews.isEmpty)
        XCTAssertEqual(mount.unmountedViews.count, 1)
        XCTAssertNil(
            weakWebView.value,
            "Unmounting and releasing the disposable WebView permits WebKit to stop capture."
        )
        bundleFixture.remove()
    }

    func testBuiltVoicePagePublishesAdapterAndEnforcesDisplayGuard() async throws {
        let documentURL = try XCTUnwrap(VoiceWebViewHost.resourceURL(in: .main))
        let controller = WKUserContentController()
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
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func testConcreteOperationsDoNotRetainWebViewAcrossHungJavaScript() async throws {
        var webView: WKWebView? = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: WKWebViewConfiguration()
        )
        let load = VoiceAnyLoadDelegate()
        webView?.navigationDelegate = load
        webView?.loadHTMLString("<html></html>", baseURL: nil)
        await fulfillment(of: [load.finished], timeout: 5)
        webView?.navigationDelegate = nil

        let weakWebView = VoiceWeakWebViewBox(webView)
        let operations = VoiceWebViewOperations(
            webView: try XCTUnwrap(webView)
        )
        await operations.setMicrophoneCaptureState(.none)
        let callStarted = expectation(description: "hung JavaScript began")
        let call = Task { @MainActor in
            callStarted.fulfill()
            _ = try? await operations.callAsyncJavaScript(
                "return await new Promise(() => {})",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        }
        await fulfillment(of: [callStarted], timeout: 1)
        for _ in 0..<10 {
            await Task.yield()
        }

        webView = nil
        for _ in 0..<100 where weakWebView.value != nil {
            await Task.yield()
        }

        XCTAssertNil(weakWebView.value)
        call.cancel()
    }

    private func makeHost(
        sleeper: VoiceManualSleeper? = nil,
        bundleFixture: VoiceBundleFixture? = nil
    ) throws -> VoiceHostFixture {
        let bundleFixture = try bundleFixture
            ?? VoiceBundleFixture(copyProductionResources: true)
        let mount = VoiceMountSpy()
        let operations = VoiceOperationsFake()
        var receivedEvents: [VoiceMediaEvent] = []
        let host = try XCTUnwrap(
            VoiceWebViewHost(
                generation: 5,
                bundle: bundleFixture.bundle,
                mount: mount,
                eventHandler: { receivedEvents.append($0) },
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
            operations: operations,
            events: { receivedEvents }
        )
    }

    private func captureWebKitProbe(
        at documentURL: URL
    ) async throws -> VoiceWebKitProbeFixture {
        let controller = WKUserContentController()
        let probe = VoiceWebKitProbe()
        controller.add(
            probe,
            contentWorld: .page,
            name: VoiceWebViewHost.handlerName
        )
        controller.addUserScript(
            WKUserScript(
                source: """
                webkit.messageHandlers.\(VoiceWebViewHost.handlerName)
                  .postMessage({ generation: "5", type: "captureStarted" });
                """,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: .page
            )
        )
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: configuration
        )
        webView.navigationDelegate = probe
        webView.loadFileURL(
            documentURL,
            allowingReadAccessTo: documentURL.deletingLastPathComponent()
        )
        await fulfillment(
            of: [
                probe.actionCaptured,
                probe.responseCaptured,
                probe.messageCaptured,
                probe.finished
            ],
            timeout: 5
        )
        return VoiceWebKitProbeFixture(
            webView: webView,
            action: try XCTUnwrap(probe.action),
            response: try XCTUnwrap(probe.response),
            message: try XCTUnwrap(probe.message)
        )
    }

    private func captureMessage(
        on webView: WKWebView,
        controller: WKUserContentController,
        name: String,
        contentWorld: WKContentWorld
    ) async throws -> WKScriptMessage {
        let capture = VoiceMessageCapture()
        controller.add(capture, contentWorld: contentWorld, name: name)
        defer {
            controller.removeScriptMessageHandler(
                forName: name,
                contentWorld: contentWorld
            )
        }
        let pending = Task { @MainActor in
            await capture.nextMessage()
        }
        _ = try await webView.callAsyncJavaScript(
            """
            webkit.messageHandlers.\(name).postMessage({
              generation: "5",
              type: "captureStarted"
            });
            return true;
            """,
            arguments: [:],
            in: nil,
            contentWorld: contentWorld
        )
        return await pending.value
    }

    private func captureDownload(
        conversion: VoiceDownloadConversion
    ) async throws -> VoiceDownloadProbeFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "voice-download-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false
        )
        let downloadURL = root.appendingPathComponent("probe.txt")
        try "download-probe".write(
            to: downloadURL,
            atomically: true,
            encoding: .utf8
        )
        let probe = VoiceDownloadCaptureProbe(conversion: conversion)
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1, height: 1),
            configuration: WKWebViewConfiguration()
        )
        webView.navigationDelegate = probe
        webView.loadFileURL(downloadURL, allowingReadAccessTo: root)
        await fulfillment(of: [probe.downloadCaptured], timeout: 5)
        return VoiceDownloadProbeFixture(
            webView: webView,
            probe: probe,
            download: try XCTUnwrap(probe.download),
            root: root
        )
    }

    private func waitUntilLoaded(_ webView: WKWebView, at url: URL) async {
        for _ in 0..<500 {
            if
                !webView.isLoading,
                webView.url?.standardizedFileURL == url.standardizedFileURL
            {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("WebView did not finish the expected local document load")
    }

    private func makeAuthenticationChallenge() -> URLAuthenticationChallenge {
        URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(
                host: "invalid.example",
                port: 443,
                protocol: "https",
                realm: nil,
                authenticationMethod: NSURLAuthenticationMethodDefault
            ),
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: VoiceAuthenticationChallengeSender()
        )
    }

    private func replacing(
        _ context: VoiceCapturePermissionContext,
        armedGeneration: UInt64?? = nil,
        isCurrentWebView: Bool? = nil,
        isMainFrame: Bool? = nil,
        frameURL: URL?? = nil,
        originProtocol: String? = nil,
        captureType: WKMediaCaptureType? = nil
    ) -> VoiceCapturePermissionContext {
        VoiceCapturePermissionContext(
            armedGeneration: armedGeneration ?? context.armedGeneration,
            currentGeneration: context.currentGeneration,
            isCurrentWebView: isCurrentWebView ?? context.isCurrentWebView,
            isMainFrame: isMainFrame ?? context.isMainFrame,
            frameURL: frameURL ?? context.frameURL,
            documentURL: context.documentURL,
            originProtocol: originProtocol ?? context.originProtocol,
            captureType: captureType ?? context.captureType
        )
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Condition did not become true")
    }

    private func assertSuccess(
        _ result: Result<Void, VoiceMediaHostError>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case .failure(let error) = result {
            XCTFail("Expected success, received \(error)", file: file, line: line)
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
    var setCaptureBehavior: CaptureBehavior = .immediate
    private(set) var calls: [Call] = []
    private(set) var captureStateRequests: [WKMediaCaptureState] = []
    private var callContinuations: [
        CheckedContinuation<PendingOutcome, Never>
    ] = []
    private var captureContinuations: [CheckedContinuation<Void, Never>] = []

    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
        captureStateRequests.append(state)
        if setCaptureBehavior == .pending {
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

    func resolvePendingCalls(with result: Result<Any?, any Error>) {
        let outcome: PendingOutcome
        switch result {
        case let .success(value):
            outcome = .value(value)
        case let .failure(error):
            outcome = .failure(error)
        }
        let continuations = callContinuations
        callContinuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: outcome)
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
        guard let index = requests.firstIndex(where: { $0.id == id }) else {
            return
        }
        requests.remove(at: index).continuation.resume(
            throwing: CancellationError()
        )
    }
}

@MainActor
private final class VoiceLoadDelegate: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "exact voice page loaded")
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
private final class VoiceAnyLoadDelegate: NSObject, WKNavigationDelegate {
    let finished = XCTestExpectation(description: "page loaded")

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        finished.fulfill()
    }
}

@MainActor
private final class VoiceWebKitProbe: NSObject, WKNavigationDelegate,
    WKScriptMessageHandler
{
    let actionCaptured = XCTestExpectation(description: "navigation action captured")
    let responseCaptured = XCTestExpectation(description: "navigation response captured")
    let messageCaptured = XCTestExpectation(description: "script message captured")
    let finished = XCTestExpectation(description: "probe document loaded")
    private(set) var action: WKNavigationAction?
    private(set) var response: WKNavigationResponse?
    private(set) var message: WKScriptMessage?

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationActionPolicy
        ) -> Void
    ) {
        if action == nil {
            action = navigationAction
            actionCaptured.fulfill()
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationResponsePolicy
        ) -> Void
    ) {
        if response == nil {
            response = navigationResponse
            responseCaptured.fulfill()
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        finished.fulfill()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard self.message == nil else { return }
        self.message = message
        messageCaptured.fulfill()
    }
}

@MainActor
private struct VoiceWebKitProbeFixture {
    let webView: WKWebView
    let action: WKNavigationAction
    let response: WKNavigationResponse
    let message: WKScriptMessage
}

@MainActor
private final class VoiceMessageCapture: NSObject, WKScriptMessageHandler {
    private var pendingMessage: WKScriptMessage?
    private var continuation: CheckedContinuation<WKScriptMessage, Never>?

    func nextMessage() async -> WKScriptMessage {
        if let pendingMessage {
            self.pendingMessage = nil
            return pendingMessage
        }
        return await withCheckedContinuation {
            continuation = $0
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: message)
        } else {
            pendingMessage = message
        }
    }
}

private enum VoiceDownloadConversion: Equatable {
    case action
    case response
}

@MainActor
private final class VoiceDownloadCaptureProbe: NSObject, WKNavigationDelegate {
    let downloadCaptured = XCTestExpectation(description: "download captured")
    private let conversion: VoiceDownloadConversion
    private(set) var download: WKDownload?

    init(conversion: VoiceDownloadConversion) {
        self.conversion = conversion
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationActionPolicy
        ) -> Void
    ) {
        decisionHandler(conversion == .action ? .download : .allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (
            WKNavigationResponsePolicy
        ) -> Void
    ) {
        decisionHandler(conversion == .response ? .download : .allow)
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        capture(download)
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        capture(download)
    }

    private func capture(_ download: WKDownload) {
        guard self.download == nil else { return }
        self.download = download
        downloadCaptured.fulfill()
    }
}

@MainActor
private final class VoiceDownloadProbeFixture {
    let webView: WKWebView
    let probe: VoiceDownloadCaptureProbe
    let download: WKDownload
    let root: URL

    init(
        webView: WKWebView,
        probe: VoiceDownloadCaptureProbe,
        download: WKDownload,
        root: URL
    ) {
        self.webView = webView
        self.probe = probe
        self.download = download
        self.root = root
    }

    isolated deinit {
        webView.stopLoading()
        webView.navigationDelegate = nil
        download.delegate = nil
        try? FileManager.default.removeItem(at: root)
    }
}

private enum VoiceProbeError: Error {
    case failed
}

private final class VoiceAuthenticationChallengeSender: NSObject,
    URLAuthenticationChallengeSender
{
    func use(
        _ credential: URLCredential,
        for challenge: URLAuthenticationChallenge
    ) {}

    func continueWithoutCredential(
        for challenge: URLAuthenticationChallenge
    ) {}

    func cancel(_ challenge: URLAuthenticationChallenge) {}

    func performDefaultHandling(
        for challenge: URLAuthenticationChallenge
    ) {}

    func rejectProtectionSpaceAndContinue(
        with challenge: URLAuthenticationChallenge
    ) {}
}

@MainActor
private final class VoiceHostFixture {
    let host: VoiceWebViewHost
    let bundleFixture: VoiceBundleFixture
    let mount: VoiceMountSpy
    let operations: VoiceOperationsFake
    private let events: () -> [VoiceMediaEvent]

    init(
        host: VoiceWebViewHost,
        bundleFixture: VoiceBundleFixture,
        mount: VoiceMountSpy,
        operations: VoiceOperationsFake,
        events: @escaping () -> [VoiceMediaEvent]
    ) {
        self.host = host
        self.bundleFixture = bundleFixture
        self.mount = mount
        self.operations = operations
        self.events = events
    }

    var receivedEvents: [VoiceMediaEvent] { events() }

    func remove() {
        host.dispose()
        bundleFixture.remove()
    }
}

private final class VoiceBundleFixture: @unchecked Sendable {
    let root: URL
    let bundle: Bundle
    let voiceDirectory: URL

    init(copyProductionResources: Bool = false) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceBundle-\(UUID().uuidString)", isDirectory: true)
        let bundleURL = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        voiceDirectory = resources.appendingPathComponent("Voice", isDirectory: true)
        try FileManager.default.createDirectory(
            at: voiceDirectory,
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.desktop-pet.voice-fixture.\(UUID().uuidString)",
            "CFBundleName": "VoiceFixture",
            "CFBundlePackageType": "BNDL"
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))

        for name in ["voice.html", "voice-page.mjs", "voice-runtime.mjs"] {
            let destination = voiceDirectory.appendingPathComponent(name)
            if
                copyProductionResources,
                let source = Bundle.main.url(
                    forResource: name.components(separatedBy: ".").dropLast()
                        .joined(separator: "."),
                    withExtension: name.components(separatedBy: ".").last,
                    subdirectory: "Voice"
                )
            {
                try FileManager.default.copyItem(at: source, to: destination)
            } else {
                try "<html></html>".write(
                    to: destination,
                    atomically: true,
                    encoding: .utf8
                )
            }
        }
        bundle = try XCTUnwrap(Bundle(url: bundleURL))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class VoiceWeakWebViewBox {
    weak var value: WKWebView?

    init(_ value: WKWebView?) {
        self.value = value
    }
}

@MainActor
private final class VoiceWeakHostBox {
    weak var value: VoiceWebViewHost?

    init(_ value: VoiceWebViewHost?) {
        self.value = value
    }
}
