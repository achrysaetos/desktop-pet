import Foundation
import XCTest
@testable import DesktopPet

final class VoiceBuildConfigurationTests: XCTestCase {
    private static let microphoneUsageDescription =
        "Desktop Pet uses your microphone only during a Live Voice session you start."

    func testProjectInspectorFollowsDesktopPetTargetConfigurationList() throws {
        let project = """
		A00000000000000000000010 /* DesktopPet */ = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000031 /* Build configuration list for PBXNativeTarget "DesktopPet" */; name = DesktopPet; };
		A00000000000000000000031 /* DesktopPet configurations */ = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000042 /* Debug */, A00000000000000000000043 /* Release */, ); };
		A00000000000000000000042 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {MARKER = linked-debug; }; name = Debug; };
		A00000000000000000000043 /* Release */ = {isa = XCBuildConfiguration; buildSettings = {MARKER = linked-release; }; name = Release; };
		F00000000000000000000042 /* Detached Debug */ = {isa = XCBuildConfiguration; buildSettings = {MARKER = detached-debug; }; name = Debug; };
		F00000000000000000000043 /* Detached Release */ = {isa = XCBuildConfiguration; buildSettings = {MARKER = detached-release; }; name = Release; };
"""

        let configurations = try VoiceProjectConfigurationInspector(
            project: project
        ).desktopPetConfigurations()

        XCTAssertEqual(
            configurations.map(\.id),
            ["A00000000000000000000042", "A00000000000000000000043"]
        )
    }

    func testProjectInspectorIncludesMatchingProjectSettingsThatAffectTarget() throws {
        let project = """
		B00000000000000000000001 /* Project object */ = {isa = PBXProject; buildConfigurationList = C00000000000000000000030 /* Build configuration list for PBXProject "DesktopPet" */; };
		A00000000000000000000010 /* DesktopPet */ = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000031 /* Build configuration list for PBXNativeTarget "DesktopPet" */; name = DesktopPet; };
		C00000000000000000000030 /* Project configurations */ = {isa = XCConfigurationList; buildConfigurations = (C00000000000000000000040 /* Debug */, C00000000000000000000041 /* Release */, ); };
		C00000000000000000000040 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {ENABLE_HARDENED_RUNTIME = YES; CODE_SIGN_ENTITLEMENTS = DesktopPet.entitlements; }; name = Debug; };
		C00000000000000000000041 /* Release */ = {isa = XCBuildConfiguration; buildSettings = {INFOPLIST_KEY_NSCameraUsageDescription = Camera; POLICY_MARKER = com.apple.security.device.audio-input; }; name = Release; };
		A00000000000000000000031 /* Target configurations */ = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000042 /* Debug */, A00000000000000000000043 /* Release */, ); };
		A00000000000000000000042 /* Debug */ = {isa = XCBuildConfiguration; buildSettings = {PRODUCT_NAME = DesktopPet; }; name = Debug; };
		A00000000000000000000043 /* Release */ = {isa = XCBuildConfiguration; buildSettings = {PRODUCT_NAME = DesktopPet; }; name = Release; };
"""

        let configurations = try VoiceProjectConfigurationInspector(
            project: project
        ).desktopPetConfigurations()
        let debug = try XCTUnwrap(configurations.first { $0.name == "Debug" })
        let release = try XCTUnwrap(configurations.first { $0.name == "Release" })

        XCTAssertEqual(
            debug.effectiveBuildSetting(named: "ENABLE_HARDENED_RUNTIME"),
            "YES"
        )
        XCTAssertEqual(
            debug.effectiveBuildSetting(named: "CODE_SIGN_ENTITLEMENTS"),
            "DesktopPet.entitlements"
        )
        XCTAssertEqual(
            release.effectiveBuildSetting(
                named: "INFOPLIST_KEY_NSCameraUsageDescription"
            ),
            "Camera"
        )
        XCTAssertTrue(
            release.sourcesAffectingApp.contains {
                $0.contains("com.apple.security.device.audio-input")
            }
        )
    }

    func testModuleImportScannerRecognizesStaticSideEffectAndDynamicImports() {
        let source = """
// 🐾 non-ASCII source before imports must not shift NSRange offsets.
import runtime from "./import-from.mjs";
import "./side-effect.mjs";
const lazyRuntime = import("./dynamic.mjs");
"""

        XCTAssertEqual(
            VoiceModuleImports.dependencies(in: source),
            ["./import-from.mjs", "./side-effect.mjs", "./dynamic.mjs"]
        )
    }

    func testHTMLCSPDetectorRequiresAnActualMetaDeclaration() {
        let declaration =
            #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'">"#
        XCTAssertFalse(
            VoiceHTMLPolicy.hasCSPDeclaration(
                in: "<!-- <head>\(declaration)</head> -->"
            )
        )
        XCTAssertFalse(
            VoiceHTMLPolicy.hasCSPDeclaration(
                in: "<html><head><!-- \(declaration) -->"
                    + "<script>'\(declaration)'</script></head></html>"
            )
        )
        XCTAssertTrue(
            VoiceHTMLPolicy.hasCSPDeclaration(
                in: "<html><head>\(declaration)</head></html>"
            )
        )
    }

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

        let configurations = try VoiceProjectConfigurationInspector(
            project: project
        ).desktopPetConfigurations()
        XCTAssertEqual(configurations.map(\.name), ["Debug", "Release"])
        for configuration in configurations {
            XCTAssertTrue(configuration.source.contains(expectedSetting))
            XCTAssertEqual(
                configuration.effectiveBuildSetting(
                    named: "INFOPLIST_KEY_NSMicrophoneUsageDescription"
                ),
                Self.microphoneUsageDescription
            )
            XCTAssertEqual(
                configuration.effectiveBuildSetting(named: "ENABLE_APP_SANDBOX"),
                "NO"
            )
            XCTAssertNotEqual(
                configuration.effectiveBuildSetting(
                    named: "ENABLE_HARDENED_RUNTIME"
                ),
                "YES"
            )
            XCTAssertNil(
                configuration.effectiveBuildSetting(named: "CODE_SIGN_ENTITLEMENTS")
            )
            XCTAssertNil(
                configuration.effectiveBuildSetting(
                    named: "INFOPLIST_KEY_NSCameraUsageDescription"
                )
            )
            XCTAssertFalse(
                configuration.sourcesAffectingApp.contains {
                    $0.contains("com.apple.security.device.audio-input")
                }
            )
        }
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
                options: []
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
        XCTAssertTrue(VoiceHTMLPolicy.hasCSPDeclaration(in: html))
        let page = try String(
            contentsOf: voiceDirectory.appendingPathComponent("voice-page.mjs"),
            encoding: .utf8
        )
        let imports = VoiceModuleImports.dependencies(in: page)
        XCTAssertEqual(imports, ["./voice-runtime.mjs"])
    }

    private var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private struct VoiceInspectedBuildConfiguration {
    let id: String
    let name: String
    let source: String
    let projectSource: String?

    var sourcesAffectingApp: [String] {
        [projectSource, source].compactMap { $0 }
    }

    func effectiveBuildSetting(named setting: String) -> String? {
        if let targetValue = Self.buildSetting(named: setting, in: source) {
            return targetValue
        }
        return projectSource.flatMap {
            Self.buildSetting(named: setting, in: $0)
        }
    }

    private static func buildSetting(named setting: String, in source: String) -> String? {
        let expression = try! NSRegularExpression(
            pattern: #"(?:\{|;)\s*"#
                + NSRegularExpression.escapedPattern(for: setting)
                + #"\s*=\s*(?:\"([^\"]*)\"|([^;]*?))\s*;"#
        )
        let range = NSRange(source.startIndex..., in: source)
        guard let match = expression.firstMatch(in: source, range: range) else {
            return nil
        }
        for capture in 1..<match.numberOfRanges {
            if let captureRange = Range(match.range(at: capture), in: source) {
                return String(source[captureRange])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
}

private struct VoiceProjectConfigurationInspector {
    let project: String

    func desktopPetConfigurations() throws -> [VoiceInspectedBuildConfiguration] {
        let target = try XCTUnwrap(
            objects.values.first {
                $0.contains("isa = PBXNativeTarget;")
                    && $0.contains("name = DesktopPet;")
            },
            "DesktopPet PBXNativeTarget is missing"
        )
        let configurationListID = try capture(
            #"buildConfigurationList = ([A-Za-z0-9]{24})\b"#,
            in: target
        )
        let configurationList = try object(id: configurationListID)
        let configurationIDs = try captures(
            #"([A-Za-z0-9]{24})\s*/\*\s*(?:Debug|Release)\s*\*/"#,
            in: configurationList
        )
        let projectConfigurations = try projectConfigurationsByName()

        return try configurationIDs.map { id in
            let targetConfiguration = try configuration(id: id)
            return VoiceInspectedBuildConfiguration(
                id: targetConfiguration.id,
                name: targetConfiguration.name,
                source: targetConfiguration.source,
                projectSource: projectConfigurations[targetConfiguration.name]
            )
        }
    }

    private func configuration(id: String) throws -> VoiceInspectedBuildConfiguration {
        let source = try object(id: id)
        let name = try capture(
            #"\bname = ([A-Za-z0-9_-]+);"#,
            in: source
        )
        return VoiceInspectedBuildConfiguration(
            id: id,
            name: name,
            source: source,
            projectSource: nil
        )
    }

    private func projectConfigurationsByName() throws -> [String: String] {
        guard let projectObject = objects.values.first(where: {
            $0.contains("isa = PBXProject;")
        }) else { return [:] }
        let configurationListID = try capture(
            #"buildConfigurationList = ([A-Za-z0-9]{24})\b"#,
            in: projectObject
        )
        let configurationList = try object(id: configurationListID)
        let configurationIDs = try captures(
            #"([A-Za-z0-9]{24})\s*/\*\s*(?:Debug|Release)\s*\*/"#,
            in: configurationList
        )
        return try Dictionary(
            uniqueKeysWithValues: configurationIDs.map { id in
                let configuration = try configuration(id: id)
                return (configuration.name, configuration.source)
            }
        )
    }

    private func object(id: String) throws -> String {
        try XCTUnwrap(objects[id],
            "PBX object \(id) is missing"
        )
    }

    private var objects: [String: String] {
        let expression = try! NSRegularExpression(
            pattern: #"^\s*([A-Za-z0-9]{24})\s+/\*.*?\*/\s*=\s*\{"#
        )
        var result: [String: String] = [:]
        var currentID: String?
        var currentLines: [Substring] = []

        func finishObject() {
            guard let currentID else { return }
            result[currentID] = currentLines.joined(separator: "\n")
        }

        for line in project.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            let range = NSRange(text.startIndex..., in: text)
            if
                let match = expression.firstMatch(in: text, range: range),
                let idRange = Range(match.range(at: 1), in: text)
            {
                finishObject()
                currentID = String(text[idRange])
                currentLines = [line]
            } else if currentID != nil {
                currentLines.append(line)
            }
        }
        finishObject()
        return result
    }

    private func capture(
        _ pattern: String,
        in source: String
    ) throws -> String {
        let expression = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        let match = try XCTUnwrap(expression.firstMatch(in: source, range: range))
        let captureRange = try XCTUnwrap(Range(match.range(at: 1), in: source))
        return String(source[captureRange])
    }

    private func captures(
        _ pattern: String,
        in source: String
    ) throws -> [String] {
        let expression = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        return expression.matches(in: source, range: range).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        }
    }
}

private enum VoiceHTMLPolicy {
    static func hasCSPDeclaration(in html: String) -> Bool {
        let structuralHTML = replacingMatches(
            of: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>"#,
            in: html,
            with: ""
        )
        guard let head = firstCapture(
            #"(?is)<head\b[^>]*>(.*?)</head\s*>"#,
            in: structuralHTML
        ) else { return false }
        let expression = try! NSRegularExpression(
            pattern: #"(?is)<meta\b[^>]*>"#
        )
        let range = NSRange(head.startIndex..., in: head)
        return expression.matches(in: head, range: range).contains { match in
            guard let tagRange = Range(match.range, in: head) else {
                return false
            }
            let tag = String(head[tagRange])
            return attribute(named: "http-equiv", in: tag)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare("Content-Security-Policy") == .orderedSame
                && !(attribute(named: "content", in: tag) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func attribute(named name: String, in tag: String) -> String? {
        let expression = try! NSRegularExpression(
            pattern: #"(?is)\b"# + NSRegularExpression.escapedPattern(for: name)
                + #"\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))"#
        )
        let range = NSRange(tag.startIndex..., in: tag)
        guard let match = expression.firstMatch(in: tag, range: range) else {
            return nil
        }
        for capture in 1..<match.numberOfRanges {
            if let captureRange = Range(match.range(at: capture), in: tag) {
                return String(tag[captureRange])
            }
        }
        return nil
    }

    private static func firstCapture(_ pattern: String, in source: String) -> String? {
        let expression = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        guard
            let match = expression.firstMatch(in: source, range: range),
            let captureRange = Range(match.range(at: 1), in: source)
        else { return nil }
        return String(source[captureRange])
    }

    private static func replacingMatches(
        of pattern: String,
        in source: String,
        with replacement: String
    ) -> String {
        let expression = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        return expression.stringByReplacingMatches(
            in: source,
            range: range,
            withTemplate: replacement
        )
    }
}

private enum VoiceModuleImports {
    static func dependencies(in source: String) -> [String] {
        var matches: [(location: Int, dependency: String)] = []
        for pattern in [
            #"(?m)^\s*import\s+["']([^"'\r\n]+)["']"#,
            #"(?m)^\s*import\s+[^;]*?\s+from\s+["']([^"'\r\n]+)["']"#,
        ] {
            let expression = try! NSRegularExpression(pattern: pattern)
            let range = NSRange(source.startIndex..., in: source)
            for match in expression.matches(in: source, range: range) {
                guard let dependencyRange = Range(match.range(at: 1), in: source) else {
                    continue
                }
                matches.append((match.range.location, String(source[dependencyRange])))
            }
        }

        let dynamicExpression = try! NSRegularExpression(
            pattern: #"\bimport\s*\("#
        )
        let dynamicLiteralExpression = try! NSRegularExpression(
            pattern: #"^import\s*\(\s*["']([^"'\r\n]+)["']"#
        )
        let sourceRange = NSRange(source.startIndex..., in: source)
        for match in dynamicExpression.matches(in: source, range: sourceRange) {
            guard let matchRange = Range(match.range, in: source) else {
                continue
            }
            let suffix = String(source[matchRange.lowerBound...])
            let suffixRange = NSRange(suffix.startIndex..., in: suffix)
            let dependency: String
            if
                let literal = dynamicLiteralExpression.firstMatch(
                    in: suffix,
                    range: suffixRange
                ),
                let dependencyRange = Range(literal.range(at: 1), in: suffix)
            {
                dependency = String(suffix[dependencyRange])
            } else {
                dependency = "<non-literal-dynamic-import>"
            }
            matches.append((match.range.location, dependency))
        }

        return matches.sorted { $0.location < $1.location }.map(\.dependency)
    }
}
