import XCTest
@testable import DesktopPet

final class CharacterProtocolTests: XCTestCase {
    func testProtocolV3SnapshotAndEventsEncodeExactCanonicalWireShape() throws {
        let snapshot = CharacterSnapshot(
            revision: UInt64.max,
            mode: .needsApproval,
            isStreaming: true,
            hasActiveTool: true,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            panelTarget: CharacterPanelTarget(x: 1, y: 0.25)
        )
        let snapshotObject = try jsonObject(snapshot)
        XCTAssertEqual(
            snapshotObject,
            [
                "protocolVersion": 3,
                "revision": "18446744073709551615",
                "contextEpoch": "0",
                "mode": "needsApproval",
                "isStreaming": true,
                "hasActiveTool": true,
                "reducedMotion": false,
                "renderPolicy": "active",
                "avatar": "female",
                "scale": "medium",
                "panelTarget": ["x": 1.0, "y": 0.25],
                "dancing": false,
            ] as NSDictionary
        )

        let values: [(CharacterEvent, NSDictionary)] = [
            (
                CharacterEvent(
                    sequence: 7,
                    importance: .normal,
                    kind: .turnCompleted(.standard)
                ),
                [
                    "protocolVersion": 3,
                    "sequence": "7",
                    "contextEpoch": "0",
                    "occurredAtMilliseconds": "0",
                    "importance": "normal",
                    "kind": "turnCompleted",
                    "completion": "standard",
                ]
            ),
            (
                CharacterEvent(sequence: 8, importance: .normal, kind: .turnInterrupted),
                [
                    "protocolVersion": 3,
                    "sequence": "8",
                    "contextEpoch": "0",
                    "occurredAtMilliseconds": "0",
                    "importance": "normal",
                    "kind": "turnInterrupted",
                ]
            ),
            (
                CharacterEvent(sequence: 9, importance: .critical, kind: .turnFailed),
                [
                    "protocolVersion": 3,
                    "sequence": "9",
                    "contextEpoch": "0",
                    "occurredAtMilliseconds": "0",
                    "importance": "critical",
                    "kind": "turnFailed",
                ]
            ),
            (
                CharacterEvent(sequence: 10, importance: .attention, kind: .requestArrived),
                [
                    "protocolVersion": 3,
                    "sequence": "10",
                    "contextEpoch": "0",
                    "occurredAtMilliseconds": "0",
                    "importance": "attention",
                    "kind": "requestArrived",
                ]
            ),
        ]
        for (event, expected) in values {
            XCTAssertEqual(try jsonObject(event), expected)
        }
    }

    func testProtocolV3DecodesExceptionalSuccessAndRejectsLegacyDanceKinds() throws {
        let exceptionalSuccess: [String: Any] = [
            "protocolVersion": 3,
            "sequence": "11",
            "contextEpoch": "4",
            "occurredAtMilliseconds": "123456789",
            "importance": "normal",
            "kind": "exceptionalSuccess",
        ]
        XCTAssertNoThrow(try decodeEvent(exceptionalSuccess))

        var explicitCelebration = exceptionalSuccess
        explicitCelebration["kind"] = "explicitCelebration"
        explicitCelebration["dance"] = "snake"
        XCTAssertThrowsError(try decodeEvent(explicitCelebration))

        var legacyCompletion = exceptionalSuccess
        legacyCompletion["kind"] = "turnCompleted"
        legacyCompletion["completion"] = "celebrationArms"
        XCTAssertThrowsError(try decodeEvent(legacyCompletion))
    }

    func testCanonicalDecimalPanelTargetAndPointerDecodingAreStrict() throws {
        let decoder = JSONDecoder()
        for invalid in ["01", "+1", "-1", " 1", "1.0", "18446744073709551616"] {
            let data = Data("\"\(invalid)\"".utf8)
            XCTAssertThrowsError(try decoder.decode(CanonicalUInt64.self, from: data))
        }
        XCTAssertEqual(
            try decoder.decode(CanonicalUInt64.self, from: Data("\"0\"".utf8)).value,
            0
        )

        let pointer = try XCTUnwrap(CharacterPointer(x: 0, y: 1))
        XCTAssertEqual(
            try jsonObject(pointer),
            ["x": 0.0, "y": 1.0, "directInteraction": false] as NSDictionary
        )
        XCTAssertNil(CharacterPointer(x: -0.01, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: 1.01))
        XCTAssertNil(CharacterPointer(x: .nan, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: .infinity))
    }

    func testSnapshotDecodingRequiresExactProtocolV3Shape() throws {
        let valid: [String: Any] = [
            "protocolVersion": 3,
            "revision": "1",
            "contextEpoch": "2",
            "mode": "ready",
            "isStreaming": false,
            "hasActiveTool": false,
            "reducedMotion": false,
            "renderPolicy": "active",
            "avatar": "female",
            "scale": "medium",
            "panelTarget": ["x": 1.0, "y": 0.25],
            "dancing": false,
        ]
        XCTAssertNoThrow(try decodeSnapshot(valid))

        var protocolV2 = valid
        protocolV2["protocolVersion"] = 2
        var missingDancing = valid
        missingDancing.removeValue(forKey: "dancing")
        var invalidDancing = valid
        invalidDancing["dancing"] = "false"
        var legacyPanelSide = valid
        legacyPanelSide["panelSide"] = "left"
        var invalidPanelTarget = valid
        invalidPanelTarget["panelTarget"] = ["x": 1.0, "y": 0.25, "extra": true]

        for value in [
            protocolV2,
            missingDancing,
            invalidDancing,
            legacyPanelSide,
            invalidPanelTarget,
        ] {
            XCTAssertThrowsError(try decodeSnapshot(value))
        }
    }

    func testRendererCallbackValidationUsesV3ExactKeysTypesAndBounds() {
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "ready",
                "runtimeID": "runtime-1",
                "protocolVersion": 3,
            ]),
            .success(.ready(runtimeID: "runtime-1"))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "ready",
                "runtimeID": "runtime-javascript",
                "protocolVersion": NSNumber(value: 3),
            ]),
            .success(.ready(runtimeID: "runtime-javascript"))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "loadFailed",
                "category": "asset",
                "diagnostic": String(repeating: "x", count: 128),
            ]),
            .success(.loadFailed(category: .asset, diagnostic: String(repeating: "x", count: 128)))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate([
                "kind": "reactionCompleted",
                "sequence": "18446744073709551615",
            ]),
            .success(.reactionCompleted(sequence: UInt64.max))
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate(["kind": "contextLost"]),
            .success(.contextLost)
        )
        XCTAssertEqual(
            CharacterRendererMessageValidator.validate(["kind": "contextRestored"]),
            .success(.contextRestored)
        )

        let rejected: [Any] = [
            ["kind": "ready", "runtimeID": "runtime-1", "protocolVersion": 2],
            ["kind": "ready", "runtimeID": "runtime-1", "protocolVersion": NSNumber(value: true)],
            ["kind": "ready", "runtimeID": "", "protocolVersion": 3],
            ["kind": "contextLost", "extra": "secret"],
            ["kind": "loadFailed", "category": "rawError", "diagnostic": "x"],
            ["kind": "loadFailed", "category": "asset", "diagnostic": String(repeating: "x", count: 129)],
            ["kind": "reactionCompleted", "sequence": "01"],
            ["kind": "reactionCompleted", "sequence": 1],
            ["kind": "unknown"],
            "ready",
        ]
        for body in rejected {
            XCTAssertEqual(CharacterRendererMessageValidator.validate(body), .failure(.invalid))
        }
    }

    private func jsonObject<T: Encodable>(_ value: T) throws -> NSDictionary {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func decodeSnapshot(_ value: [String: Any]) throws -> CharacterSnapshot {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(CharacterSnapshot.self, from: data)
    }

    private func decodeEvent(_ value: [String: Any]) throws -> CharacterEvent {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try JSONDecoder().decode(CharacterEvent.self, from: data)
    }
}
