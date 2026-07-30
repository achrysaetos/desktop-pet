# Voice Activity Handoff Fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restore Thinking, Working, and descriptive task activity in the active Live Voice composer after user speech recognition becomes final.

**Architecture:** Keep the existing transcript-first routing in `ConversationSurfaceModel` unchanged. Make `ConversationVoiceProjection` distinguish interim from final user captions at the presentation boundary: interim text occupies the composer, while a final caption projects an empty voice value so the model's existing task-status fallback becomes visible.

**Tech Stack:** Swift 6, Foundation, Combine, XCTest, command-line Xcode `xcodebuild`

## Global Constraints

- Base all implementation and verification on commit `2855980f4e1379b2065771a41199e3ddd204dbfe`; do not consult or incorporate later commits.
- Keep interim user recognition visible in the read-only voice composer.
- Do not change realtime caption production, revision tracking, transport, persistence, or text submission.
- Do not restore voice-lifecycle strings such as Listening or Connecting.
- Do not change assistant-caption replacement, voice teardown, failure, or inactive text-mode behavior.
- Add no timer, new production state, second status bubble, dependency, or view-tree inspection test.
- Follow red-green-refactor TDD and verify the failing tests before editing production code.

---

### Task 1: Release the Voice Composer After Final Recognition

**Files:**
- Modify: `DesktopPetTests/ConversationVoiceProjectionTests.swift`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift`
- Modify: `DesktopPet/Conversation/ConversationVoiceProjection.swift:64-67`

**Interfaces:**
- Consumes: `ConversationVoiceProjection.consume(_:now:)`, `LiveVoiceCaption.isFinal`, and `ConversationSurfaceModel.consumeVoice(_:)`
- Produces: `.voice(text: caption.isFinal ? "" : caption.text)` for changed user-caption revisions
- Preserves: `ConversationSurfaceModel.voiceComposerDisplayText`, `displayedLiveStatus`, and `voiceComposerAccessibilityLabel`

- [x] **Step 1: Add the failing projection regression test**

Add this test after
`testVoiceLifecycleStatesNeverProduceComposerStatusText()` in
`DesktopPetTests/ConversationVoiceProjectionTests.swift`:

```swift
func testFinalUserCaptionReleasesComposerAfterInterimRevision() {
    var projection = ConversationVoiceProjection()
    let start = Date(timeIntervalSinceReferenceDate: 60_100)

    XCTAssertNil(
        projection.consume(
            presentation(
                .listening(muted: false),
                user: caption(.user, "Find the", revision: 1)
            ),
            now: start
        )
    )
    XCTAssertEqual(projection.composer, .voice(text: "Find the"))

    XCTAssertNil(
        projection.consume(
            presentation(
                .listening(muted: false),
                user: caption(
                    .user,
                    "Find the regression",
                    isFinal: true,
                    revision: 2
                )
            ),
            now: start.addingTimeInterval(1)
        )
    )
    XCTAssertEqual(projection.composer, .voice(text: ""))
}
```

This test catches the current wrong branch that treats `isFinal == true` like
an interim caption. Its literal empty expected value is derived from the
approved presentation contract, not from production helpers.

- [x] **Step 2: Add the failing surface-model regression test**

Add this test after
`testVoiceTranscriptStillPrecedesDescriptiveActivity()` in
`DesktopPetTests/ConversationSurfaceModelTests.swift`:

```swift
func testFinalVoiceCaptionYieldsComposerToDescriptiveActivity() {
    let model = ConversationSurfaceModel()
    model.activate()
    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: LiveVoiceCaption(
                role: .user,
                text: "Find the",
                isFinal: false,
                wasTruncated: false,
                revision: 1
            ),
            assistantCaption: nil
        )
    )
    XCTAssertEqual(model.voiceComposerDisplayText, "Find the")

    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: LiveVoiceCaption(
                role: .user,
                text: "Find the regression",
                isFinal: true,
                wasTruncated: false,
                revision: 2
            ),
            assistantCaption: nil
        )
    )
    model.consume(
        presentation(
            health: .working,
            turnID: "voice-turn",
            responseRevision: 0,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "Searching codebase…" }
    )

    XCTAssertEqual(model.voiceComposerDisplayText, "Searching codebase…")
    XCTAssertNil(model.displayedLiveStatus)
    XCTAssertEqual(
        model.voiceComposerAccessibilityLabel,
        "Desktop Pet task status"
    )
}
```

This test exercises the real projection and surface model without mocks. It
catches both the blank-box regression and accidental restoration of a
duplicate status row.

- [x] **Step 3: Run both focused tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests/testFinalUserCaptionReleasesComposerAfterInterimRevision \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests/testFinalVoiceCaptionYieldsComposerToDescriptiveActivity
```

Expected: both tests fail because the final caption remains
`.voice(text: "Find the regression")`; the surface model therefore displays
that final transcript instead of `"Searching codebase…"`.

- [x] **Step 4: Implement the minimal final-caption branch**

In `DesktopPet/Conversation/ConversationVoiceProjection.swift`, replace:

```swift
if userChanged, let caption = presentation.userCaption {
    activeRole = .user
    composer = .voice(text: caption.text)
}
```

with:

```swift
if userChanged, let caption = presentation.userCaption {
    activeRole = .user
    composer = .voice(text: caption.isFinal ? "" : caption.text)
}
```

Do not change the surface model. Its existing empty-transcript fallback is the
intended status-routing mechanism.

- [x] **Step 5: Run both focused tests and verify GREEN**

Run the same focused `xcodebuild test` command from Step 3.

Expected: both tests pass. Interim recognition still displays `"Find the"`,
final recognition clears the projected transcript, and the surface model
displays `"Searching codebase…"` with no separate status row.

- [x] **Step 6: Align existing scenario fixtures with the approved handoff**

The broader suites contain three assertions written around the former rule
that final user text remains projected. Preserve the actual purpose of those
tests as follows:

- In
  `ConversationVoiceProjectionTests.testStoppingWithoutCaptionsClearsUserTranscriptUntilTerminalState`,
  make `"Old private utterance"` interim by removing `isFinal: true`; the test
  continues to prove that stopping clears a visible transcript.
- In
  `ConversationSurfaceModelTests.testVoiceContentReplacesLatestReplyAndStopRetainsFinalVoiceReply`,
  change the `"Question"` fixture to `isFinal: false`; the test continues to
  prove that a visible user transcript does not replace the retained reply.
- In
  `ConversationSurfaceModelTests.testTaskReplacementDuringVoiceStoppingKeepsOnlyEmptyReadOnlyComposerUntilTerminalState`,
  retain `isFinal: true` and change the first composer expectation to
  `.voice(text: "")`; the test now agrees with its name and the final-caption
  privacy boundary.

- [x] **Step 7: Run the affected test suites**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: PASS. Existing interim-transcript precedence, assistant replacement,
stopping, failure, accessibility, and inactive text-mode tests remain green.

- [x] **Step 8: Run repository verification**

Run:

```bash
scripts/check
```

Expected: the Swift tests and Release build pass. If the Character check stops
because the isolated worktree lacks npm dependencies, install the lockfile
dependencies with `npm ci --prefix Character` and rerun `scripts/check`.

- [x] **Step 9: Review and commit the implementation**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git status --short
git add DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "fix: reveal voice task activity after final caption"
```

Confirm that the implementation diff contains two new regression tests, the
single final-caption production branch, and only the three documented fixture
or expectation alignments above.
