# Task 1 report: Accept both valid owned-stop close reasons

## Status

Complete. The coordinator now treats `requested` and `transport_closed` as
normal terminal close reasons only after its own Stop intent has been enqueued.
Abnormal reasons and every pre-Stop close retain the existing restart barrier.

## Implementation

- Extended the existing owned-stop branch in
  `LiveVoiceCoordinator.reduceRemoteClose` to accept `.transportClosed` beside
  `.requested`, retaining the thread, unsettled-barrier, and `stopEnqueued`
  guards.
- Replaced the old test that required `transport_closed` to time out with
  `testOwnedTransportClosedSettlesWithoutDeadlineOrReconnect`.
- Corrected two other stale test scenarios that also used
  `.transportClosed` as if it were abnormal:
  - the local-first cleanup scenario now uses `.error` for its abnormal close;
  - the “without terminal close” deadline scenario no longer injects a
    terminal close.
- Updated the Live Voice release checklist with the owned terminal-close
  contract.

## Files changed

- `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- `DesktopPetTests/LiveVoiceCoordinatorTests.swift`
- `docs/live-voice-release-checklist.md`
- `.superpowers/sdd/2026-07-29-live-voice-surgical-cleanup/task-1-report.md`

The pre-existing untracked
`docs/superpowers/plans/2026-07-29-live-voice-surgical-cleanup.md` was not
modified or staged.

## TDD evidence

The exact focused command was:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testOwnedTransportClosedSettlesWithoutDeadlineOrReconnect
```

The first in-sandbox attempt could not execute Xcode's sandboxed build phase
and failed with `sandbox-exec: sandbox_apply: Operation not permitted`; it was
not counted as the RED result.

RED was then run outside the outer workspace sandbox: 1 test executed with 2
failures and exit 65. The coordinator never became `.idle`, and immediate
restart remained rejected, proving the test exercised the old
`.requested`-only reducer branch.

After the one-branch production change, the same command passed: 1 test,
0 failures, `** TEST SUCCEEDED **`.

## Verification

The three required close-boundary tests were run together after the final
edits:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testOwnedTransportClosedSettlesWithoutDeadlineOrReconnect \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testAbnormalCloseBlocksRetryUntilSolicitedRequestedClose \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testUnsolicitedCloseReasonsRetainRestartBarrier
```

Result: 3 tests, 0 failures, `** TEST SUCCEEDED **`.

The complete coordinator test class was then run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Result: 58 tests, 0 failures, `** TEST SUCCEEDED **`.

`git diff --check` completed with no output or errors.

## Full-suite investigation

The first complete class run exposed deterministic failures in two existing
tests that still encoded the former nonterminal meaning of owned
`transport_closed`. Running those two tests in isolation reproduced the
conflict. After changing only their stale inputs to match their stated
contracts, both passed in isolation and the full 58-test class passed twice,
including the fresh final verification above.

## Self-review

- The accepted reason set is exactly `.requested` and `.transportClosed`.
- The existing `stopEnqueued` ownership guard remains mandatory.
- `.error`, `.unknown`, and pre-Stop closes still use the existing abnormal
  close path.
- No public interface, presentation, privacy, caption, accessibility, or
  reconnect API behavior was changed.
- The production diff is limited to the existing close-reducer conditional.

## Concerns

No functional concerns. Xcode emitted known host-environment warnings from
WebContent, pasteboard, Link Services, App Intents, and other macOS services;
they did not produce test failures.
