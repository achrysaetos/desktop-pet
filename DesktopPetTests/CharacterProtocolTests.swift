import XCTest
@testable import DesktopPet

final class CharacterProtocolTests: XCTestCase {
    func testSnapshotAndEventsEncodeExactCanonicalWireShape() throws {
        let snapshot = CharacterSnapshot(
            revision: UInt64.max,
            mode: .needsApproval,
            isStreaming: true,
            hasActiveTool: true,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            panelSide: .left,
            dancing: true,
            temperament: temperament
        )
        let snapshotObject = try jsonObject(snapshot)
        XCTAssertEqual(
            snapshotObject,
            [
                "protocolVersion": 3,
                "revision": "18446744073709551615",
                "mode": "needsApproval",
                "isStreaming": true,
                "hasActiveTool": true,
                "reducedMotion": false,
                "renderPolicy": "active",
                "avatar": "female",
                "scale": "medium",
                "panelSide": "left",
                "dancing": true,
                "temperament": [
                    "vitality": 0.41,
                    "curiosity": 0.47,
                    "sociability": 0.53,
                    "expressiveness": 0.59,
                    "seed": "7",
                ],
            ] as NSDictionary
        )

        let values: [(CharacterEvent, NSDictionary)] = [
            (
                CharacterEvent(
                    sequence: 7,
                    importance: .normal,
                    kind: .turnCompleted(.celebrationArms)
                ),
                [
                    "protocolVersion": 3,
                    "sequence": "7",
                    "importance": "normal",
                    "kind": "turnCompleted",
                    "completion": "celebrationArms",
                ]
            ),
            (
                CharacterEvent(sequence: 8, importance: .normal, kind: .turnInterrupted),
                [
                    "protocolVersion": 3,
                    "sequence": "8",
                    "importance": "normal",
                    "kind": "turnInterrupted",
                ]
            ),
            (
                CharacterEvent(sequence: 9, importance: .critical, kind: .turnFailed),
                [
                    "protocolVersion": 3,
                    "sequence": "9",
                    "importance": "critical",
                    "kind": "turnFailed",
                ]
            ),
            (
                CharacterEvent(sequence: 10, importance: .attention, kind: .requestArrived),
                [
                    "protocolVersion": 3,
                    "sequence": "10",
                    "importance": "attention",
                    "kind": "requestArrived",
                ]
            ),
            (
                CharacterEvent(
                    sequence: UInt64.max,
                    importance: .ambient,
                    kind: .explicitCelebration(.snake)
                ),
                [
                    "protocolVersion": 3,
                    "sequence": "18446744073709551615",
                    "importance": "ambient",
                    "kind": "explicitCelebration",
                    "dance": "snake",
                ]
            ),
        ]
        for (event, expected) in values {
            XCTAssertEqual(try jsonObject(event), expected)
        }
    }

    func testCanonicalDecimalAndPointerDecodingAreStrict() throws {
        let decoder = JSONDecoder()
        for invalid in ["01", "+1", "-1", " 1", "1.0", "18446744073709551616"] {
            let data = Data("\"\(invalid)\"".utf8)
            XCTAssertThrowsError(try decoder.decode(CanonicalUInt64.self, from: data))
        }
        XCTAssertEqual(
            try decoder.decode(CanonicalUInt64.self, from: Data("\"0\"".utf8)).value,
            0
        )

        XCTAssertEqual(CharacterPointer(x: 0, y: 1), CharacterPointer(x: 0, y: 1))
        XCTAssertNil(CharacterPointer(x: -0.01, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: 1.01))
        XCTAssertNil(CharacterPointer(x: .nan, y: 0.5))
        XCTAssertNil(CharacterPointer(x: 0.5, y: .infinity))
    }

    func testSnapshotDecodingRequiresProtocolV3AndExactTemperamentShape() throws {
        let valid: [String: Any] = [
            "protocolVersion": 3,
            "revision": "1",
            "mode": "ready",
            "isStreaming": false,
            "hasActiveTool": false,
            "reducedMotion": false,
            "renderPolicy": "active",
            "avatar": "female",
            "scale": "medium",
            "panelSide": NSNull(),
            "dancing": true,
            "temperament": temperamentPropertyList,
        ]
        XCTAssertEqual(try decodeSnapshot(valid).temperament, temperament)

        var protocolV2 = valid
        protocolV2["protocolVersion"] = 2
        var missingDancing = valid
        missingDancing.removeValue(forKey: "dancing")
        var invalidDancing = valid
        invalidDancing["dancing"] = "true"
        var extraKey = valid
        extraKey["dance"] = "arms"
        var missingTemperament = valid
        missingTemperament.removeValue(forKey: "temperament")
        var extraTemperamentKey = valid
        extraTemperamentKey["temperament"] = temperamentPropertyList.merging(
            ["mood": "secret"],
            uniquingKeysWith: { current, _ in current }
        )
        var missingTemperamentKey = valid
        var incompleteTemperament = temperamentPropertyList
        incompleteTemperament.removeValue(forKey: "sociability")
        missingTemperamentKey["temperament"] = incompleteTemperament
        var nullTemperament = valid
        nullTemperament["temperament"] = NSNull()
        var arrayTemperament = valid
        arrayTemperament["temperament"] = [temperamentPropertyList]
        var outOfRangeTemperament = valid
        outOfRangeTemperament["temperament"] = temperamentPropertyList.merging(
            ["vitality": 1.01],
            uniquingKeysWith: { _, replacement in replacement }
        )
        var nonCanonicalSeed = valid
        nonCanonicalSeed["temperament"] = temperamentPropertyList.merging(
            ["seed": "07"],
            uniquingKeysWith: { _, replacement in replacement }
        )
        var numericSeed = valid
        numericSeed["temperament"] = temperamentPropertyList.merging(
            ["seed": 7],
            uniquingKeysWith: { _, replacement in replacement }
        )
        var overflowSeed = valid
        overflowSeed["temperament"] = temperamentPropertyList.merging(
            ["seed": "18446744073709551616"],
            uniquingKeysWith: { _, replacement in replacement }
        )

        for value in [
            protocolV2,
            missingDancing,
            invalidDancing,
            extraKey,
            missingTemperament,
            extraTemperamentKey,
            missingTemperamentKey,
            nullTemperament,
            arrayTemperament,
            outOfRangeTemperament,
            nonCanonicalSeed,
            numericSeed,
            overflowSeed,
        ] {
            XCTAssertThrowsError(try decodeSnapshot(value))
        }
    }

    func testRendererCallbackValidationUsesExactKeysTypesAndBounds() {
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
            ["kind": "ready", "runtimeID": "runtime-1", "protocolVersion": 1],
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
}

private let temperament = CharacterTemperament(
    vitality: 0.41,
    curiosity: 0.47,
    sociability: 0.53,
    expressiveness: 0.59,
    seed: 7
)

private var temperamentPropertyList: [String: Any] {
    [
        "vitality": 0.41,
        "curiosity": 0.47,
        "sociability": 0.53,
        "expressiveness": 0.59,
        "seed": "7",
    ]
}
