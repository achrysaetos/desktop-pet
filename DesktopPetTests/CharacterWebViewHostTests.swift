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

    func testCallbackSourceRequiresAllTrustedBoundaries() {
        var source = CharacterCallbackSource(
            webViewMatches: true,
            handlerMatches: true,
            isMainFrame: true,
            isPageWorld: true,
            pageURLMatches: true,
            hasCurrentRuntime: true
        )
        XCTAssertTrue(source.isTrusted)

        source.isMainFrame = false
        XCTAssertFalse(source.isTrusted)
        source.isMainFrame = true
        source.isPageWorld = false
        XCTAssertFalse(source.isTrusted)
        source.isPageWorld = true
        source.hasCurrentRuntime = false
        XCTAssertFalse(source.isTrusted)
    }
}
