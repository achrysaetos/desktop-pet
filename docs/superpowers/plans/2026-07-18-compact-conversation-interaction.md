# Compact Conversation Interaction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Every production behavior change follows test-driven development: add the test, run it to observe the expected failure, implement the smallest change, rerun the focused tests, then commit.

**Goal:** Make character clicks true toggles, replace the active composer with a compact Thinking/Stop state, and retain exactly two responses with replacement-based fading.

**Architecture:** Extend the existing conversation surface model with an explicit waiting state. Keep response history and transient status separate, while leaving AppKit window ownership in `ConversationPanelController` and `PetPanelController`.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Combine, XCTest.

## Global Constraints

- Work only on `codex/tight-character-framing` in `/Users/lecktang/Documents/desktop-pet/.worktrees/tight-character-framing`.
- Add no dependencies, external APIs, persistence formats, or renderer changes.
- The one-line composer, waiting row, and one-line response use the same width, 13-point horizontal padding, 10-point vertical padding, typography, border, corner radius, and shadow.
- The composer starts at one response-line height and grows only for explicit Shift+Enter newlines, up to four lines.
- Return and keypad Enter submit unless Shift is held; Shift+Enter inserts a newline; Command+Return still submits; Escape collapses; marked-text IME input takes precedence over all interception.
- Active-turn chat exposes only Thinking and Stop. Keep `PetSession.steer()` internally but remove steering from this surface.
- Latest response never expires. Only a superseded response fades: 8-second hold, 22-second fade, removal at 30 seconds from supersession.
- Store at most two responses. Transient status never evicts, ages, or consumes response history.
- Task replacement clears conversation response/status state. External turns remain non-stoppable. Required attention remains forced open.
- Do not use a global event monitor or automatically activate the application when refocusing after a turn.

---

### Task 1: Two-response projection and separate live status

**Files:**
- Modify: `DesktopPet/Conversation/ConversationProjection.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift`
- Modify: `DesktopPet/Conversation/ConversationAccessibility.swift` only if the display-message shape requires it
- Test: `DesktopPetTests/ConversationProjectionTests.swift`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`

**Interfaces:**
- `ConversationDisplayMessage` retains `finalizedAt` for accessibility and gains `supersededAt: Date?` for aging.
- `ConversationHistoryProjection.visibleMessages(at:)` returns response messages only, ordered `[previous, latest]`.
- `ConversationHistoryProjection.liveStatus` exposes one independent transient status value without inserting it into response history.
- `ConversationSurfaceModel` publishes response messages and live status independently.

**Required behavior:**

- Add failing tests proving a lone latest response remains fully opaque beyond 30 seconds and schedules no transition.
- Add failing tests proving that the first non-empty text of response B marks A superseded, and response C removes A so only `[B, C]` remain.
- Add failing tests proving the previous response is immediately de-emphasized, holds for 8 seconds, fades for 22 seconds, and disappears at 30 seconds while latest remains.
- Add failing tests proving status changes do not evict responses, reset supersession timing, or count toward the two-response limit.
- Preserve stable IDs across streaming revisions, empty-response handling, terminal-first materialization, task privacy clearing, and exactly-once accessibility announcements.
- Update model scheduling so only a superseded previous response creates a timer; disposal still cancels it.
- Run the focused projection/model/accessibility tests and commit.

### Task 2: Compact composer, waiting lifecycle, Stop, and conditional refocus

**Files:**
- Modify: `DesktopPet/Conversation/ConversationComposer.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Test: `DesktopPetTests/ConversationComposerTests.swift`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`
- Test: `DesktopPetTests/ConversationPanelTests.swift`
- Test: `DesktopPetTests/PetSessionTests.swift`

**Interfaces:**
- Add `ConversationSurfaceState.waiting` and narrow transition methods that preserve waiting across projection refreshes.
- Remove `ConversationSurfaceAction.steer` and the conversation-surface steering availability; retain session steering APIs.
- Make `PetSession.stop()` `@discardableResult` and return `Bool`: true only when interrupt submission succeeds, false for unavailable ownership or transport failure.

**Required behavior:**

- Add failing resolver tests for Return, keypad Enter, Shift+Return, Command+Return, Escape, and marked-text pass-through.
- Remove the shortcut caption, titled Stop row, nested editor background, and text-container inset.
- Share one bubble treatment between response, composer, and waiting row. The trailing send/stop icon must not increase the one-line bubble height.
- Enter waiting synchronously on valid send, keep the panel interactive/key, and replace the editor with `Thinking…` plus the Stop icon.
- Disable Stop until `petOwnedTurnID` exists and while a successful interrupt awaits terminal completion; re-enable after transport failure.
- Observe authoritative submission/ownership/turn state without relying only on the throttled presentation stream.
- Resume and focus only when state is still waiting and the panel remains key. Outside click, app deactivation, settings opening, attention, task replacement, and disposal suppress later refocus and app activation.
- Preserve restored drafts on start failure and preserve passive response/status display when collapsed.
- When passive live status is visible, temporarily render only the latest stored response beside it so there are never more than two message/status bubbles; do not delete the hidden previous response.
- Run focused composer/model/panel/session tests and commit.

### Task 3: True conversation and settings toggles plus documentation

**Files:**
- Modify: `DesktopPet/Character/CharacterInteraction.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/UI/PetPanel.swift`
- Modify: `docs/superpowers/specs/2026-07-17-tight-character-framing-conversation-overlap-design.md`
- Test: `DesktopPetTests/CharacterInteractionTests.swift`
- Test: `DesktopPetTests/ConversationPanelTests.swift`
- Test: `DesktopPetTests/PetPanelLayoutTests.swift`

**Interfaces:**
- Replace coordinator-facing unconditional conversation activation with `toggleFromCharacter()`.
- Rename overlay delegate intents to explicit conversation-toggle and settings-toggle names.
- Keep status-menu and attention entry points as unconditional Settings opens.

**Required behavior:**

- Add failing tests for hidden/passive to active and composing/waiting to collapsed conversation transitions.
- Reopening during a pet-owned turn enters waiting; closing preserves draft and response history.
- Right-click opens Settings after collapsing active chat; a second ordinary right-click closes Settings without altering chat.
- Pending attention prevents Settings dismissal and continues forcing the attention flow open.
- Preserve drag suppression, hover/direct-interaction forwarding, accessibility press behavior, and delayed-focus guards.
- Update the existing design document to replace its Command+Return, four-line default, collapse-on-send, steering, click-to-refocus, and three-expiring-message rules with the implemented behavior.
- Run focused interaction/panel tests and commit.

### Task 4: Full verification and whole-branch review

**Files:**
- Modify only if required to resolve verified review findings.

**Required behavior:**

- Run `git diff --check`.
- Run `npm run check` from `Character/`.
- Run the complete `xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS'` suite.
- Review the entire branch against this plan for correctness, security, reliability, leaks, unnecessary complexity, stale APIs, accessibility regressions, and test quality.
- Fix all Critical and Important findings in one fix wave, rerun affected tests, and re-review.
- Confirm the worktree is clean and record final verification evidence.
