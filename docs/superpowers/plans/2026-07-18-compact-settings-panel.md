# Compact Settings Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the fixed, permanently expanded Settings panel with a fitted 300-point accordion that occupies the conversation surface's visual slot without coupling their internal lifecycles.

**Architecture:** Keep `PetPanelController` and `ConversationPanelController` independent. Share only surface geometry, let `PetRootView` own one session-local accordion selection, and have `CharacterCoordinator` suppress conversation presentation while Settings is visible. Existing session and character models remain the only sources of control state.

**Tech Stack:** Swift 6, SwiftUI, AppKit `NSPanel`/`NSHostingController`, Combine, XCTest, existing Character TypeScript/Vite verification.

## Global Constraints

- Use one shared width of exactly 300 points for conversation and Settings.
- Cap Settings at exactly 420 points and the available screen height; do not retain a large minimum height.
- Default Task, Character, and Activity to collapsed and allow at most one to be expanded.
- Keep all existing controls, attention handling, response selection, diagnostics, persistence, accessibility, and outside-dismissal behavior.
- Keep Settings and conversation as separate panels and controllers.
- Right-click remains an idempotent Settings open, not a new toggle lifecycle.
- Add no dependency, renderer change, persistence format, or new preference.
- Do not add per-section heights, avatar/display-specific offsets, delayed resize workarounds, or copied form/conversation state.

---

### Task 1: Shared Surface Metrics and Accordion State

**Files:**
- Create: `DesktopPet/UI/PetSurfaceMetrics.swift`
- Modify: `DesktopPet/UI/PetPanel.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Test: `DesktopPetTests/PetPanelLayoutTests.swift`
- Test: `DesktopPetTests/ConversationPanelTests.swift`

**Interfaces:**
- Produces: `PetSurfaceMetrics.width`, `maximumHeight`, `minimumHeight`, and `visibleInset`.
- Produces: `PetPanelDisclosure`, `PetPanelViewState`, and `PetPanelSummary`.
- Consumes: existing `CharacterAvatar`, `CharacterScale`, and plain session-derived strings only.

- [ ] **Step 1: Add failing tests for the one-open-section invariant and summaries**

Replace the obsolete section-list test in `PetPanelLayoutTests` and add metric coverage:

```swift
func testDisclosureStateStartsCollapsedAndKeepsOnlyOneSectionOpen() {
    var state = PetPanelViewState()

    XCTAssertNil(state.expandedSection)

    state.setExpanded(.task, true)
    XCTAssertEqual(state.expandedSection, .task)

    state.setExpanded(.character, true)
    XCTAssertEqual(state.expandedSection, .character)

    state.setExpanded(.task, false)
    XCTAssertEqual(state.expandedSection, .character)

    state.setExpanded(.character, false)
    XCTAssertNil(state.expandedSection)
}

func testCollapsedSummariesAreCompactAndDerived() {
    XCTAssertEqual(
        PetPanelSummary.task(folderPath: "/Users/pet/desktop-pet", model: "gpt-5"),
        "desktop-pet · gpt-5"
    )
    XCTAssertEqual(
        PetPanelSummary.task(folderPath: nil, model: nil),
        "No workspace · Default"
    )
    XCTAssertEqual(
        PetPanelSummary.character(avatar: .female, scale: .medium),
        "Female · Medium"
    )
    XCTAssertEqual(PetPanelSummary.activity(itemCount: 0, status: "Ready"), "Ready")
    XCTAssertEqual(PetPanelSummary.activity(itemCount: 1, status: "Ready"), "1 item")
    XCTAssertEqual(PetPanelSummary.activity(itemCount: 3, status: "Ready"), "3 items")
}

func testConversationUsesSharedFloatingSurfaceMetrics() {
    XCTAssertEqual(ConversationPanelController.preferredWidth, PetSurfaceMetrics.width)
    XCTAssertEqual(ConversationPanelController.maximumHeight, PetSurfaceMetrics.maximumHeight)
}
```

- [ ] **Step 2: Run focused tests and confirm the new contracts fail to compile**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -only-testing:DesktopPetTests/PetPanelLayoutTests -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: FAIL because `PetSurfaceMetrics`, `PetPanelDisclosure`, `PetPanelSummary`, and the new expansion API do not exist.

- [ ] **Step 3: Add the shared metrics and pure presentation state**

Create `DesktopPet/UI/PetSurfaceMetrics.swift`:

```swift
import AppKit

enum PetSurfaceMetrics {
    static let width: CGFloat = 300
    static let maximumHeight: CGFloat = 420
    static let minimumHeight: CGFloat = 44
    static let visibleInset: CGFloat = 12
}
```

Replace the old `PetPanelSection`/`PetPanelViewState` declarations at the top of `PetPanel.swift` with:

```swift
enum PetPanelDisclosure: Equatable, Sendable {
    case task
    case character
    case activity
}

struct PetPanelViewState: Equatable, Sendable {
    private(set) var expandedSection: PetPanelDisclosure? = nil

    mutating func setExpanded(_ section: PetPanelDisclosure, _ expanded: Bool) {
        if expanded {
            expandedSection = section
        } else if expandedSection == section {
            expandedSection = nil
        }
    }

    func isExpanded(_ section: PetPanelDisclosure) -> Bool {
        expandedSection == section
    }
}

enum PetPanelSummary {
    static func task(folderPath: String?, model: String?) -> String {
        let workspace: String
        if let folderPath, !folderPath.isEmpty {
            let component = URL(fileURLWithPath: folderPath).lastPathComponent
            workspace = component.isEmpty ? folderPath : component
        } else {
            workspace = "No workspace"
        }
        let modelName = model.flatMap { $0.isEmpty ? nil : $0 } ?? "Default"
        return "\(workspace) · \(modelName)"
    }

    static func character(avatar: CharacterAvatar, scale: CharacterScale) -> String {
        "\(avatar.rawValue.capitalized) · \(scale.rawValue.capitalized)"
    }

    static func activity(itemCount: Int, status: String) -> String {
        guard itemCount > 0 else { return status }
        return itemCount == 1 ? "1 item" : "\(itemCount) items"
    }
}
```

Keep `PetPanelSummary` free of `PetSession` and `CharacterSettingsModel` references so it remains a pure projection.

- [ ] **Step 4: Point conversation geometry at the shared metrics**

In `ConversationPanelController`, retain the public aliases used by tests and replace their literals:

```swift
static let preferredWidth = PetSurfaceMetrics.width
static let maximumHeight = PetSurfaceMetrics.maximumHeight
```

In `ConversationSurfaceView`, replace `.frame(width: 300)` with:

```swift
.frame(width: PetSurfaceMetrics.width)
```

- [ ] **Step 5: Run focused tests and verify they pass**

Run the command from Step 2.

Expected: PASS for both `PetPanelLayoutTests` and `ConversationPanelTests`.

- [ ] **Step 6: Commit the shared presentation foundation**

```bash
git add DesktopPet/UI/PetSurfaceMetrics.swift DesktopPet/UI/PetPanel.swift DesktopPet/Conversation/ConversationPanelController.swift DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/PetPanelLayoutTests.swift DesktopPetTests/ConversationPanelTests.swift
git commit -m "refactor: share compact panel presentation state"
```

---

### Task 2: Compact Accordion UI and Dynamic Panel Fitting

**Files:**
- Modify: `DesktopPet/UI/PetRootView.swift`
- Modify: `DesktopPet/UI/PetPanel.swift`
- Modify: `DesktopPet/Character/CharacterPlacement.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`
- Modify: `DesktopPetTests/CharacterPreferencesTests.swift`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift`

**Interfaces:**
- Consumes: `PetSurfaceMetrics`, `PetPanelViewState`, `PetPanelDisclosure`, and `PetPanelSummary` from Task 1.
- Produces: `PetPanelGeometry.size(contentHeight:visibleFrame:) -> NSSize`.
- Produces: `PetPanelController.setAnchor(characterFrame:visibleFrame:)` and content-height-driven refitting.
- Produces: `PetRootView.onContentHeightChange: (CGFloat) -> Void`.

- [ ] **Step 1: Add failing geometry tests for short, tall, and small-screen content**

Replace `testGeometryClampsSizeAndOriginInsideVisibleInset` in `PetPanelLayoutTests` with:

```swift
func testGeometryFitsShortContentAndClampsTallContent() {
    let visible = NSRect(x: 0, y: 0, width: 800, height: 700)

    XCTAssertEqual(
        PetPanelGeometry.size(contentHeight: 188, visibleFrame: visible),
        NSSize(width: 300, height: 188)
    )
    XCTAssertEqual(
        PetPanelGeometry.size(contentHeight: 900, visibleFrame: visible),
        NSSize(width: 300, height: 420)
    )
}

func testGeometryHonorsMinimumAndSmallScreenVisibleInsets() {
    XCTAssertEqual(
        PetPanelGeometry.size(
            contentHeight: 0,
            visibleFrame: NSRect(x: 0, y: 0, width: 240, height: 200)
        ),
        NSSize(width: 216, height: 44)
    )
    XCTAssertEqual(
        PetPanelGeometry.size(
            contentHeight: 900,
            visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 300)
        ),
        NSSize(width: 300, height: 276)
    )
}
```

In `CharacterPreferencesTests`, replace the side-panel portion of `testResetAndPanelPlacementUseExactOffsetsSizeGapAndSide` with a shared-slot assertion:

```swift
func testResetAndCompactSettingsPlacementUseSharedConversationAnchor() {
    let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
    XCTAssertEqual(
        CharacterPlacement.resetOrigin(
            size: CharacterScale.medium.windowSize,
            in: visible
        ),
        NSPoint(x: 1356, y: 600)
    )

    let character = NSRect(x: 100, y: 500, width: 220, height: 352)
    let placement = CharacterPlacement.conversationPlacement(
        surfaceSize: NSSize(width: 300, height: 188),
        characterFrame: character,
        visibleFrame: visible
    )

    XCTAssertEqual(placement.side, .above)
    XCTAssertEqual(placement.frame.size, NSSize(width: 300, height: 188))
    XCTAssertEqual(placement.frame.midX, character.midX)
}
```

Remove `XCTAssertEqual(PetPanelController.panelSize, CharacterPlacement.panelSize)` from `CharacterInteractionTests`; those fixed-size APIs are intentionally being deleted.

- [ ] **Step 2: Run focused tests and verify the new fitted-size API fails**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -only-testing:DesktopPetTests/PetPanelLayoutTests -only-testing:DesktopPetTests/CharacterPreferencesTests -only-testing:DesktopPetTests/CharacterInteractionTests
```

Expected: FAIL because `PetPanelGeometry.size(contentHeight:visibleFrame:)` does not exist and the legacy Settings placement still uses 420×640 side geometry.

- [ ] **Step 3: Implement one general fitted-size policy**

Replace `PetPanelGeometry.frame` in `PetPanel.swift` with:

```swift
enum PetPanelGeometry {
    static func size(contentHeight: CGFloat, visibleFrame: NSRect) -> NSSize {
        let usable = visibleFrame.insetBy(
            dx: PetSurfaceMetrics.visibleInset,
            dy: PetSurfaceMetrics.visibleInset
        )
        return NSSize(
            width: min(PetSurfaceMetrics.width, max(usable.width, 0)),
            height: min(
                max(contentHeight, PetSurfaceMetrics.minimumHeight),
                min(PetSurfaceMetrics.maximumHeight, max(usable.height, 0))
            )
        )
    }
}
```

This is the only Settings height-clamping function. Do not add section-specific branches.

- [ ] **Step 4: Rebuild `PetRootView` as a measured compact accordion**

Replace `activityExpanded` with:

```swift
@State private var panelState = PetPanelViewState()
let onContentHeightChange: (CGFloat) -> Void
```

Declare `onContentHeightChange` immediately after `onCollapseChanged`. Update the direct `PetRootView` construction in `testLatestReplyPersistenceBindingReflectsAndUpdatesSession` to pass `onContentHeightChange: { _ in }`. Keep the callback explicit at every construction site so measurement ownership is visible.

Use one vertically scrolling measured content stack:

```swift
var body: some View {
    ScrollView(.vertical) {
        VStack(spacing: 0) {
            compactHeader

            if !session.pendingRequests.isEmpty {
                Divider().opacity(0.55)
                attentionContent
                    .padding(12)
            }

            Divider().opacity(0.55)
            disclosureSection(
                .task,
                title: "Task",
                systemImage: "bubble.left.and.bubble.right",
                summary: PetPanelSummary.task(
                    folderPath: session.selectedFolderPath,
                    model: session.effectiveModel
                )
            ) {
                taskContent
            }

            Divider().opacity(0.55)
            disclosureSection(
                .character,
                title: "Character",
                systemImage: "person.crop.circle",
                summary: PetPanelSummary.character(
                    avatar: characterSettings.state.avatar,
                    scale: characterSettings.state.scale
                )
            ) {
                characterContent
            }

            Divider().opacity(0.55)
            disclosureSection(
                .activity,
                title: "Activity",
                systemImage: "waveform.path.ecg",
                summary: PetPanelSummary.activity(
                    itemCount: activityCount,
                    status: statusText
                )
            ) {
                activityContent
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PetPanelContentHeightPreferenceKey.self,
                    value: proxy.size.height
                )
            }
        }
    }
    .frame(width: PetSurfaceMetrics.width)
    .background(panelBackground)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(.primary.opacity(0.1), lineWidth: 0.5)
    }
    .onPreferenceChange(PetPanelContentHeightPreferenceKey.self) { height in
        guard height.isFinite, height > 0 else { return }
        onContentHeightChange(height)
    }
    .onChange(of: session.isCollapsed) { _, value in
        onCollapseChanged(value)
    }
}
```

Define the measurement key at file scope:

```swift
private struct PetPanelContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
```

Add the disclosure binding and row builder:

```swift
private func expansionBinding(for section: PetPanelDisclosure) -> Binding<Bool> {
    Binding(
        get: { panelState.isExpanded(section) },
        set: { panelState.setExpanded(section, $0) }
    )
}

private func disclosureSection<Content: View>(
    _ section: PetPanelDisclosure,
    title: String,
    systemImage: String,
    summary: String,
    @ViewBuilder content: () -> Content
) -> some View {
    DisclosureGroup(isExpanded: expansionBinding(for: section)) {
        content()
            .padding(.top, 10)
    } label: {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel(summary)
        }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
}
```

Extract the existing inner bodies into `attentionContent`, `taskContent`, `characterContent`, and `activityContent` without changing their bindings or actions. Apply these exact presentation changes:

- Remove every `ControlCenterSection` wrapper and delete `ControlCenterSection`.
- Replace the 42-point avatar header and footer with a compact header containing the Desktop Pet title, status dot/text, conditional Reconnect, Close, and Quit controls.
- Keep Folder, Recent, New, model, approvals, explanation, resumed context, and Keep Latest Reply Visible inside `taskContent`.
- Keep avatar and size segmented pickers full width.
- Replace the two-column Character switch grid with four single `HStack` rows using `Spacer()` and trailing small switch toggles.
- Keep Reset Position and conditional Retry Character unchanged.
- Remove Activity's nested `DisclosureGroup`; its current response, activity rows, notices, and diagnostics become `activityContent`.
- Add `diagnosticRow("Codex", "v\(session.connectionInfo?.codexVersion ?? "—")")` inside diagnostics.
- Delete the permanent footer after its connection status, Reconnect, and version information have moved to the header or Activity.

Use this compact header structure:

```swift
private var compactHeader: some View {
    HStack(spacing: 8) {
        Image(systemName: "pawprint.fill")
            .foregroundStyle(.secondary)

        VStack(alignment: .leading, spacing: 1) {
            Text("Desktop Pet")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 5) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }

        Spacer(minLength: 6)

        if session.connectionState == .disconnected || session.connectionState == .failed {
            Button {
                Task { await session.reconnect() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(session.isTurnActive || session.isSubmittingInput)
            .help("Reconnect")
            .accessibilityLabel("Reconnect")
        }

        Button {
            session.setCollapsed(true)
        } label: {
            Image(systemName: "xmark")
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .disabled(!session.pendingRequests.isEmpty)
        .help(session.pendingRequests.isEmpty ? "Close Settings" : "Resolve attention first")
        .accessibilityLabel("Close Settings")

        Button {
            NSApplication.shared.terminate(nil)
        } label: {
            Image(systemName: "power")
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help("Quit Desktop Pet")
        .accessibilityLabel("Quit Desktop Pet")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
}
```

Keep the existing Reduce Transparency material selection in a `panelBackground` computed view.

```swift
private var panelBackground: some View {
    RoundedRectangle(cornerRadius: 14, style: .continuous)
        .fill(
            reduceTransparency
                ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                : AnyShapeStyle(.ultraThickMaterial)
        )
}
```

- [ ] **Step 5: Make `PetPanelController` fit and anchor measured content**

Remove `panelSize`, `setFrame(_:visibleFrame:)`, and the fixed 420×640 construction. Add:

```swift
private var desiredContentHeight = PetSurfaceMetrics.minimumHeight
private var anchor: (characterFrame: NSRect, visibleFrame: NSRect)?
private var hostingController: NSHostingController<PetRootView>!
```

Construct the panel at the minimum size and pass the measurement callback:

```swift
panel = PetPanel(
    contentRect: NSRect(
        origin: .zero,
        size: NSSize(
            width: PetSurfaceMetrics.width,
            height: PetSurfaceMetrics.minimumHeight
        )
    ),
    styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
    backing: .buffered,
    defer: false
)

hostingController = NSHostingController(
    rootView: PetRootView(
        session: session,
        characterSettings: characterSettings,
        onCollapseChanged: { [weak self] collapsed in
            self?.setVisibility(collapsed: collapsed)
        },
        onContentHeightChange: { [weak self] height in
            self?.updateContentHeight(height)
        }
    )
)
panel.contentViewController = hostingController
```

Add the general refit path:

```swift
func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
    anchor = (characterFrame, visibleFrame)
    refitAndPosition()
}

private func updateContentHeight(_ height: CGFloat) {
    guard height.isFinite, height > 0, desiredContentHeight != height else { return }
    desiredContentHeight = height
    refitAndPosition()
}

private func measureInitialContentIfNeeded() {
    guard desiredContentHeight == PetSurfaceMetrics.minimumHeight else { return }
    hostingController.view.layoutSubtreeIfNeeded()
    let fitting = hostingController.sizeThatFits(
        in: NSSize(
            width: PetSurfaceMetrics.width,
            height: .greatestFiniteMagnitude
        )
    )
    guard fitting.height.isFinite, fitting.height > 0 else { return }
    desiredContentHeight = fitting.height
}

private func refitAndPosition() {
    let fallbackVisibleFrame = NSScreen.main?.visibleFrame
        ?? NSRect(x: 0, y: 0, width: 324, height: 444)
    let visibleFrame = anchor?.visibleFrame ?? fallbackVisibleFrame
    let size = PetPanelGeometry.size(
        contentHeight: desiredContentHeight,
        visibleFrame: visibleFrame
    )
    guard let anchor else {
        panel.setContentSize(size)
        return
    }
    let placement = CharacterPlacement.conversationPlacement(
        surfaceSize: size,
        characterFrame: anchor.characterFrame,
        visibleFrame: anchor.visibleFrame
    )
    panel.setFrame(placement.frame, display: panel.isVisible)
}
```

Call `measureInitialContentIfNeeded()` and then `refitAndPosition()` before each open/order-front operation so first presentation never flashes at the minimum or an obsolete size. Later content changes continue using the measured preference callback; do not poll or dispatch delayed fitting work.

- [ ] **Step 6: Move Settings onto the conversation anchor and delete legacy side geometry**

In `CharacterCoordinator.positionPetPanel`, replace `CharacterPlacement.panelPlacement` and `setFrame` with:

```swift
petPanelController.setAnchor(
    characterFrame: characterPanel.frame,
    visibleFrame: screen.visibleFrame
)
if panelSide != nil {
    panelSide = nil
    if publishConfiguration {
        publishCurrentConfiguration()
    }
}
```

Delete `CharacterPanelPlacement`, `CharacterPlacement.panelSize`, `panelGap`, and `panelPlacement(characterFrame:visibleFrame:)`. Keep the character protocol's `CharacterPanelSide` support intact; this task does not change the renderer protocol.

- [ ] **Step 7: Run focused tests and verify the compact layout compiles and passes**

Run the command from Step 2.

Expected: PASS for panel layout, character placement, and interaction tests.

- [ ] **Step 8: Commit the fitted compact Settings UI**

```bash
git add DesktopPet/UI/PetRootView.swift DesktopPet/UI/PetPanel.swift DesktopPet/Character/CharacterPlacement.swift DesktopPet/Character/CharacterCoordinator.swift DesktopPetTests/PetPanelLayoutTests.swift DesktopPetTests/CharacterPreferencesTests.swift DesktopPetTests/CharacterInteractionTests.swift
git commit -m "feat: fit settings into compact accordion"
```

---

### Task 3: Mutually Exclusive Chat and Settings Presentation

**Files:**
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/UI/PetPanel.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`
- Modify: `docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md`

**Interfaces:**
- Produces: `CharacterConversationControlling.setSettingsPresented(_:)`.
- Produces: `ConversationPanelController.isVisible` for controller state inspection.
- Produces: `PetPanelController.dismissForConversation() -> Bool`.
- Consumes: the existing `session.$isCollapsed` stream as the authoritative Settings visibility state.

- [ ] **Step 1: Add failing controller tests for suppression and safe switching**

Add to `ConversationPanelTests`:

```swift
func testSettingsPresentationHidesConversationWithoutMutatingSurfaceState() {
    let service = ConversationPanelTestService(startedThreadIDs: [])
    let session = makeConversationPanelSession(service: service)
    let controller = ConversationPanelController(session: session)
    defer { controller.dispose() }

    controller.activateFromCharacter()
    XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
    XCTAssertTrue(controller.isVisible)

    controller.setSettingsPresented(true)
    XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
    XCTAssertFalse(controller.isVisible)

    controller.setSettingsPresented(true)
    XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
    XCTAssertFalse(controller.isVisible)

    controller.setSettingsPresented(false)
    XCTAssertEqual(controller.surfaceSnapshot.state, .composing)
    XCTAssertTrue(controller.isVisible)
}
```

Add to `PetPanelLayoutTests`:

```swift
func testDismissForConversationClosesOrdinarySettings() {
    let session = makePanelSession()
    let controller = PetPanelController(
        session: session,
        characterSettings: CharacterSettingsModel()
    )
    controller.open(activate: false)

    XCTAssertTrue(controller.dismissForConversation())
    XCTAssertTrue(session.isCollapsed)
    XCTAssertFalse(controller.isVisible)
}

func testDismissForConversationRefusesUnresolvedAttention() async {
    let session = makePanelSession()
    await session.connect()
    session.receive(
        .pendingRequest(
            PendingServerRequest(
                id: .integer(2),
                method: "item/commandExecution/requestApproval",
                params: .object([
                    "threadId": .string("panel-test-thread"),
                    "turnId": .string("attention-turn"),
                    "command": .string("pwd"),
                ])
            )
        )
    )
    let controller = PetPanelController(
        session: session,
        characterSettings: CharacterSettingsModel()
    )
    controller.presentForPendingRequest()

    XCTAssertFalse(controller.dismissForConversation())
    XCTAssertFalse(session.isCollapsed)
    XCTAssertTrue(controller.isVisible)
}
```

- [ ] **Step 2: Run focused tests and verify the visibility contracts fail**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -only-testing:DesktopPetTests/ConversationPanelTests -only-testing:DesktopPetTests/PetPanelLayoutTests
```

Expected: FAIL because conversation suppression, visibility inspection, and safe Settings dismissal do not exist.

- [ ] **Step 3: Add idempotent Settings suppression to conversation**

Extend `CharacterConversationControlling`:

```swift
func setSettingsPresented(_ presented: Bool)
```

Add to `ConversationPanelController`:

```swift
private var settingsPresented = false

var isVisible: Bool {
    !disposed && panel?.isVisible == true
}

func setSettingsPresented(_ presented: Bool) {
    guard !disposed, settingsPresented != presented else { return }
    settingsPresented = presented
    updatePanelPresentation()
}
```

At the beginning of `updatePanelPresentation`, before switching on model state, add:

```swift
guard !settingsPresented else {
    panel.makeFirstResponder(nil)
    panel.orderOut(nil)
    return
}
```

Also add `!settingsPresented` to the guard at the start of `collapseFromFocusLoss()`. Ordering out a key conversation panel for the internal Settings handoff can emit `didResignKey`; that notification must not collapse the model. Do not mutate `ConversationSurfaceModel`, draft text, waiting ownership, or reply dismissal from `setSettingsPresented`.

- [ ] **Step 4: Add one attention-safe Settings dismissal method**

Add to `PetPanelController`:

```swift
@discardableResult
func dismissForConversation() -> Bool {
    guard session.presentationState.pendingAttentionRequests.isEmpty else { return false }
    guard panel.isVisible else { return true }
    session.setCollapsed(true)
    panel.orderOut(nil)
    return true
}
```

Keep existing outside-dismissal guards and `open(activate:)` behavior unchanged.

- [ ] **Step 5: Wire the coordinator to the authoritative Settings visibility state**

Immediately after constructing the conversation controller in `configureShell`, initialize suppression:

```swift
conversationController = ConversationPanelController(session: session)
conversationController?.setSettingsPresented(!session.isCollapsed)
positionConversationPanel()
```

At the start of the existing `session.$isCollapsed.removeDuplicates().dropFirst()` sink, add:

```swift
self.conversationController?.setSettingsPresented(!collapsed)
```

Replace the left-click delegate body with:

```swift
func characterInteractionOverlayDidTogglePanel(_ overlay: CharacterInteractionOverlay) {
    if petPanelController.isVisible,
       !petPanelController.dismissForConversation()
    {
        return
    }
    conversationController?.activateFromCharacter()
}
```

Keep `openPetPanelFromUser` and attention presentation semantically unchanged: collapse conversation, position Settings, then open it. The `isCollapsed` publisher performs suppression, so do not add a second callback or timer.

- [ ] **Step 6: Update the older design document's supersession note**

Near the start of `docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md`, add:

```markdown
> Settings geometry, accordion hierarchy, and shared-slot presentation are superseded by [Compact Settings Panel Design](./2026-07-18-compact-settings-panel-design.md). Conversation projection and attention ownership in this document remain current.
```

Do not duplicate the new specification into the older document.

- [ ] **Step 7: Run focused interaction tests and verify they pass**

Run the command from Step 2, then:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -only-testing:DesktopPetTests/CharacterInteractionTests
```

Expected: PASS. Confirm suppression is idempotent, ordinary Settings can switch to chat, and attention blocks switching.

- [ ] **Step 8: Commit the shared-slot lifecycle**

```bash
git add DesktopPet/Conversation/ConversationPanelController.swift DesktopPet/UI/PetPanel.swift DesktopPet/Character/CharacterCoordinator.swift DesktopPetTests/ConversationPanelTests.swift DesktopPetTests/PetPanelLayoutTests.swift docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md
git commit -m "feat: replace chat visually with settings"
```

---

### Task 4: Final Verification and Manual UX Pass

**Files:**
- Modify only files required by failures found during this verification task.

**Interfaces:**
- Consumes: all prior task outputs.
- Produces: a clean, verified commit range with no unchecked requirements.

- [ ] **Step 1: Run the complete macOS suite**

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS'
```

Expected: `** TEST SUCCEEDED **` with zero failures.

- [ ] **Step 2: Run Character verification**

```bash
cd Character
npm run check
```

Expected: Vitest, typecheck, development build, production build, bundle verification, and embedded freshness checks all exit 0. The existing Vite large-chunk advisory is non-blocking.

- [ ] **Step 3: Run repository hygiene checks**

```bash
git diff --check 3b8cfad..HEAD
git status --short --branch
```

Expected: no whitespace errors and no uncommitted production/test/documentation changes.

- [ ] **Step 4: Perform the manual interaction pass**

Verify each item on a normal display and near a screen edge:

1. Right-click shows a narrow Settings surface in the same above/below slot as chat, without a size flash.
2. The resting panel shows only compact header plus collapsed Task, Character, and Activity rows.
3. Opening each section closes the previous section and refits without blank space.
4. Task and Character retain every control and remain usable at 300 points.
5. Long Activity and attention content stop growing at 420 points and scroll normally.
6. Left-click while Settings is visible returns directly to chat; an owned turn restores Thinking/Stop.
7. Outside click and application deactivation close ordinary Settings without focusing chat.
8. Pending attention remains visible and blocks Close and chat switching.
9. Moving the character and changing avatar size keeps Settings anchored and screen-clamped.
10. Reduce Transparency and Reduce Motion retain a stable native presentation.

- [ ] **Step 5: Commit only if verification required a correction**

Stage the exact correction files and their regression tests, then use a specific `fix:` commit message describing the observed failure. If no correction was needed, do not create an empty commit.
