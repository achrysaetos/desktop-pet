import XCTest
@testable import DesktopPet

final class ServerRequestAnswerTests: XCTestCase {
    func testApprovalDecisionsUseProtocolDecisionPayload() {
        XCTAssertEqual(
            ServerRequestAnswer.approval(.acceptForSession).result,
            .object(["decision": .string("acceptForSession")])
        )
        XCTAssertEqual(
            ServerRequestAnswer.approval(.cancel).result,
            .object(["decision": .string("cancel")])
        )
    }

    func testApprovalDecisionsHonorAvailableStringDecisionsInProtocolOrder() {
        let request = PendingServerRequest(
            id: .integer(3),
            method: "item/commandExecution/requestApproval",
            params: .object([
                "availableDecisions": .array([
                    .string("decline"),
                    .object(["acceptWithExecpolicyAmendment": .object([:])]),
                    .string("cancel"),
                ]),
            ])
        )

        XCTAssertEqual(request.availableApprovalDecisions, [.decline, .cancel])
    }

    func testApprovalDecisionsUseCompatibleDefaultsWhenRestrictionIsAbsent() {
        let request = PendingServerRequest(
            id: .integer(4),
            method: "item/fileChange/requestApproval",
            params: .object([:])
        )

        XCTAssertEqual(
            request.availableApprovalDecisions,
            [.accept, .acceptForSession, .decline, .cancel]
        )
    }

    func testPermissionGrantEchoesRequestedPermissionsAndScope() {
        let permissions: JSONValue = .object([
            "network": .object(["enabled": .bool(true)]),
        ])

        XCTAssertEqual(
            ServerRequestAnswer.grantPermissions(permissions, scope: .session).result,
            .object([
                "permissions": permissions,
                "scope": .string("session"),
            ])
        )
        XCTAssertEqual(
            ServerRequestAnswer.denyPermissions.result,
            .object([
                "permissions": .object([:]),
                "scope": .string("turn"),
            ])
        )
    }

    func testUserAnswersUseQuestionIDMap() {
        let result = ServerRequestAnswer.userInput([
            "scope": ["Current folder"],
            "notes": ["Keep it small"],
        ]).result

        XCTAssertEqual(
            result,
            .object([
                "answers": .object([
                    "scope": .object(["answers": .array([.string("Current folder")])]),
                    "notes": .object(["answers": .array([.string("Keep it small")])]),
                ]),
            ])
        )
    }

    func testAutoResolutionChoosesFirstOptionForEveryQuestion() {
        let request = PendingServerRequest(
            id: .integer(8),
            method: "item/tool/requestUserInput",
            params: .object([
                "questions": .array([
                    .object([
                        "id": .string("scope"),
                        "options": .array([
                            .object(["label": .string("Pet-owned task (Recommended)")]),
                            .object(["label": .string("Existing task")]),
                        ]),
                    ]),
                    .object([
                        "id": .string("style"),
                        "options": .array([
                            .object(["label": .string("Compact")]),
                        ]),
                    ]),
                ]),
            ])
        )

        XCTAssertEqual(
            request.autoResolvedUserInput,
            .userInput([
                "scope": ["Pet-owned task (Recommended)"],
                "style": ["Compact"],
            ])
        )
    }

    func testMCPElicitationActionsPreserveContent() {
        XCTAssertEqual(
            ServerRequestAnswer.mcp(action: .accept, content: .object(["name": .string("Mochi")])).result,
            .object([
                "action": .string("accept"),
                "content": .object(["name": .string("Mochi")]),
            ])
        )
        XCTAssertEqual(
            ServerRequestAnswer.mcp(action: .decline, content: nil).result,
            .object(["action": .string("decline"), "content": .null])
        )
    }
}
