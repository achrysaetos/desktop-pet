import XCTest
@testable import DesktopPet

final class CharacterProtocolTests: XCTestCase {
    func testSemanticVocabularyIsFrozen() {
        XCTAssertEqual(
            CharacterOperation.allCases.map(\.rawValue),
            ["configure", "setIntent", "react", "setAttentionTarget", "setVisibility", "dispose"]
        )
        XCTAssertEqual(CharacterAvatar.allCases.map(\.rawValue), ["female", "male"])
        XCTAssertEqual(
            CharacterBaseState.allCases.map(\.rawValue),
            [
                "offline", "connecting", "ready", "working", "speaking",
                "waitingForApproval", "waitingForInput", "error",
            ]
        )
        XCTAssertEqual(
            CharacterMood.allCases.map(\.rawValue),
            ["neutral", "curious", "focused", "pleased", "concerned", "surprised"]
        )
        XCTAssertEqual(
            CharacterReaction.allCases.map(\.rawValue),
            [
                "greeting", "acknowledge", "success", "rejection", "interruption",
                "click", "pet", "playfulDanceArms", "playfulDanceSnake",
            ]
        )
        XCTAssertEqual(
            CharacterAttentionMode.allCases.map(\.rawValue),
            ["none", "cursor", "controlsPanel", "speechBubble"]
        )
    }

    func testParsesRepresentativeTypedValues() throws {
        XCTAssertEqual(
            try CharacterProtocolV1.validateCommand(
                operation: "configure",
                payload: .object([
                    "protocolVersion": .number(1),
                    "avatar": .string("male"),
                    "reduceMotion": .bool(true),
                    "maximumPixelRatio": .number(0.75),
                ])
            ),
            .configure(
                CharacterConfiguration(
                    avatar: .male,
                    reduceMotion: true,
                    maximumPixelRatio: 0.75
                )
            )
        )
    }

    func testAcceptsAllSharedValidFixtures() throws {
        let fixtures: CharacterProtocolFixtures = try loadFixtures(named: "valid")

        for fixture in fixtures.commands {
            XCTAssertNoThrow(
                try CharacterProtocolV1.validateCommand(
                    operation: fixture.operation,
                    payload: fixture.payload
                ),
                fixture.name
            )
        }
        for fixture in fixtures.callbacks {
            let data = try JSONEncoder().encode(fixture.payload)
            XCTAssertNoThrow(
                try CharacterProtocolV1.validateCallback(
                    data,
                    allowMetrics: fixture.allowMetrics
                ),
                fixture.name
            )
        }
    }

    func testRejectsAllSharedInvalidFixtures() throws {
        let fixtures: CharacterProtocolFixtures = try loadFixtures(named: "invalid")

        for fixture in fixtures.commands {
            XCTAssertThrowsError(
                try CharacterProtocolV1.validateCommand(
                    operation: fixture.operation,
                    payload: fixture.payload
                ),
                fixture.name
            )
        }
        for fixture in fixtures.callbacks {
            let data = try JSONEncoder().encode(fixture.payload)
            XCTAssertThrowsError(
                try CharacterProtocolV1.validateCallback(
                    data,
                    allowMetrics: fixture.allowMetrics
                ),
                fixture.name
            )
        }
    }

    func testSerializationLimitsAreCheckedBeforeUnknownFields() throws {
        let oversizedCommand: JSONValue = .object([
            "protocolVersion": .number(1),
            "padding": .string(String(repeating: "x", count: 16 * 1024)),
        ])
        XCTAssertThrowsError(
            try CharacterProtocolV1.validateCommand(
                operation: "dispose",
                payload: oversizedCommand
            )
        ) { error in
            XCTAssertEqual(error as? CharacterProtocolError, .commandTooLarge)
        }

        let oversizedCallback: JSONValue = .object([
            "type": .string("ready"),
            "protocolVersion": .number(1),
            "capabilities": .array([]),
            "padding": .string(String(repeating: "x", count: 4 * 1024)),
        ])
        XCTAssertThrowsError(
            try CharacterProtocolV1.validateCallback(JSONEncoder().encode(oversizedCallback))
        ) { error in
            XCTAssertEqual(error as? CharacterProtocolError, .callbackTooLarge)
        }
    }

    func testErrorLimitUsesUnicodeScalarsAndMetricsAreDebugOnly() throws {
        func errorPayload(message: String) -> JSONValue {
            .object([
                "type": .string("error"),
                "protocolVersion": .number(1),
                "code": .string("test"),
                "message": .string(message),
                "recoverable": .bool(true),
            ])
        }

        XCTAssertNoThrow(
            try CharacterProtocolV1.validateCallback(
                JSONEncoder().encode(errorPayload(message: String(repeating: "😀", count: 512)))
            )
        )
        XCTAssertThrowsError(
            try CharacterProtocolV1.validateCallback(
                JSONEncoder().encode(errorPayload(message: String(repeating: "😀", count: 513)))
            )
        ) { error in
            XCTAssertEqual(error as? CharacterProtocolError, .errorMessageTooLong)
        }

        let fixtures: CharacterProtocolFixtures = try loadFixtures(named: "valid")
        let metrics = try XCTUnwrap(fixtures.callbacks.first { $0.payload["type"]?.stringValue == "metrics" })
        XCTAssertThrowsError(
            try CharacterProtocolV1.validateCallback(JSONEncoder().encode(metrics.payload))
        ) { error in
            XCTAssertEqual(error as? CharacterProtocolError, .metricsUnavailable)
        }
    }
}

private struct CharacterProtocolFixtures: Decodable {
    let commands: [CharacterCommandFixture]
    let callbacks: [CharacterCallbackFixture]
}

private struct CharacterCommandFixture: Decodable {
    let name: String
    let operation: String
    let payload: JSONValue
}

private struct CharacterCallbackFixture: Decodable {
    let name: String
    let allowMetrics: Bool
    let payload: JSONValue
}

private func loadFixtures(named name: String) throws -> CharacterProtocolFixtures {
    let bundle = Bundle(for: CharacterProtocolTests.self)
    let url = try XCTUnwrap(
        bundle.url(
            forResource: name,
            withExtension: "json",
            subdirectory: "CharacterBridgeFixtures/v1"
        )
    )
    return try JSONDecoder().decode(CharacterProtocolFixtures.self, from: Data(contentsOf: url))
}
