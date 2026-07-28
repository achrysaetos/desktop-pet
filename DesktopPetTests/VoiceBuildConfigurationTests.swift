import Foundation
import XCTest
@testable import DesktopPet

final class VoiceBuildConfigurationTests: XCTestCase {
    private static let microphoneUsageDescription =
        "Desktop Pet uses your microphone only during a Live Voice session you start."

    func testDesktopPetBuildConfigurationsDeclareOnlyTheExactMicrophonePolicy() throws {
        let project = try String(
            contentsOf: sourceRoot.appendingPathComponent(
                "DesktopPet.xcodeproj/project.pbxproj"
            ),
            encoding: .utf8
        )

        let expectedSetting =
            "INFOPLIST_KEY_NSMicrophoneUsageDescription = \"\(Self.microphoneUsageDescription)\";"
        XCTAssertEqual(project.components(separatedBy: expectedSetting).count - 1, 2)

        for configuration in [
            "F00000000000000000000042 /* Debug */",
            "F00000000000000000000043 /* Release */",
        ] {
            let line = try XCTUnwrap(
                project.split(separator: "\n").first {
                    $0.contains(configuration)
                }
            )
            XCTAssertTrue(line.contains(expectedSetting))
            XCTAssertTrue(line.contains("ENABLE_APP_SANDBOX = NO;"))
            XCTAssertFalse(line.contains("ENABLE_HARDENED_RUNTIME = YES;"))
            XCTAssertFalse(line.contains("CODE_SIGN_ENTITLEMENTS"))
        }

        XCTAssertFalse(project.contains("NSCameraUsageDescription"))
        XCTAssertFalse(project.contains("com.apple.security.device.audio-input"))
    }

    func testBuiltTestHostAppContainsExactFreshVoiceBundle() throws {
        let bundle = Bundle(for: VoiceWebViewHost.self)
        XCTAssertEqual(
            bundle.object(
                forInfoDictionaryKey: "NSMicrophoneUsageDescription"
            ) as? String,
            Self.microphoneUsageDescription
        )

        let htmlURL = try XCTUnwrap(
            bundle.url(
                forResource: "voice",
                withExtension: "html",
                subdirectory: "Voice"
            )
        )
        let voiceDirectory = htmlURL.deletingLastPathComponent()
        let expectedNames: Set<String> = [
            "voice.html",
            "voice-page.mjs",
            "voice-runtime.mjs",
        ]
        let resourceNames = try Set(
            FileManager.default.contentsOfDirectory(
                at: voiceDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ).map(\.lastPathComponent)
        )
        XCTAssertEqual(resourceNames, expectedNames)

        for name in expectedNames {
            let values = try voiceDirectory.appendingPathComponent(name).resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            XCTAssertEqual(values.isRegularFile, true, "\(name) must be a regular file")
            XCTAssertEqual(values.isSymbolicLink, false, "\(name) must not be a symlink")
        }

        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        let page = try String(
            contentsOf: voiceDirectory.appendingPathComponent("voice-page.mjs"),
            encoding: .utf8
        )
        let imports = page.matches(
            of: /(?m)^\s*import\s+.*?\s+from\s+["']([^"']+)["'];?\s*$/
        ).map { String($0.1) }
        XCTAssertEqual(imports, ["./voice-runtime.mjs"])
    }

    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
