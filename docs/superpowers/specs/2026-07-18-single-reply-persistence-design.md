# Single Reply Persistence Design

## Summary

Desktop Pet will retain at most one assistant reply instead of a two-reply stack. A new Settings toggle, **Keep Latest Reply Visible**, controls whether a completed reply remains visible after the conversation loses focus. The toggle defaults to enabled and is stored with the existing pet preferences.

When persistence is disabled, clicking outside a completed conversation starts an immediate linear 30-second fade. Reopening the conversation before removal cancels the fade and restores full opacity. Active Thinking, Working, attention, and streaming states are never dismissed by this behavior.

## Boundaries

- `ConversationHistoryProjection` remains authoritative for retained reply identity, finalization, dismissal time, opacity, and scheduled removal.
- `ConversationSurfaceModel` exposes small commands to request or cancel dismissal and continues to own projection refresh scheduling.
- `ConversationPanelController` distinguishes ordinary collapse from focus-loss dismissal. It requests dismissal only for panel key loss or application deactivation and only when the persisted preference is disabled.
- `PetSession` publishes and persists the setting through the existing `PetPreferencesStoring` boundary.
- `PetRootView` adds one native Settings toggle bound directly to `PetSession`.

No renderer, transport, session-response format, dependency, global event monitor, or separate preference model is introduced.

## Reply and Status Behavior

The projection stores at most one response message. The first non-empty text of a newer response replaces the previous response immediately. Streaming revisions update the current response in place using its stable identifier. Empty responses do not erase a retained reply.

Live status remains separate from response history. When a passive status is visible, it occupies the single passive message slot and temporarily hides, without deleting, the retained reply. The composer and waiting row remain interaction controls rather than response-history entries.

Task replacement and disposal continue clearing response and status state immediately for privacy.

## Persistence Setting

`PetPreferences` gains a Boolean preference for keeping the latest reply visible. Its default is `true`, including when the UserDefaults key is absent, so existing installations retain current behavior.

Settings presents a small **Keep Latest Reply Visible** switch. Changing it saves immediately:

- Enabling it cancels any in-progress dismissal and restores the retained reply to full opacity.
- Disabling it does not dismiss an already-passive reply by itself; a subsequent qualifying focus loss starts the fade.

## Focus Loss and Fade Lifecycle

When persistence is disabled, panel key loss or application deactivation requests dismissal. The projection accepts the request only when the retained reply is finalized and there is no live status. A streaming or active reply therefore remains fully visible, and completion after an earlier active-state focus loss does not retroactively start a fade.

An accepted dismissal records its start time. Opacity decreases linearly from `1` to `0` over 30 seconds, with refreshes using the existing scheduler cadence. The reply is removed at 30 seconds. Reopening the conversation clears the dismissal timestamp and restores opacity while the reply still exists.

Explicit Settings presentation, Escape collapse, attention handling, and other existing concealment paths do not independently start this optional fade unless they also produce the existing focus-loss notification. Duplicate focus-loss notifications are idempotent and do not restart the clock.

## Reliability and Safety

- Fade work uses the existing cancellable projection scheduler; no controller timer or detached task is added.
- Reopening, preference changes, task replacement, and disposal cancel obsolete scheduled transitions through the model refresh path.
- Projection mutations remain MainActor-isolated through `ConversationSurfaceModel`.
- The preference contains no conversation content; replies remain memory-only and bounded by the existing response limit.
- Full reply text remains verbatim, non-linkified, and cleared on task replacement.

## Testing

- Projection tests prove that three sequential responses expose only the newest response and preserve stable identity during streaming.
- Projection tests prove immediate linear dismissal, removal at 30 seconds, duplicate-request idempotence, reopening restoration, and no resurrection after removal.
- Status tests prove that live status temporarily replaces the reply in the visible slot without deleting it or beginning dismissal.
- Model/controller tests prove that completed focus loss fades only when persistence is disabled, while active or streaming states remain.
- Preference tests prove a missing key defaults to enabled and changes round-trip through the existing store.
- Settings tests prove the toggle reflects session state and saves through the session setter.
- Run focused conversation and preference tests, the complete macOS suite, `Character/npm run check`, and `git diff --check`.

## Explicit Non-goals

- Custom fade durations or multiple retention modes.
- Preserving more than one reply.
- Dismissing active Thinking, Working, attention, or streaming content.
- Adding a visible scrollbar, new response renderer, or persistent conversation history.
