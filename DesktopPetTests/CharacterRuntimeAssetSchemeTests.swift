import Foundation
import XCTest
@testable import DesktopPet

final class CharacterRuntimeAssetSchemeTests: XCTestCase {
    func testResolverAllowsOnlyCanonicalFilesUnderTheRuntimeRoot() throws {
        let fixture = try AssetSchemeFixture()
        defer { fixture.remove() }
        let resolver = CharacterRuntimeAssetResolver(rootURL: fixture.rootURL)

        XCTAssertEqual(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://runtime/motions/idle.vrma")
                )
            ),
            fixture.assetURL.resolvingSymlinksInPath()
        )
        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://other/motions/idle.vrma")
                )
            )
        )
        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "https://runtime/motions/idle.vrma")
                )
            )
        )
        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://runtime/motions/idle.vrma?leak=1")
                )
            )
        )
        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://runtime/%2e%2e/outside.vrm")
                )
            )
        )
    }

    func testResolverRejectsSymlinkEscapesAndNonAssetExtensions() throws {
        let fixture = try AssetSchemeFixture()
        defer { fixture.remove() }
        let resolver = CharacterRuntimeAssetResolver(rootURL: fixture.rootURL)

        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://runtime/models/escape.vrm")
                )
            )
        )
        XCTAssertNil(
            resolver.fileURL(
                for: try XCTUnwrap(
                    URL(string: "desktop-pet-asset://runtime/index.html")
                )
            )
        )
    }
}

private struct AssetSchemeFixture {
    let containerURL: URL
    let rootURL: URL
    let assetURL: URL

    init() throws {
        containerURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharacterAssetSchemeTests-\(UUID().uuidString)")
        rootURL = containerURL.appendingPathComponent("CharacterRuntime")
        let motionsURL = rootURL.appendingPathComponent("motions")
        let modelsURL = rootURL.appendingPathComponent("models")
        try FileManager.default.createDirectory(at: motionsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: modelsURL, withIntermediateDirectories: true)
        assetURL = motionsURL.appendingPathComponent("idle.vrma")
        try Data([0x01, 0x02, 0x03]).write(to: assetURL)

        let outsideURL = containerURL.appendingPathComponent("outside.vrm")
        try Data([0x04]).write(to: outsideURL)
        try FileManager.default.createSymbolicLink(
            at: modelsURL.appendingPathComponent("escape.vrm"),
            withDestinationURL: outsideURL
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: containerURL)
    }
}
