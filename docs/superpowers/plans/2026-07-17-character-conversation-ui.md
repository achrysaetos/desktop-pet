# Character Conversation UI Implementation Plan

## Summary

Implement the approved design directly on `master`, starting from commit `6c56ee5`. Add a native, head-anchored conversation surface while reorganizing the existing panel into a settings and attention center. Keep `PetSession` authoritative and leave the VRM/WebKit runtime unchanged.

Use a fresh implementation subagent for each commit-sized chunk and a separate read-only reviewer. Avoid concurrent writes because the window-placement and coordinator changes overlap.

## Internal Interfaces and Defaults

- Add `ConversationSurfaceModel`, with `hidden`, `passive`, and `composing` states; `send`/`steer` actions; a maximum of three bounded display messages; and one injectable scheduler.
- Observe `PetSession.$presentationState` combined with `$isSubmittingInput`; read and immediately bound `responseText` only when `responseRevision` changes. No `PetSession` protocol changes or second transcript store.
- Add `ConversationPanelController` with:
  - `activateFromCharacter()`
  - `setAnchor(characterFrame:visibleFrame:)`
  - `dispose()`
- Add `CharacterConversationPlacement` with `.above`/`.below`.
- Conversation width: 300 points; character gap: 10; visible-screen inset: 12.
- Stream projection cadence: 250 ms. Hold finalized messages for 8 seconds, fade over 22 seconds, remove at 30 seconds. Sequence opacities are 1.0, 0.55, and 0.28 from newest to oldest.
- Excerpts inspect at most 2,048 characters, select the first safe prose paragraph, reject code/path/URL/HTML-like paragraphs, normalize whitespace, and cap output at 180 graphemes and 512 UTF-8 bytes. Unsafe-only replies become “Reply ready — open Activity.”
- Render excerpts with `Text(verbatim:)`; never source thoughts from prompts, tools, request payloads, or raw errors.
- Preferred settings-panel size: 420×640, clamped inside the display’s visible frame.

## Implementation and Commit Chunks

### 0. Record the implementation plan

- Save this plan as `docs/superpowers/plans/2026-07-17-character-conversation-ui.md`.
- Confirm the worktree contains only that document, stage it, run `git diff --cached --check`, and commit:

```sh
git commit -m "docs: plan character conversation UI"
```

### 1. Build the bounded conversation projection

- Add the pure excerpt policy and observable conversation model under `DesktopPet/Conversation/`.
- Use one scheduler wake for the earliest stream flush, fade start, or removal—no per-message timers or one-second polling.
- Hydrate silently, retain stable IDs while streaming, finalize using the previously tracked turn because completion clears `turnID`, and clear thoughts on confirmed task replacement.
- Replace repeated statuses in place. Map only deterministic statuses: connecting, thinking, ready, approval/input/attention needed, external work, choose-folder, reconnect, and generic failure.
- New attention collapses composition immediately. Model methods never mutate `composerText`.
- Write failing model/excerpt tests first, including stable streaming IDs, 250 ms coalescing, maximum-three eviction, exact fade deadlines, task replacement, scheduler cancellation, status replacement, and unsafe excerpt fallback.
- Run the focused tests, stage only the new model/policy/tests, inspect the staged diff, and commit:

```sh
git commit -m "feat: add bounded conversation projection"
```

### 2. Add and integrate the native conversation panel

- Add a key-capable, non-main, borderless `ConversationPanel`, its controller, SwiftUI thought/composer view, and a small `NSTextView` representable.
- The text wrapper binds directly to `PetSession.composerText`, grows from one to four lines, scrolls beyond four, inserts newlines with Return, submits with Command–Return, and collapses with Escape. Do not add an event monitor.
- On explicit character activation, call `NSApplication.activate(ignoringOtherApps:)` and make the conversation panel key. On resign-key, order it out before restoring passive noninteractive presentation so an invisible field editor cannot retain keyboard focus.
- Submitting changes to the passive “Thinking…” state. Successful send/steer remains collapsed; failure restores and refocuses the preserved draft. Stop retains any draft.
- Add placement above the character, horizontally clamped. Fall below only when the complete surface cannot fit above; if neither side fits, choose the side with more room and clamp.
- Rename the left-click delegate intent from panel toggling to conversation activation. Keep the four-point drag threshold, hover handling, right-click panel opening, and status menu unchanged.
- Retain and dispose the controller in `CharacterCoordinator`; update its anchor after setup, drag, scale, reset, and screen changes.
- Passive thoughts ignore mouse events. Use native material, semantic colors, Reduce Transparency fallback, and opacity-only transitions under effective Reduce Motion.
- Announce finalized replies and new attention states through bounded AppKit accessibility announcements, never streaming deltas.
- Add placement, panel, composer, accessibility, and interaction tests before implementation. Verify focus, dismissal, draft preservation, above/below fallback, all character sizes, click-versus-drag, and disposal.
- Commit the cohesive surface:

```sh
git commit -m "feat: add character conversation surface"
```

### 3. Reorganize the settings and attention panel

- Resize the preferred panel to 420×640 and make its height/width clamp to the visible screen with a 12-point inset. Remove the fixed SwiftUI frame.
- Rebuild `PetRootView` as one scrolling form beneath a fixed header and above a fixed footer:
  - Conditional Attention first: pending request cards, missing-folder setup, offline/recoverable failure.
  - Task: folder, recent/current thread, New Thread, model, and approval policy.
  - Character: segmented avatar/size controls, trailing switches, Reset Position, conditional Retry.
  - Activity: compact summary plus session-only disclosure containing the full selectable latest response, tool activity, resumed-thread details, warnings, errors, and diagnostics.
  - Footer: connection/version plus Reconnect; keep Reconnect available but visually prominent only when disconnected or failed.
- Remove the old transcript area and composer only after the conversation surface and footer recovery path exist.
- Replace hard-coded black/white card fills with semantic adaptive colors; retain attention color only for meaningful request state.
- Preserve automatic pending-request presentation using `orderFrontRegardless`; never activate the app or steal focus.
- Add controller geometry and attention-presentation tests, retain existing settings/session tests, and update README interaction documentation.
- Commit:

```sh
git commit -m "refactor: organize desktop pet control panel"
```

## Verification

Run after every chunk:

```sh
git diff --check
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -only-testing:DesktopPetTests/<changed-test-class> \
  CODE_SIGNING_ALLOWED=NO
```

Final gates:

```sh
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -configuration Release \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO

cd Character
npm run check
```

Also launch the Debug app once in light and dark appearances and verify: passive transparency, three-level fading, immediate composer focus, Return/Command–Return behavior, click-away draft preservation, attention without focus theft, Reduce Motion/Transparency, screen-edge placement, and right-click/status recovery.

If verification requires code changes, stage and commit those fixes with their regression tests; do not create an empty verification commit.

## Assumptions

- macOS 14+, Swift 6, current dependencies, and file-system-synchronized Xcode groups remain unchanged.
- No `.xcodeproj`, JavaScript, character protocol, WebKit, persistence schema, network, or public API changes are needed.
- Thought and Activity disclosure state are session-only.
- Work lands as incremental local commits on `master`; pushing is not included.
