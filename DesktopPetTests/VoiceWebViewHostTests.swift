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
            Bundle.main.object(
                forInfoDictionaryKey: "NSMicrophoneUsageDescription"
            ) as? String,
            "Desktop Pet uses the microphone for live voice conversations."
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

        await sleeper.resumeAll()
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

        await sleeper.resumeAll()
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
        sleeper: VoiceManualSleeper? = nil
    ) throws -> VoiceHostFixture {
        let bundleFixture = try VoiceBundleFixture(copyProductionResources: true)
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
    private(set) var unmountedViews: [NSView] = []

    func mountVoiceMediaView(_ view: NSView) {
        mountedViews.append(view)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        unmountedViews.append(view)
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
    private var continuations: [
        CheckedContinuation<Void, any Error>
    ] = []

    func sleep(_ duration: Duration) async throws {
        try await withCheckedThrowingContinuation {
            continuations.append($0)
        }
    }

    func resumeAll() {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending {
            continuation.resume()
        }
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
