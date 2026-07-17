import Foundation
import XCTest

final class CharacterBuildConfigurationTests: XCTestCase {
    private let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testXcodeBuildPhaseUsesSandboxedDeterministicCharacterBundler() throws {
        let project = try text(at: "DesktopPet.xcodeproj/project.pbxproj")

        XCTAssertTrue(project.contains("/* Bundle Character Runtime */"))
        XCTAssertTrue(project.contains("alwaysOutOfDate = 1;"))
        XCTAssertTrue(project.contains("inputFileListPaths = (\"$(SRCROOT)/Character/CharacterBuildInputs.xcfilelist\",);"))
        XCTAssertTrue(project.contains("ENABLE_USER_SCRIPT_SANDBOXING = YES"))
        XCTAssertTrue(project.contains("$SRCROOT/Character/scripts/build-for-xcode.sh"))
    }

    func testBundlerIsOfflineAndFailsWithActionableDependencyGuidance() throws {
        let script = try text(at: "Character/scripts/build-for-xcode.sh")

        XCTAssertTrue(script.contains("npm ls --offline --depth=0"))
        XCTAssertTrue(script.contains("Run: (cd Character && npm ci)"))
        XCTAssertFalse(script.contains("npm install"))
    }

    func testBundlerSeparatesDebugFixturesFromValidatedReleaseAssets() throws {
        let script = try text(at: "Character/scripts/build-for-xcode.sh")

        XCTAssertTrue(script.contains("LocalAssets"))
        XCTAssertTrue(script.contains("ProductionAssets"))
        XCTAssertTrue(script.contains("validate-assets.mjs"))
        XCTAssertTrue(script.contains("25000000"))
        XCTAssertTrue(script.contains("CharacterRuntime"))
    }

    func testBundlerRejectsDevelopmentAndPackageFiles() throws {
        let script = try text(at: "Character/scripts/build-for-xcode.sh")

        for forbidden in ["node_modules", "package.json", "package-lock.json", ".ts", ".map"] {
            XCTAssertTrue(script.contains(forbidden), "Missing packaged-file rejection for \(forbidden)")
        }
    }

    private func text(at relativePath: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
