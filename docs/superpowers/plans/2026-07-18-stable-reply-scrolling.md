# Stable Reply Scrolling Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make reply height and overflow deterministic, remove visible scrollbar churn and blank space, and preserve scrolling only for genuinely overflowing passive replies.

**Architecture:** Replace the height-dependent `ViewThatFits` branch with one intrinsically sized SwiftUI `ScrollView` capped at 120 points. Report measured content height through a preference so the AppKit controller can enable passive mouse handling without inspecting SwiftUI's transient native view tree. Animate message identity and opacity, not streamed text.

**Tech Stack:** Swift 6, SwiftUI, AppKit, XCTest; no new dependencies.

## Global Constraints

- Keep the existing 300-point conversation width and 120-point maximum reply viewport.
- Short replies must use intrinsic height with no blank space.
- Long replies must remain fully readable by vertical scrolling.
- Do not add a custom scrollbar, timer, renderer, persistence format, or dependency.
- Preserve the existing two-response projection and owned-turn behavior.

---

### Task 1: Deterministic reply sizing and passive overflow

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:28-94`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift:90-620`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift:213-282`
- Test: `DesktopPetTests/ConversationPanelTests.swift:340-530`

**Interfaces:**
- Consumes: `ConversationDisplayMessage.text`, the fixed 120-point reply cap, and the existing `onContentSizeChange` callback.
- Produces: `ConversationSurfaceView.onScrollableContentChange: (Bool) -> Void`; the controller uses this value only while passive.

- [x] **Step 1: Add failing compact-height regressions**

Add a hosting-view test using four explicit response lines and an initial 80-point frame. Assert that the first layout does not expose a native vertical indicator and that resizing to `fittingSize` does not change whether the response is considered scrollable. Add a controller test asserting that the same passive response is immediately click-through.

- [x] **Step 2: Run the focused tests and verify RED**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/ConversationSurfaceModelTests -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: the compact multiline tests fail because `ViewThatFits` temporarily selects a vertical scroller from the 80-point proposal.

- [x] **Step 3: Replace the conditional branch with intrinsic capped scrolling**

Use this shape for every displayed reply:

```swift
ScrollView(.vertical, showsIndicators: false) {
    replyText(message.text)
        .background(replyHeightReader(id: message.id))
}
.fixedSize(horizontal: false, vertical: true)
.frame(maxHeight: replyMaximumHeight, alignment: .top)
```

Aggregate content heights with a preference keyed by message ID. Call `onScrollableContentChange` with `true` only when a currently rendered response exceeds 120 points.

- [x] **Step 4: Replace native-tree hit testing with the overflow signal**

Store the latest overflow boolean in `ConversationPanelController`, update `panel.ignoresMouseEvents` when passive, and remove `passiveHitTestingTask`, `schedulePassiveMouseEventHandlingUpdate()`, and `NSView.hasLaidOutScrollView()`.

- [x] **Step 5: Run focused tests and verify GREEN**

Expected: compact multiline replies remain intrinsic and click-through; long replies remain mouse-enabled and scrollable; transition tests pass without a timer.

- [x] **Step 6: Commit**

```bash
git add DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPet/Conversation/ConversationPanelController.swift DesktopPetTests/ConversationSurfaceModelTests.swift DesktopPetTests/ConversationPanelTests.swift docs/superpowers/plans/2026-07-18-stable-reply-scrolling.md
git commit -m "fix: stabilize compact reply scrolling"
```

### Task 2: Exclude streamed text from layout animation

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:55-61`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`

**Interfaces:**
- Consumes: `[ConversationDisplayMessage]`.
- Produces: an equatable animation value containing message IDs and opacity only.

- [x] **Step 1: Add a failing animation-value test**

Create two otherwise identical messages whose text differs and assert their animation values are equal. Change opacity and assert the values differ.

- [x] **Step 2: Run the focused test and verify RED**

Expected: compilation fails because the text-independent animation value does not exist yet.

- [x] **Step 3: Implement the minimal animation value**

Key the existing 0.25-second message animation to message IDs and opacity. Do not include response text, timestamps, or finalization metadata.

- [x] **Step 4: Run focused tests and verify GREEN**

Expected: streamed text changes no longer restart the animation; insertion, removal, and superseded-response fading remain animated.

- [x] **Step 5: Commit**

```bash
git add DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "fix: avoid animating streamed reply text"
```

### Task 3: Documentation and final verification

**Files:**
- Modify: `docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md`

**Interfaces:**
- Produces: documentation matching branchless intrinsic reply sizing, hidden indicators, and content-driven passive interaction.

- [x] **Step 1: Update the design documentation**

Document the 120-point intrinsic cap, hidden native indicator, wheel/trackpad scrolling, and the rule that only measured overflow enables passive mouse handling.

- [x] **Step 2: Run complete verification**

Run the focused conversation suites, complete `xcodebuild test`, `npm run check`, and `git diff --check`.

- [x] **Step 3: Commit**

```bash
git add docs/superpowers/specs/2026-07-17-character-conversation-ui-design.md
git commit -m "docs: clarify compact reply scrolling"
```
