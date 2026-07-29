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

        let targetConfigurationLines = project.split(separator: "\n").filter {
            $0.contains(expectedSetting)
        }
        XCTAssertEqual(targetConfigurationLines.count, 2)
        XCTAssertEqual(
            Set(targetConfigurationLines.compactMap { line in
                if line.contains("/* Debug */") { return "Debug" }
                if line.contains("/* Release */") { return "Release" }
                return nil
            }),
            ["Debug", "Release"]
        )
        for line in targetConfigurationLines {
            XCTAssertTrue(line.contains(expectedSetting))
            XCTAssertTrue(line.contains("ENABLE_APP_SANDBOX = NO;"))
            XCTAssertTrue(line.contains("ENABLE_USER_SCRIPT_SANDBOXING = YES;"))
            XCTAssertFalse(line.contains("ENABLE_HARDENED_RUNTIME = YES;"))
            XCTAssertFalse(line.contains("CODE_SIGN_ENTITLEMENTS"))
        }

        XCTAssertFalse(project.contains("NSCameraUsageDescription"))
        XCTAssertFalse(project.contains("com.apple.security.device.audio-input"))
    }

    func testVoiceGeneratorDeclaresExplicitInputsAndOutput() throws {
        let project = try String(
            contentsOf: sourceRoot.appendingPathComponent(
                "DesktopPet.xcodeproj/project.pbxproj"
            ),
            encoding: .utf8
        )
        let marker = "/* Generate Voice Resources */ = {"
        let phaseStart = try XCTUnwrap(project.range(of: marker)?.lowerBound)
        let phaseEnd = try XCTUnwrap(
            project.range(
                of: "\n\t\t};",
                range: phaseStart..<project.endIndex
            )?.upperBound
        )
        let phase = String(project[phaseStart..<phaseEnd])

        let expectedInputs = [
            "$(SRCROOT)/VoiceResources/scripts/generate-voice-html.mjs",
            "$(SRCROOT)/VoiceResources/Source/voice-runtime.mjs",
            "$(SRCROOT)/VoiceResources/Source/voice-page.mjs",
        ]
        XCTAssertEqual(
            try paths(named: "inputPaths", in: phase),
            expectedInputs
        )
        XCTAssertEqual(
            try paths(named: "outputPaths", in: phase),
            ["$(TEMP_DIR)/voice.html"]
        )
        XCTAssertTrue(phase.contains("--runtime"))
        XCTAssertTrue(phase.contains("--page"))
        XCTAssertTrue(phase.contains("--output"))
        XCTAssertFalse(phase.contains("alwaysOutOfDate"))
        XCTAssertFalse(phase.contains("VoiceResources/Voice/voice-runtime.mjs"))
        XCTAssertFalse(phase.contains("VoiceResources/Voice/voice-page.mjs"))
        XCTAssertFalse(phase.contains("VoiceResources/Voice/voice.html"))
        XCTAssertTrue(project.contains("/* Copy Voice Resource */"))
        XCTAssertTrue(project.contains("dstPath = Voice;"))
        XCTAssertTrue(project.contains("path = \"$(TEMP_DIR)/voice.html\";"))
    }

    func testBuiltTestHostAppContainsGeneratedVoiceDocumentAndMicrophonePolicy() throws {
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
        let resourceNames = try Set(
            FileManager.default.contentsOfDirectory(
                at: voiceDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ).map(\.lastPathComponent)
        )
        XCTAssertEqual(resourceNames, ["voice.html"])

        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        XCTAssertTrue(html.contains("<script type=\"module\">"))
    }

    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func paths(named name: String, in phase: String) throws -> [String] {
        let start = try XCTUnwrap(phase.range(of: "\(name) = (\n")?.upperBound)
        let end = try XCTUnwrap(
            phase.range(
                of: "\n\t\t\t);",
                range: start..<phase.endIndex
            )?.lowerBound
        )
        return phase[start..<end].split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\","))
        }
    }
}
