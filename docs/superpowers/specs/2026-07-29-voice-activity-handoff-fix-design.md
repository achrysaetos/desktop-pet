# Voice Activity Handoff Fix Design

**Status:** Approved design
**Date:** 2026-07-29

## Summary

Restore ordinary Thinking, Working, and descriptive task activity in the
read-only composer while Live Voice remains active. Interim user recognition
continues to appear in the composer, but a final user caption releases that
presentation slot so the existing task-status fallback can become visible.

This is a narrow correction to the unified voice status routing already
implemented at commit `2855980f4e1379b2065771a41199e3ddd204dbfe`.

## Root Cause

Voice mode intentionally suppresses the separate live-status row and routes
ordinary task status through `ConversationSurfaceModel.voiceComposerDisplayText`.
That derived value gives a nonempty voice transcript precedence over task
status.

`ConversationVoiceProjection` currently stores final user captions exactly
like interim captions. The final recognized text therefore remains nonempty
and permanently masks Thinking, Working, or descriptive activity. Once an
assistant caption arrives, the projection clears the composer, but the
assistant response also becomes the current response and correctly prevents
task status from showing. The result is a blank interaction box for the task's
active period.

Text mode is unaffected because it renders ordinary task status directly
instead of passing through the voice transcript precedence rule.

## Goals

- Keep streaming interim user speech visible in the read-only voice composer.
- Release the composer to ordinary task status as soon as the user caption is
  final.
- Show the existing Thinking, Working, or descriptive activity text without a
  second status bubble.
- Preserve current assistant-caption replacement, voice teardown, failure,
  accessibility, and text-mode behavior.
- Cover the final-caption-to-activity handoff with regression tests.

## Non-goals

- Changing realtime caption production, revision tracking, or transport.
- Persisting voice transcripts or submitting them through the text path.
- Restoring voice-lifecycle strings such as Listening or Connecting.
- Changing the transcript-first rule for interim recognition.
- Changing status display after assistant response content begins.
- Adding timers, new state, a second bubble, or view-tree inspection tests.

## Design

`ConversationVoiceProjection.consume(_:now:)` remains the owner of the
read-only voice composer's transcript presentation. When a changed user
caption is consumed:

- an interim caption sets `.voice(text: caption.text)`;
- a final caption sets `.voice(text: "")`.

The empty value does not itself invent or copy task status. It lets the
existing `ConversationSurfaceModel.voiceComposerDisplayText` fallback select
`liveStatus.text` while voice is active and before an assistant response has
become current.

All other precedence remains unchanged:

1. Interim user speech is visible before task activity.
2. A final user caption yields to ordinary task activity.
3. Assistant speech clears the composer and uses the ordinary reply bubble.
4. A current assistant response suppresses task activity.
5. Ending voice restores the editable text composer.

## Testing

Add a projection regression test proving that an interim user caption appears
and a subsequent final revision clears the projected voice text.

Add a surface-model regression test covering the complete failure mode:

1. activate voice;
2. consume interim and final user-caption revisions;
3. consume a task presentation with descriptive activity;
4. assert that the composer displays the descriptive activity;
5. assert that no separate live-status row is displayed;
6. assert that the composer uses the task-status accessibility label.

Existing tests continue to cover interim transcript precedence, assistant
caption replacement, stopping, failures, and inactive text-mode status.

## Scope

Implementation and verification are based only on
`2855980f4e1379b2065771a41199e3ddd204dbfe`. Later commits are not consulted or
incorporated.
