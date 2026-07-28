# Task 12 Report: Always-live media mount, status controls, lifecycle, and character semantics

## Outcome

Implemented the Task 12 integration on base commit
`b56db56105a011a7c46bee8cb055f5d9744c10c1`.

The final required six-suite test run passed with 68 tests, 0 failures,
0 expected failures, and 0 skipped tests.

## Files

Production:

- `DesktopPet/Character/CharacterPanel.swift`
- `DesktopPet/Character/CharacterInteraction.swift`
- `DesktopPet/Character/CharacterCoordinator.swift`
- `DesktopPet/Character/CharacterStateAdapter.swift`
- `DesktopPet/DesktopPetApp.swift`

Tests:

- `DesktopPetTests/CharacterPanelTests.swift`
- `DesktopPetTests/DesktopPetAppTests.swift`
- `DesktopPetTests/CharacterInteractionTests.swift`
- `DesktopPetTests/CharacterStateAdapterTests.swift`
- `DesktopPetTests/CharacterProtocolTests.swift`

Evidence:

- `.superpowers/sdd/2026-07-27-live-voice-mode/task-12-report.md`

## Design choices

### Always-live media mount

`CharacterPanel` now conforms to `VoiceMediaViewMounting`. It retains only the
mounted `NSView`, pins it to a transparent one-point trailing/bottom footprint,
hides it from accessibility, and places it below the full-size interaction
overlay. The overlay therefore remains the hit-test target.

Mounting a different view first removes the prior view by identity. Unmounting
an unrelated or already-unmounted view is a no-op. Renderer replacement and
panel visibility changes do not touch the media view. Closing the panel removes
the mounted view.

`CharacterCoordinator.configureShell()` installs the character panel as the
weak live-voice media mount immediately after creating it. Coordinator disposal
clears the weak mount and closes the panel. Application termination now orders
session shutdown before coordinator disposal, so the live host releases local
WebKit media and disconnects the service while its view is still mounted.

### Native status menu

`CharacterStatusMenuPolicy.commands(for:)` implements the exact command table
from the brief. There is no Start Voice command. Stopping retains End Voice but
marks it disabled.

The status menu has `CharacterCoordinator` as its `NSMenuDelegate` and is
rebuilt only from `menuNeedsUpdate(_:)`, using the current
`session.liveVoice.state`. Caption publications therefore do not rebuild it.

Mute and Unmute route to synchronous `PetSession.toggleVoiceMute()`. End routes
to synchronous `PetSession.endVoice()`. A narrow
`CharacterVoiceSessionControlling` boundary exposes only those two methods, so
status voice actions cannot call ordinary turn `stop()` or `interrupt`.

### Character speaking semantics

`CharacterStateAdapter` accepts `liveAssistantSpeaking` at its hydrate/update
boundary and stores it in `SnapshotContent`. The v3 snapshot publishes:

```swift
isStreaming: ordinaryIsStreaming || liveAssistantSpeaking
```

The existing ordinary response-delta debounce remains unchanged at 700 ms.
Live speaking applies immediately in the adapter and adds no adapter timer; the
coordinator's already-reviewed 300 ms speaking tail remains the only voice tail.

`CharacterCoordinator` subscribes directly to
`session.liveVoice.$presentation`, immediately maps to
`assistantIsSpeaking`, removes duplicates, and passes only that Boolean into the
adapter. Captions, audio, SDP, voice state, thread IDs, and realtime session IDs
never cross the character boundary.

### Lifecycle and termination

`LiveVoiceLifecyclePolicy` maps only:

- `NSWorkspace.willSleepNotification` to `.systemSleep`
- `NSWorkspace.sessionDidResignActiveNotification` to `.sessionLock`

Wake, unlock/session activation, application deactivation, screen sleep, screen
parameter changes, and occlusion map to nil. Existing screen sleep/wake render
suspension remains separate and cannot stop or start voice.

`DesktopPetTerminationSequence.run` awaits session shutdown before disposing
UI. `applicationShouldTerminate` uses that sequence before replying to AppKit.

### Protocol boundary

`CharacterProtocol.version` remains 3. Character snapshots and events retain
their exact canonical shapes and contain no audio, SDP, caption, voice state,
thread ID, or realtime session ID keys.

## RED evidence

Tests were added before production implementation.

Command:

```bash
task12_red_derived=$(mktemp -d /tmp/desktop-pet-task12-red.XXXXXX) && \
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$task12_red_derived" \
  CODE_SIGNING_ALLOWED=NO ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests
```

Result: exit 65, `** TEST FAILED **`.

The compiler stopped at the first intended missing integration seam:

```text
CharacterInteractionTests.swift:395:47:
error: cannot find type 'CharacterVoiceSessionControlling' in scope
```

This was the expected RED state. The new tests also referenced the absent panel
mount, menu policy/commands, semantic voice parameter, lifecycle policy, and
termination sequence; Swift module emission stopped after the first missing
type and masked the later missing symbols.

## GREEN and verification evidence

The first post-implementation focused build exposed a test-only AppKit getter
spelling mistake:

```text
error: value of type 'NSView' has no member 'accessibilityHidden'
```

After correcting it to `isAccessibilityHidden()`, a sandboxed run compiled but
could not launch XCTest because macOS denied access to
`com.apple.testmanagerd.control`. The same command was rerun with test-runner
access.

Focused command:

```bash
xcodebuild test -quiet -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-task12-green.60oL3O \
  CODE_SIGNING_ALLOWED=NO ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests
```

Result: exit 0.

Required final six-suite command, using a fresh isolated DerivedData directory:

```bash
xcodebuild test -quiet -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-task12-six.1ZAoGM \
  CODE_SIGNING_ALLOWED=NO ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Result: exit 0.

`xcresulttool get test-results summary` reported:

```text
result: Passed
totalTestCount: 68
passedTests: 68
failedTests: 0
expectedFailures: 0
skippedTests: 0
```

Non-failing Xcode output was limited to the existing always-run voice resource
script note, signed XCTest framework strip warnings, and the dual-architecture
macOS destination warning.

## Self-review

- Confirmed `CharacterPanel` retains only the mounted view and does not own the
  voice coordinator or host.
- Confirmed renderer replacement never removes the media view and the
  interaction overlay stays above it.
- Confirmed status commands match every `LiveVoiceState` exactly and contain no
  Start Voice path.
- Confirmed stopping End Voice is disabled, while Open Panel and Quit remain
  enabled.
- Confirmed status voice routing exposes only synchronous mute/end methods.
- Confirmed caption-only publications are removed before the character adapter
  and never rebuild the status menu.
- Confirmed ordinary 700 ms response streaming debounce is unchanged and live
  speaking adds no adapter debounce.
- Confirmed non-speaking voice states do not change streaming, events, context
  epoch, active tool state, dance mode, or render frequency.
- Confirmed system sleep/session lock stop voice synchronously, while screen
  sleep/wake and unlock do not stop or start it.
- Confirmed termination awaits session shutdown before UI disposal.
- Confirmed CharacterProtocol remains v3 with its exact prior wire keys.
- Ran `git diff --check`; no whitespace errors.
- Mutation review: wrong menu branches, enabled stopping End, wrong lifecycle
  mappings, reversed termination order, missing mount identity checks, and
  replacing OR with either streaming source alone are all covered by tests.

## Concerns

None.
