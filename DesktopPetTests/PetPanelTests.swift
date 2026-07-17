import AppKit
import SwiftUI
import XCTest
@testable import DesktopPet

final class PetPanelSurfaceStyleTests: XCTestCase {
    func testMaterialAndOpaqueModesFollowReduceTransparency() {
        XCTAssertEqual(
            PetPanelSurfaceStyle.resolve(reduceTransparency: false),
            .material
        )
        XCTAssertEqual(
            PetPanelSurfaceStyle.resolve(reduceTransparency: true),
            .opaque
        )
    }
}

@MainActor
final class PetPanelGeometryTests: XCTestCase {
    func testPreferredSizeAndInsetAreTheApprovedValues() {
        XCTAssertEqual(PetPanelGeometry.preferredSize, NSSize(width: 420, height: 640))
        XCTAssertEqual(PetPanelGeometry.visibleInset, 12)
        XCTAssertEqual(PetPanelController.panelSize, PetPanelGeometry.preferredSize)
        XCTAssertEqual(CharacterPlacement.panelSize, PetPanelGeometry.preferredSize)
    }

    func testPreferredPanelIsClampedInsideInsetVisibleFrameWithNegativeOrigin() {
        let visibleFrame = NSRect(x: -1_440, y: 38, width: 1_440, height: 860)

        let frame = PetPanelGeometry.frame(
            origin: NSPoint(x: -1_600, y: 500),
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(frame, NSRect(x: -1_428, y: 246, width: 420, height: 640))
    }

    func testPanelWidthHeightAndOriginClampOnScreenSmallerThanPreferred() {
        let visibleFrame = NSRect(x: 300, y: -500, width: 360, height: 480)

        let frame = PetPanelGeometry.frame(
            origin: NSPoint(x: 900, y: -900),
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(frame, NSRect(x: 312, y: -488, width: 336, height: 456))
    }

    func testWidthsBelowInsetDiameterCollapseAtVisibleMidpoint() {
        let cases: [(NSRect, CGFloat)] = [
            (NSRect(x: -80, y: 30, width: 23, height: 700), -68.5),
            (NSRect(x: 140, y: 30, width: 11, height: 700), 145.5),
            (NSRect(x: -12, y: 30, width: 0, height: 700), -12),
            (NSRect(x: -50, y: 30, width: -11, height: 700), -55.5),
        ]

        for (visibleFrame, expectedX) in cases {
            let standardized = visibleFrame.standardized
            let frame = PetPanelGeometry.frame(
                origin: NSPoint(x: 9_999, y: -9_999),
                visibleFrame: visibleFrame
            )

            XCTAssertEqual(frame.width, 0, "visibleFrame: \(visibleFrame)")
            XCTAssertEqual(frame.midX, expectedX, "visibleFrame: \(visibleFrame)")
            XCTAssertGreaterThanOrEqual(frame.minX, standardized.minX)
            XCTAssertLessThanOrEqual(frame.maxX, standardized.maxX)
        }
    }

    func testHeightsBelowInsetDiameterCollapseAtVisibleMidpoint() {
        let cases: [(NSRect, CGFloat)] = [
            (NSRect(x: -700, y: -80, width: 900, height: 23), -68.5),
            (NSRect(x: -700, y: 140, width: 900, height: 11), 145.5),
            (NSRect(x: -700, y: -12, width: 900, height: 0), -12),
            (NSRect(x: -700, y: -50, width: 900, height: -11), -55.5),
        ]

        for (visibleFrame, expectedY) in cases {
            let standardized = visibleFrame.standardized
            let frame = PetPanelGeometry.frame(
                origin: NSPoint(x: 9_999, y: -9_999),
                visibleFrame: visibleFrame
            )

            XCTAssertEqual(frame.height, 0, "visibleFrame: \(visibleFrame)")
            XCTAssertEqual(frame.midY, expectedY, "visibleFrame: \(visibleFrame)")
            XCTAssertGreaterThanOrEqual(frame.minY, standardized.minY)
            XCTAssertLessThanOrEqual(frame.maxY, standardized.maxY)
        }
    }

    func testCharacterPlacementUsesInsetClampedPanelGeometry() {
        let visibleFrame = NSRect(x: 100, y: 50, width: 390, height: 500)
        let characterFrame = NSRect(x: 420, y: 80, width: 60, height: 100)

        let placement = CharacterPlacement.panelPlacement(
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(placement.frame, NSRect(x: 112, y: 62, width: 366, height: 476))
        XCTAssertEqual(placement.side, .left)
    }
}

@MainActor
final class PetPanelControllerTests: XCTestCase {
    func testConstructionOpenPendingAndScreenChangeAllApplyGeometry() {
        let session = makePetPanelSession(collapsed: true)
        let window = PetPanelWindowSpy()
        let initialVisibleFrame = NSRect(x: 0, y: 0, width: 1_000, height: 800)
        let controller = PetPanelController(
            session: session,
            panel: window,
            initialOrigin: NSPoint(x: 900, y: 700),
            visibleFrame: initialVisibleFrame,
            activateApplication: {}
        )
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        window.frame = .zero
        controller.open(activate: false)
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        window.isVisible = false
        window.frame = .zero
        controller.presentForPendingRequest()
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: NSPoint(x: 900, y: 700),
                visibleFrame: initialVisibleFrame
            )
        )

        let changedVisibleFrame = NSRect(x: -800, y: 30, width: 500, height: 550)
        let changedPlacement = NSRect(x: -760, y: 80, width: 420, height: 640)
        controller.setFrame(changedPlacement, visibleFrame: changedVisibleFrame)
        XCTAssertEqual(
            window.frame,
            PetPanelGeometry.frame(
                origin: changedPlacement.origin,
                visibleFrame: changedVisibleFrame
            )
        )
    }

    func testPendingAttentionOrdersOnceWithoutActivationOrKeyFocus() {
        let session = makePetPanelSession(collapsed: true)
        let window = PetPanelWindowSpy()
        window.firstResponderOwner = "external-editor"
        var activationCount = 0
        let controller = PetPanelController(
            session: session,
            panel: window,
            initialOrigin: .zero,
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800),
            activateApplication: { activationCount += 1 }
        )

        controller.presentForPendingRequest()
        let geometryUpdateCount = window.setFrames.count
        controller.presentForPendingRequest()

        XCTAssertFalse(session.isCollapsed)
        XCTAssertEqual(window.orderFrontRegardlessCount, 1)
        XCTAssertEqual(window.setFrames.count, geometryUpdateCount)
        XCTAssertEqual(window.makeKeyAndOrderFrontCount, 0)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(window.firstResponderOwner, "external-editor")
        XCTAssertEqual(activationCount, 0)
    }
}

final class PetPanelViewStateTests: XCTestCase {
    func testErrorDisplayPolicyUsesGenericCopyForEveryAssociatedMessage() {
        let rawMessages = [
            "/Users/alice/private/project failed",
            "https://internal.example.test/diagnostic",
            String(repeating: "long diagnostic ", count: 100),
        ]

        for rawMessage in rawMessages {
            XCTAssertEqual(
                PetHealthDisplay.text(for: .error(rawMessage)),
                "Something went wrong",
                rawMessage
            )
        }
    }

    func testErrorStateKeepsGenericSummaryAndExpandedActivityOwnership() {
        let rawError = "/private/tmp/secret.log: transport failed"
        let state = makeState(health: .error(rawError), hasError: true)

        XCTAssertEqual(PetHealthDisplay.text(for: .error(rawError)), "Something went wrong")
        XCTAssertTrue(state.attentionReasons.contains(.connectionRecovery))
        XCTAssertTrue(state.activityDetails.contains(.errors))
    }

    func testOrdinarySectionOrderExcludesAttention() {
        let state = makeState(health: .ready, hasSelectedFolder: true)

        XCTAssertEqual(state.sections, [.task, .character, .activity])
        XCTAssertTrue(state.attentionReasons.isEmpty)
    }

    func testEachActionableConditionShowsAttentionFirst() {
        let states: [(PetPanelViewState, PetPanelAttentionReason)] = [
            (makeState(hasPendingRequests: true), .pendingRequest),
            (makeState(hasSelectedFolder: false), .missingFolder),
            (makeState(health: .offline), .connectionRecovery),
            (makeState(canRetryCharacter: true), .rendererRecovery),
        ]

        for (state, expectedReason) in states {
            XCTAssertEqual(state.sections.first, .attention)
            XCTAssertTrue(state.attentionReasons.contains(expectedReason))
            XCTAssertEqual(Array(state.sections.dropFirst()), [.task, .character, .activity])
        }
    }

    func testActivityIncludesOnlyAvailableDetails() {
        let state = makeState(
            hasResponse: true,
            hasToolActivity: true,
            hasResumedThread: true,
            hasWarning: true,
            hasError: true,
            hasDiagnostics: true
        )

        XCTAssertEqual(
            state.activityDetails,
            [.response, .tools, .resumedThread, .warnings, .errors, .diagnostics]
        )
        XCTAssertTrue(makeState().activityDetails.isEmpty)
    }

    func testReconnectProminenceUsesConnectionStateAcrossHealthStates() {
        let healthStates: [PetHealthState] = [.ready, .working, .offline, .error("operational")]

        for health in healthStates {
            XCTAssertEqual(makeState(connectionState: .connected, health: health).reconnectProminence, .quiet)
            XCTAssertEqual(makeState(connectionState: .connecting, health: health).reconnectProminence, .quiet)
            XCTAssertEqual(makeState(connectionState: .disconnected, health: health).reconnectProminence, .prominent)
            XCTAssertEqual(makeState(connectionState: .failed("transport"), health: health).reconnectProminence, .prominent)
        }
    }

    private func makeState(
        connectionState: PetConnectionState = .connected,
        health: PetHealthState = .unknown,
        hasPendingRequests: Bool = false,
        hasSelectedFolder: Bool = true,
        canRetryCharacter: Bool = false,
        hasResponse: Bool = false,
        hasToolActivity: Bool = false,
        hasResumedThread: Bool = false,
        hasWarning: Bool = false,
        hasError: Bool = false,
        hasDiagnostics: Bool = false
    ) -> PetPanelViewState {
        PetPanelViewState(
            connectionState: connectionState,
            health: health,
            hasPendingRequests: hasPendingRequests,
            hasSelectedFolder: hasSelectedFolder,
            canRetryCharacter: canRetryCharacter,
            hasResponse: hasResponse,
            hasToolActivity: hasToolActivity,
            hasResumedThread: hasResumedThread,
            hasWarning: hasWarning,
            hasError: hasError,
            hasDiagnostics: hasDiagnostics
        )
    }
}

@MainActor
final class PetPanelHostedStructureTests: XCTestCase {
    func testHostedRootContainsFixedHeaderScrollingFormAndFixedFooterInOrder() {
        let host = NSHostingView(
            rootView: PetRootView(
                session: makePetPanelSession(collapsed: false),
                characterSettings: CharacterSettingsModel(),
                onCollapseChanged: { _ in }
            )
        )
        let identifiers = reflectedStrings(in: host.rootView.body).filter {
            $0.hasPrefix("pet.panel.region.")
        }

        XCTAssertEqual(
            identifiers,
            [
                "pet.panel.region.header",
                "pet.panel.region.scrolling-form",
                "pet.panel.region.footer",
            ]
        )
    }

    func testHostedSummariesAreGenericWhileActivityRetainsFullErrorDetail() {
        let rawError = "/Users/alice/private/project: https://internal.example.test/failure"
        let session = makePetPanelSession(collapsed: false)
        session.receive(
            .compatibilityError(threadId: nil, turnId: nil, message: rawError)
        )
        let characterSettings = CharacterSettingsModel()
        let reasons: [PetPanelAttentionReason] = [.connectionRecovery]

        let header = NSHostingView(rootView: PetPanelHeader(session: session))
        let attention = NSHostingView(
            rootView: PetAttentionSection(
                session: session,
                characterSettings: characterSettings,
                reasons: reasons
            )
        )
        let activity = NSHostingView(
            rootView: PetActivitySection(session: session, details: [.errors])
        )

        let headerStrings = reflectedViewStrings(in: header.rootView.body)
        let attentionStrings = reflectedViewStrings(in: attention.rootView.body)
        let activityStrings = reflectedViewStrings(in: activity.rootView.body)
        for strings in [headerStrings, attentionStrings, activityStrings] {
            XCTAssertTrue(strings.contains("Something went wrong"), strings.joined(separator: " | "))
        }
        XCTAssertFalse(headerStrings.contains(rawError))
        XCTAssertFalse(attentionStrings.contains(rawError))
        XCTAssertTrue(activityStrings.contains(rawError))
    }
}

final class PetPanelSourceContractTests: XCTestCase {
    func testRootUsesOneScrollingMiddleWithoutLegacyConversationControls() throws {
        let source = try source(named: "PetRootView.swift")

        XCTAssertEqual(source.components(separatedBy: "ScrollView {").count - 1, 1)
        XCTAssertFalse(source.contains(".frame(width: 376, height: 640)"))
        XCTAssertFalse(source.contains("TextEditor(text: $session.composerText)"))
        XCTAssertFalse(source.contains("Button(\"Send\")"))
        XCTAssertFalse(source.contains("Button(\"Steer\")"))
        XCTAssertFalse(source.contains("Button(\"Stop\""))
        XCTAssertTrue(source.contains("PetPanelHeader"))
        XCTAssertTrue(source.contains("PetPanelFooter"))
    }

    func testRootUsesSemanticReduceTransparencySurfaceDecision() throws {
        let source = try source(named: "PetRootView.swift")

        XCTAssertTrue(source.contains("@Environment(\\.accessibilityReduceTransparency)"))
        XCTAssertTrue(
            source.contains(
                "PetPanelSurfaceStyle.resolve(reduceTransparency: reduceTransparency)"
            )
        )
        XCTAssertTrue(source.contains("Color(nsColor: .windowBackgroundColor)"))
        XCTAssertTrue(source.contains(".fill(.ultraThickMaterial)"))
        XCTAssertTrue(source.contains(".clipShape(RoundedRectangle"))
        XCTAssertTrue(source.contains(".stroke(Color(nsColor: .separatorColor)"))
    }

    func testActivityIsSessionOnlySelectableAndReadsTheFullSessionResponse() throws {
        let source = try activitySource()
        let activity = try activitySection(in: source)

        XCTAssertTrue(activity.contains("@State private var isActivityExpanded = false"))
        XCTAssertTrue(activity.contains("Text(verbatim: session.responseText)"))
        XCTAssertFalse(activity.contains("session.responseText.prefix"))
        XCTAssertFalse(activity.contains(".lineLimit("))
        XCTAssertFalse(activity.contains(".truncationMode("))
        XCTAssertEqual(
            activity.components(separatedBy: ".textSelection(.enabled)").count - 1,
            1
        )
        let normalizedActivity = activity
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        XCTAssertTrue(
            normalizedActivity.contains("DisclosureGroup(isExpanded: $isActivityExpanded) { Group {"),
            "Selection must wrap both populated and empty expanded Activity details."
        )
        XCTAssertNotNil(
            activity.range(
                of: #"\.padding\(\.top,\s*8\)\s*\.textSelection\(\.enabled\)"#,
                options: .regularExpression
            ),
            "The expanded Activity detail container must enable selection for every detail."
        )
    }

    func testRawErrorsAreOwnedOnlyByExpandedActivityDetail() throws {
        let displayPolicy = try source(named: "PetPanelSections.swift")
        let header = try source(named: "PetPanelHeaderFooter.swift")
        let attention = try source(named: "PetAttentionSection.swift")
        let activity = try activitySection(in: activitySource())

        XCTAssertFalse(displayPolicy.contains("case let .error(message)"))
        XCTAssertTrue(displayPolicy.contains("case .error: \"Something went wrong\""))
        XCTAssertFalse(header.contains("session.lastError"))
        XCTAssertFalse(header.contains("session.operationalError"))
        XCTAssertFalse(attention.contains("session.lastError"))
        XCTAssertFalse(attention.contains("session.operationalError"))
        XCTAssertTrue(activity.contains("return PetHealthDisplay.text(for: session.healthState)"))
        XCTAssertTrue(activity.contains("if let error = session.lastError"))
        XCTAssertTrue(activity.contains("if let error = session.operationalError"))
        XCTAssertTrue(activity.contains("diagnosticText(error, color: .red)"))
    }

    func testRootPassesComputedActivityDetailsWithoutRebuildingViewState() throws {
        let root = try source(named: "PetRootView.swift")
        let activity = try activitySection(in: activitySource())

        XCTAssertTrue(root.contains("details: viewState.activityDetails"))
        XCTAssertTrue(root.contains("let viewState = PetPanelViewState("))
        XCTAssertEqual(root.components(separatedBy: "PetPanelViewState(").count - 1, 1)
        XCTAssertFalse(root.contains("private var viewState: PetPanelViewState"))
        XCTAssertFalse(activity.contains("PetPanelViewState("))
    }

    func testTaskAndCharacterActionsRemainWiredToTheirExistingOwners() throws {
        let source = try combinedSource(
            names: [
                "PetTaskSection.swift",
                "PetCharacterSection.swift",
                "PetAttentionSection.swift",
                "PetPanelSections.swift",
            ]
        )
        let requiredCalls = [
            "session.selectFolder", "session.resumeRecentThread", "session.newTask",
            "session.selectModel", "session.selectReviewer", "characterSettings.selectAvatar",
            "characterSettings.selectScale", "characterSettings.setClickThrough",
            "characterSettings.setPausedAnimations", "characterSettings.setReducedMotion",
            "characterSettings.setDancing", "characterSettings.resetPosition",
            "characterSettings.retryCharacter",
        ]

        for call in requiredCalls {
            XCTAssertTrue(source.contains(call), "Missing preserved action: \(call)")
        }
    }

    func testTouchedPanelSourcesUseNoHardCodedBlackOrWhiteFills() throws {
        let names = [
            "PetRootView.swift",
            "PetPanelSections.swift",
            "PetPanelHeaderFooter.swift",
            "PetAttentionSection.swift",
            "PetTaskSection.swift",
            "PetCharacterSection.swift",
            "PetActivitySection.swift",
            "PendingRequestCard.swift",
        ]
        for name in names where sourceExists(named: name) {
            let source = try source(named: name)
            XCTAssertFalse(source.contains(".background(.black"), name)
            XCTAssertFalse(source.contains(".background(.white"), name)
            XCTAssertFalse(source.contains(".fill(.black"), name)
            XCTAssertFalse(source.contains(".fill(.white"), name)
        }
    }

    private func source(named name: String) throws -> String {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: repository.appendingPathComponent("DesktopPet/UI/\(name)"),
            encoding: .utf8
        )
    }

    private func combinedSource(names: [String]) throws -> String {
        try names
            .filter(sourceExists(named:))
            .map(source(named:))
            .joined(separator: "\n")
    }

    private func sourceExists(named name: String) -> Bool {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return FileManager.default.fileExists(
            atPath: repository.appendingPathComponent("DesktopPet/UI/\(name)").path
        )
    }

    private func activitySource() throws -> String {
        do {
            return try source(named: "PetActivitySection.swift")
        } catch {
            return try source(named: "PetPanelSections.swift")
        }
    }

    private func activitySection(in source: String) throws -> String {
        guard let start = source.range(of: "struct PetActivitySection")?.lowerBound else {
            throw PetPanelTestError.missingActivitySection
        }
        let remaining = source[start...]
        let end = remaining.range(of: "struct PetPanelFooter")?.lowerBound ?? source.endIndex
        return String(source[start..<end])
    }
}

@MainActor
private final class PetPanelWindowSpy: PetPanelWindowing {
    var frame = NSRect.zero
    var isVisible = false
    private(set) var setFrames: [NSRect] = []
    private(set) var orderFrontRegardlessCount = 0
    private(set) var makeKeyAndOrderFrontCount = 0
    private(set) var isKeyWindow = false
    var firstResponderOwner: String?

    func setFrame(_ frame: NSRect, display _: Bool) {
        self.frame = frame
        setFrames.append(frame)
    }

    func orderOut(_: Any?) {
        isVisible = false
    }

    func orderFrontRegardless() {
        orderFrontRegardlessCount += 1
        isVisible = true
    }

    func makeKeyAndOrderFront(_: Any?) {
        makeKeyAndOrderFrontCount += 1
        isVisible = true
        isKeyWindow = true
        firstResponderOwner = "pet-panel"
    }
}

@MainActor
private func makePetPanelSession(collapsed: Bool) -> PetSession {
    PetSession(
        serviceFactory: { PetPanelUnusedService() },
        preferencesStore: PetPanelPreferencesStore(isCollapsed: collapsed),
        cwd: ""
    )
}

private func reflectedStrings(
    in value: Any,
    depth: Int = 0,
    visitedObjects: inout Set<ObjectIdentifier>
) -> [String] {
    if let string = value as? String { return [string] }
    guard depth < 24 else { return [] }

    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .class {
        let identifier = ObjectIdentifier(value as AnyObject)
        guard visitedObjects.insert(identifier).inserted else { return [] }
    }
    return mirror.children.flatMap {
        reflectedStrings(
            in: $0.value,
            depth: depth + 1,
            visitedObjects: &visitedObjects
        )
    }
}

private func reflectedStrings(in value: Any) -> [String] {
    var visitedObjects: Set<ObjectIdentifier> = []
    return reflectedStrings(in: value, visitedObjects: &visitedObjects)
}

private func reflectedViewStrings(in value: Any, depth: Int = 0) -> [String] {
    if let string = value as? String { return [string] }
    guard depth < 32 else { return [] }
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle != .class else { return [] }
    return mirror.children.flatMap {
        reflectedViewStrings(in: $0.value, depth: depth + 1)
    }
}

private final class PetPanelPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(isCollapsed: Bool) {
        preferences = PetPreferences(isCollapsed: isCollapsed)
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}

private actor PetPanelUnusedService: CodexServing {
    func connect(
        eventHandler _: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        throw PetPanelTestError.unused
    }

    func listRecentThreads(cwd _: String, limit _: Int) async throws -> [ThreadSummary] { [] }
    func listModels() async throws -> [ModelOption] { [] }
    func startThread(cwd _: String) async throws -> ThreadInfo { throw PetPanelTestError.unused }
    func resumeThread(threadId _: String, cwd _: String) async throws -> ThreadInfo {
        throw PetPanelTestError.unused
    }
    func unsubscribeThread(threadId _: String) async throws {}
    func startTurn(
        threadId _: String,
        text _: String,
        overrides _: TurnOverrides
    ) async throws -> TurnInfo { throw PetPanelTestError.unused }
    func steerTurn(threadId _: String, expectedTurnId _: String, text _: String) async throws {}
    func interrupt(threadId _: String, turnId _: String) async throws {}
    func respond(requestId _: RPCID, result _: JSONValue) async throws {}
    func disconnect() async {}
}

private enum PetPanelTestError: Error {
    case unused
    case missingActivitySection
}
