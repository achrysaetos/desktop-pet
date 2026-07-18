# Single Reply Persistence Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Retain one assistant reply and optionally fade a completed reply for 30 seconds after conversation focus loss.

**Architecture:** Keep reply identity, finalization, dismissal timestamps, opacity, and transition scheduling inside `ConversationHistoryProjection` and `ConversationSurfaceModel`. Persist one Boolean through `PetSession` and the existing preferences store, expose it as a native Settings toggle, and let `ConversationPanelController` translate only genuine focus-loss notifications into dismissal requests.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Combine, XCTest, UserDefaults, Xcode 26 macOS test runner.

## Global Constraints

- Work directly on `master`; do not create a feature branch or worktree.
- Add no dependency, renderer change, transport change, response-format change, global event monitor, or separate preferences model.
- Keep exactly one retained assistant reply; live status remains separate and temporarily occupies the passive message slot.
- `Keep Latest Reply Visible` defaults to `true` when no persisted key exists.
- With persistence disabled, only a finalized reply with no live status may begin an immediate linear 30-second fade after focus loss.
- Reopening chat or enabling persistence cancels an in-progress fade and restores full opacity.
- Task replacement and disposal clear response and status state immediately.
- Use test-first development and commit each completed task separately.

---

### Task 1: One-reply projection and cancellable dismissal

**Files:**
- Modify: `DesktopPet/Conversation/ConversationProjection.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift`
- Modify: `DesktopPetTests/ConversationProjectionTests.swift`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift`

**Interfaces:**
- Consumes: `PetPresentationState`, `ConversationScheduling`, and the existing stable response-revision stream.
- Produces: `ConversationHistoryProjection.requestLatestDismissal(at:) -> Bool`, `cancelLatestDismissal() -> Bool`, `ConversationSurfaceModel.dismissLatestReply()`, and `restoreLatestReply()`.

- [ ] **Step 1: Replace two-response expectations with failing one-response and fade tests**

In `ConversationProjectionTests`, remove the supersession/previous-response aging tests and add these behavioral tests:

```swift
func testEachNewResponseImmediatelyReplacesThePreviousResponse() {
    var projection = ConversationHistoryProjection()
    let start = Date(timeIntervalSinceReferenceDate: 2_500)

    projection.consume(
        state(taskID: "task", turnID: "a", revision: 1),
        responseText: { "Response A." },
        now: start
    )
    projection.consume(
        state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
        responseText: { "" },
        now: start.addingTimeInterval(1)
    )
    projection.consume(
        state(taskID: "task", turnID: "b", revision: 2),
        responseText: { "Response B." },
        now: start.addingTimeInterval(2)
    )
    projection.consume(
        state(taskID: "task", turnID: nil, revision: 2, health: .ready, turnStatus: .completed),
        responseText: { "" },
        now: start.addingTimeInterval(3)
    )
    projection.consume(
        state(taskID: "task", turnID: "c", revision: 3),
        responseText: { "Response C." },
        now: start.addingTimeInterval(4)
    )

    XCTAssertEqual(projection.visibleMessages(at: start.addingTimeInterval(4)).map(\.text), ["Response C."])
}

func testFinalizedReplyDismissesLinearlyAndExpiresAtThirtySeconds() throws {
    var projection = ConversationHistoryProjection()
    let start = Date(timeIntervalSinceReferenceDate: 2_550)
    projection.consume(
        state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
        responseText: { "Done." },
        now: start
    )

    XCTAssertTrue(projection.requestLatestDismissal(at: start))
    XCTAssertEqual(
        try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(15)).first).opacity,
        0.5,
        accuracy: 0.001
    )
    XCTAssertEqual(
        projection.nextTransition(after: start),
        start.addingTimeInterval(0.25)
    )
    XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
}

func testDismissalIsQualifiedIdempotentAndCancelable() throws {
    var projection = ConversationHistoryProjection()
    let start = Date(timeIntervalSinceReferenceDate: 2_600)
    projection.consume(
        state(taskID: "task", turnID: "turn", revision: 1),
        responseText: { "Streaming." },
        now: start
    )
    XCTAssertFalse(projection.requestLatestDismissal(at: start))

    projection.consume(
        state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
        responseText: { "" },
        now: start.addingTimeInterval(1)
    )
    let dismissedAt = start.addingTimeInterval(2)
    XCTAssertTrue(projection.requestLatestDismissal(at: dismissedAt))
    XCTAssertFalse(projection.requestLatestDismissal(at: dismissedAt.addingTimeInterval(5)))
    XCTAssertTrue(projection.cancelLatestDismissal())
    XCTAssertEqual(
        try XCTUnwrap(projection.visibleMessages(at: dismissedAt.addingTimeInterval(20)).first).opacity,
        1,
        accuracy: 0.001
    )
    XCTAssertNil(projection.nextTransition(after: dismissedAt.addingTimeInterval(20)))
}
```

Replace the existing surface-model status test with:

```swift
func testLiveStatusTemporarilyOccupiesTheSingleMessageSlot() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 9_000)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)
    model.consume(
        presentation(health: .working, turnID: "a", responseRevision: 1),
        responseText: { "Response A." }
    )
    model.consume(
        presentation(health: .ready, turnID: nil, responseRevision: 1, turnStatus: .completed),
        responseText: { "" }
    )
    model.consume(
        presentation(health: .needsApproval, turnID: nil, responseRevision: 1),
        responseText: { "" }
    )

    XCTAssertTrue(model.messages.isEmpty)
    XCTAssertEqual(model.liveStatus?.text, "Approval needed — open Settings.")

    model.consume(
        presentation(health: .ready, turnID: nil, responseRevision: 1, turnStatus: .completed),
        responseText: { "" }
    )
    XCTAssertEqual(model.messages.map(\.text), ["Response A."])
    XCTAssertNil(model.liveStatus)
}

func testDismissAndRestoreManageOneCancellableTransition() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 9_100)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)
    model.consume(
        presentation(health: .ready, turnID: nil, responseRevision: 1, turnStatus: .completed),
        responseText: { "Done." }
    )

    model.dismissLatestReply()
    XCTAssertEqual(scheduler.activeCount, 1)
    model.restoreLatestReply()
    XCTAssertEqual(scheduler.activeCount, 0)
    XCTAssertEqual(scheduler.cancelCount, 1)
    XCTAssertEqual(model.messages.first?.opacity, 1)
}
```

Replace the expired-response regression with:

```swift
func testExpiredDismissedReplyCannotReappearWhenTimeMovesBackward() {
    var projection = ConversationHistoryProjection()
    let start = Date(timeIntervalSinceReferenceDate: 2_650)
    projection.consume(
        state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
        responseText: { "Done." },
        now: start
    )
    XCTAssertTrue(projection.requestLatestDismissal(at: start))
    XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
    XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(10)).isEmpty)
    XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(10)))
}
```

- [ ] **Step 2: Run focused tests and verify RED**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: FAIL because the projection still retains two replies and the dismissal APIs do not exist.

- [ ] **Step 3: Implement one retained reply and projection-owned dismissal**

In `ConversationProjection.swift`, replace supersession metadata with dismissal metadata and remove the hold/previous-response logic:

```swift
struct ConversationDisplayMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
    var finalizedAt: Date?
    var dismissedAt: Date? = nil
    var opacity: Double
}

struct ConversationHistoryProjection {
    static let dismissalDuration: TimeInterval = 30
    static let transitionInterval: TimeInterval = 0.25

    private var taskID: String?
    private var responseRevision: UInt64?
    private var responseMessageID: UUID?
    private var trackedTurnID: String?
    private var messages: [ConversationDisplayMessage] = []
    private(set) var liveStatus: ConversationDisplayMessage?

    mutating func requestLatestDismissal(at now: Date) -> Bool {
        guard
            liveStatus == nil,
            let index = messages.indices.last,
            messages[index].finalizedAt != nil,
            messages[index].dismissedAt == nil
        else { return false }
        messages[index].dismissedAt = now
        return true
    }

    mutating func cancelLatestDismissal() -> Bool {
        guard
            let index = messages.indices.last,
            messages[index].dismissedAt != nil
        else { return false }
        messages[index].dismissedAt = nil
        return true
    }
}
```

When materializing a new response, replace `messages.append(message)` and `trimToResponseLimit()` with `messages = [message]`. Compute visible opacity as `max(0, 1 - age / dismissalDuration)`, purge at 30 seconds, and return `min(now + 0.25, dismissal end)` from `nextTransition(after:)`. Duplicate dismissal requests must leave the original timestamp unchanged.

In `ConversationSurfaceModel.swift`, add:

```swift
func dismissLatestReply() {
    guard projection.requestLatestDismissal(at: scheduler.now) else { return }
    refresh()
}

func restoreLatestReply() {
    guard projection.cancelLatestDismissal() else { return }
    refresh()
}
```

Have `activate()` call `restoreLatestReply()` before entering `.composing`. In `refresh()`, set `messages = []` while `projection.liveStatus` is non-nil; otherwise publish the projection's single visible response.

- [ ] **Step 4: Run focused tests and verify GREEN**

Run the Step 2 command again.

Expected: all projection and surface-model tests pass; no test expects more than one retained response.

- [ ] **Step 5: Commit Task 1**

```bash
git add DesktopPet/Conversation/ConversationProjection.swift \
  DesktopPet/Conversation/ConversationSurfaceModel.swift \
  DesktopPetTests/ConversationProjectionTests.swift \
  DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "feat: retain one dismissible reply"
```

---

### Task 2: Persist and expose the reply setting

**Files:**
- Modify: `DesktopPet/Session/PetPreferences.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPet/UI/PetRootView.swift`
- Modify: `DesktopPetTests/PetPreferencesTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`

**Interfaces:**
- Consumes: existing `PetPreferencesStoring`, `UserDefaultsPetPreferencesStore`, and `PetRootView` session observation.
- Produces: `PetPreferences.keepsLatestReplyVisible`, `PetSession.keepsLatestReplyVisible`, and `PetSession.setKeepsLatestReplyVisible(_:)`.

- [ ] **Step 1: Add failing preference and session tests**

Extend `PetPreferencesTests`:

```swift
func testLatestReplyPersistenceDefaultsOnAndRoundTripsOff() throws {
    let suiteName = "DesktopPetTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = UserDefaultsPetPreferencesStore(defaults: defaults)

    XCTAssertTrue(store.load().keepsLatestReplyVisible)
    var preferences = store.load()
    preferences.keepsLatestReplyVisible = false
    store.save(preferences)
    XCTAssertFalse(store.load().keepsLatestReplyVisible)
}
```

Extend `PetSessionTests`:

```swift
func testLatestReplyPersistencePublishesAndSavesImmediately() {
    let store = InMemoryPetPreferencesStore()
    let session = PetSession(
        serviceFactory: { FakeCodexService() },
        preferencesStore: store
    )

    XCTAssertTrue(session.keepsLatestReplyVisible)
    session.setKeepsLatestReplyVisible(false)
    XCTAssertFalse(session.keepsLatestReplyVisible)
    XCTAssertFalse(store.load().keepsLatestReplyVisible)
}
```

Extend `PetPanelLayoutTests` with a direct check of the binding used by the toggle:

```swift
func testLatestReplyPersistenceBindingReflectsAndUpdatesSession() {
    let session = makePanelSession()
    let view = PetRootView(
        session: session,
        characterSettings: CharacterSettingsModel(),
        onCollapseChanged: { _ in }
    )

    XCTAssertTrue(view.latestReplyPersistenceSelection.wrappedValue)
    view.latestReplyPersistenceSelection.wrappedValue = false
    XCTAssertFalse(session.keepsLatestReplyVisible)
}
```

- [ ] **Step 2: Run preference tests and verify RED**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' \
  -only-testing:DesktopPetTests/PetPreferencesTests \
  -only-testing:DesktopPetTests/PetSessionTests/testLatestReplyPersistencePublishesAndSavesImmediately \
  -only-testing:DesktopPetTests/PetPanelLayoutTests/testLatestReplyPersistenceBindingReflectsAndUpdatesSession
```

Expected: FAIL because the preference and session API do not exist.

- [ ] **Step 3: Add the persisted setting and native toggle**

Add `keepsLatestReplyVisible: Bool = true` to `PetPreferences` and its initializer. In `UserDefaultsPetPreferencesStore`, add key `pet.keepsLatestReplyVisible`, load it with `(defaults.object(forKey:) as? Bool) ?? true`, and save it with `defaults.set`.

In `PetSession`, publish the loaded value and save changes immediately:

```swift
@Published private(set) var keepsLatestReplyVisible: Bool

// In init:
keepsLatestReplyVisible = preferences.keepsLatestReplyVisible

func setKeepsLatestReplyVisible(_ enabled: Bool) {
    guard keepsLatestReplyVisible != enabled else { return }
    keepsLatestReplyVisible = enabled
    preferences.keepsLatestReplyVisible = enabled
    preferencesStore.save(preferences)
}
```

At the bottom of `PetRootView.taskSection`, add:

```swift
Divider()

Toggle("Keep Latest Reply Visible", isOn: latestReplyPersistenceSelection)
    .toggleStyle(.switch)
    .controlSize(.small)
    .help("Keep the completed reply visible after leaving the conversation.")
```

Add the binding beside the existing selection bindings:

```swift
var latestReplyPersistenceSelection: Binding<Bool> {
    Binding(
        get: { session.keepsLatestReplyVisible },
        set: { session.setKeepsLatestReplyVisible($0) }
    )
}
```

- [ ] **Step 4: Run focused tests and verify GREEN**

Run the Step 2 command and then build the app:

```bash
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS'
```

Expected: preference tests pass and the Settings toggle compiles.

- [ ] **Step 5: Commit Task 2**

```bash
git add DesktopPet/Session/PetPreferences.swift DesktopPet/Session/PetSession.swift \
  DesktopPet/UI/PetRootView.swift DesktopPetTests/PetPreferencesTests.swift \
  DesktopPetTests/PetSessionTests.swift DesktopPetTests/PetPanelLayoutTests.swift
git commit -m "feat: add latest reply persistence setting"
```

---

### Task 3: Wire genuine focus loss, update documentation, and verify

**Files:**
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift`
- Modify: `docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md`
- Modify: `docs/superpowers/specs/2026-07-17-tight-character-framing-conversation-overlap-design.md`
- Modify: `docs/superpowers/plans/2026-07-18-single-reply-persistence.md`

**Interfaces:**
- Consumes: `PetSession.keepsLatestReplyVisible`, `ConversationSurfaceModel.dismissLatestReply()`, `restoreLatestReply()`, and existing AppKit focus-loss notifications.
- Produces: focus-loss-only dismissal wiring and `ConversationPanelSurfaceSnapshot.latestReplyIsDismissing` for deterministic integration tests.

- [ ] **Step 1: Add failing controller integration tests**

Extend `ConversationPanelSurfaceSnapshot` expectations and add tests that:

```swift
func testCompletedReplyBeginsDismissalOnFocusLossOnlyWhenPersistenceIsOff() async throws {
    let service = ConversationPanelTestService(startedThreadIDs: ["task"])
    let session = makeConversationPanelSession(
        service: service,
        keepsLatestReplyVisible: false
    )
    await session.connect()
    session.composerText = "Start"
    let started = await session.send()
    XCTAssertTrue(started)
    await service.emit(.agentDelta(
        threadId: "task",
        turnId: "turn",
        itemId: "message",
        delta: "Completed reply."
    ))
    await service.emit(.turnCompleted(
        threadId: "task",
        turnId: "turn",
        status: .completed,
        message: nil
    ))
    let existingPanels = Set(
        NSApp.windows.compactMap { window in
            (window as? ConversationPanel).map(ObjectIdentifier.init)
        }
    )
    let controller = ConversationPanelController(session: session)
    defer { controller.dispose() }
    let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
            !existingPanels.contains(ObjectIdentifier($0))
        }
    )
    controller.activateFromCharacter()

    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: panel
    )

    XCTAssertTrue(controller.surfaceSnapshot.latestReplyIsDismissing)
}
```

Add a private test fixture helper to keep each companion test focused:

```swift
private func makeReplyFixture(
    keepsLatestReplyVisible: Bool,
    complete: Bool = true
) async throws -> (
    session: PetSession,
    controller: ConversationPanelController,
    panel: ConversationPanel
) {
    let service = ConversationPanelTestService(startedThreadIDs: ["task"])
    let session = makeConversationPanelSession(
        service: service,
        keepsLatestReplyVisible: keepsLatestReplyVisible
    )
    await session.connect()
    session.composerText = "Start"
    let started = await session.send()
    XCTAssertTrue(started)
    await service.emit(.agentDelta(
        threadId: "task",
        turnId: "turn",
        itemId: "message",
        delta: "Reply."
    ))
    if complete {
        await service.emit(.turnCompleted(
            threadId: "task",
            turnId: "turn",
            status: .completed,
            message: nil
        ))
    }
    let existingPanels = Set(
        NSApp.windows.compactMap { window in
            (window as? ConversationPanel).map(ObjectIdentifier.init)
        }
    )
    let controller = ConversationPanelController(session: session)
    let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
            !existingPanels.contains(ObjectIdentifier($0))
        }
    )
    controller.activateFromCharacter()
    return (session, controller, panel)
}
```

Add these separate tests:

```swift
func testPersistenceOnPreventsFocusLossDismissal() async throws {
    let fixture = try await makeReplyFixture(keepsLatestReplyVisible: true)
    defer { fixture.controller.dispose() }
    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: fixture.panel
    )
    XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
}

func testStreamingReplyDoesNotDismissOnFocusLoss() async throws {
    let fixture = try await makeReplyFixture(
        keepsLatestReplyVisible: false,
        complete: false
    )
    defer { fixture.controller.dispose() }
    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: fixture.panel
    )
    XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
}

func testExplicitCollapseDoesNotDismissCompletedReply() async throws {
    let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
    defer { fixture.controller.dispose() }
    fixture.controller.collapse()
    XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
}

func testReopeningConversationCancelsDismissal() async throws {
    let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
    defer { fixture.controller.dispose() }
    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: fixture.panel
    )
    XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    fixture.controller.activateFromCharacter()
    XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
}

func testEnablingPersistenceCancelsDismissal() async throws {
    let fixture = try await makeReplyFixture(keepsLatestReplyVisible: false)
    defer { fixture.controller.dispose() }
    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: fixture.panel
    )
    XCTAssertTrue(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
    fixture.session.setKeepsLatestReplyVisible(true)
    XCTAssertFalse(fixture.controller.surfaceSnapshot.latestReplyIsDismissing)
}
```

- [ ] **Step 2: Run controller tests and verify RED**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: FAIL because the snapshot and focus-loss dismissal wiring do not exist.

- [ ] **Step 3: Implement focus-loss-only controller wiring**

Extend the snapshot without exposing reply text:

```swift
struct ConversationPanelSurfaceSnapshot: Equatable {
    let state: ConversationSurfaceState
    let isStopEnabled: Bool
    let latestReplyIsDismissing: Bool
}
```

Populate it from `model.messages.last?.dismissedAt != nil`. Refactor collapse ordering so `model.collapse()` runs before a programmatic `panel.resignKey()`. This makes the existing notification guard ignore programmatic Escape/Settings collapse because the model is already passive.

Add a narrow focus-loss path:

```swift
private func collapseFromFocusLoss() {
    guard !disposed, model.state == .composing || model.state == .waiting else { return }
    collapseSurface(resignKey: false)
    guard !session.keepsLatestReplyVisible else { return }
    model.dismissLatestReply()
    updatePanelPresentation()
}
```

Both `NSWindow.didResignKeyNotification` and `NSApplication.didResignActiveNotification` call this helper. Public `collapse()` calls the shared surface-collapse helper with `resignKey: true` and never requests dismissal.

Observe `session.$keepsLatestReplyVisible`; when it becomes `true`, call `model.restoreLatestReply()` and update panel presentation. `activateFromCharacter()` already calls `model.activate()`, which cancels dismissal through Task 1.

Update `makeConversationPanelSession` to accept `keepsLatestReplyVisible: Bool = true` and pass it into `PetPreferences`.

- [ ] **Step 4: Run focused conversation and preference tests**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/PetPreferencesTests
```

Expected: all selected tests pass with no unexpected warnings or failures.

- [ ] **Step 5: Update the existing conversation design documentation**

Amend the two earlier conversation specs so they no longer claim two retained replies or supersession-only fading. Point their retention sections to `2026-07-18-single-reply-persistence-design.md` and summarize the current contract:

```markdown
The passive surface retains one assistant reply. Live status temporarily occupies
that slot without deleting the reply. The latest reply persists by default; when
the persisted setting is disabled, a completed reply begins an immediate linear
30-second fade after genuine conversation focus loss. Reopening cancels the fade.
```

Mark all checkboxes in this implementation plan complete after the corresponding evidence exists.

- [ ] **Step 6: Run full verification**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS'
(cd Character && npm run check)
git diff --check
git status --short --branch
```

Expected: all macOS and Character tests pass, typecheck/build/embedded freshness pass, diff check prints nothing, and only the intended documentation/plan files remain for the final commit.

- [ ] **Step 7: Commit Task 3**

```bash
git add DesktopPet/Conversation/ConversationPanelController.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md \
  docs/superpowers/specs/2026-07-17-tight-character-framing-conversation-overlap-design.md \
  docs/superpowers/plans/2026-07-18-single-reply-persistence.md
git commit -m "feat: fade completed reply after focus loss"
```

- [ ] **Step 8: Review the final range**

Review from design commit `56a79eb` through `HEAD` for specification compliance first, then code quality. Reject controller timers, response persistence, duplicate preference state, fade-clock resets, late callback resurrection, or any path that dismisses active Thinking/Working content.
