# Character Conversation and Control Panel Design

**Status:** Approved

**Date:** 2026-07-17

> Settings geometry, accordion hierarchy, and shared-slot presentation are superseded by [Compact Settings Panel Design](./2026-07-18-compact-settings-panel-design.md). Conversation projection and attention ownership in this document remain current.

## Summary

Desktop Pet will separate conversation from configuration. A new native conversation surface will live directly above the character's head and will be the only place for composing a normal message. When inactive, it becomes a quiet, click-through display of one assistant reply or one replaceable live status, except that an overflowing long reply accepts native scrolling. The existing side panel will become a focused control and attention surface for task selection, approvals, character settings, activity details, diagnostics, and recovery.

The design keeps `PetSession` authoritative for drafts, responses, pending requests, and Codex operations. It does not create another chat or networking layer, modify the VRM renderer, or move security-sensitive actions into the floating thought surface.

## Current Baseline

The current application has two coordinated windows:

- `CharacterPanel` contains the transparent VRM renderer and a native interaction overlay.
- `PetPanel` is a fixed 376-by-640 SwiftUI panel containing status details, task controls, character settings, the current response and tool activity, pending request cards, and the message composer.

A normal character click currently toggles `PetPanel`; a right-click opens it. The panel is placed beside the character and follows character movement. `PetSession.composerText`, `responseText`, `toolActivity`, and `pendingRequests` already provide the required durable UI state.

This coupling makes a casual message require opening the application's densest surface. It also makes configuration, diagnostics, approvals, transcript content, and composition compete for the same narrow vertical layout.

## Goals

- Make clicking the character the direct, intuitive way to start or steer a conversation.
- Place the composer visually above the character's head.
- Keep inactive conversation history quiet, bounded, and visually thought-like.
- Show only assistant replies and useful high-level statuses in passive thoughts.
- Preserve full responses, request details, tool activity, and diagnostics when the user needs them.
- Reorganize the side panel into a clean native macOS control center.
- Keep approvals and structured input complete, safe, and native.
- Preserve drafts through dismissal, movement, panel presentation, and renderer recovery.
- Keep window, timer, message, and event-monitor lifetimes bounded.
- Honor Reduce Motion, Reduce Transparency, keyboard navigation, and VoiceOver.

## Non-goals

- A full transcript permanently floating above the character.
- Independently projecting user prompts, raw commands, tool payloads, file paths, or diagnostics as thoughts.
- Making approvals, permission requests, or arbitrary structured input actionable in thought bubbles.
- Persisting the ephemeral thought stack across launches.
- Adding a second Codex session, network client, or message store.
- Rendering conversation UI inside WebKit or the VRM canvas.
- Adding global input monitoring, an event tap, or a new accessibility permission.
- Reproducing a specific Apple application pixel-for-pixel or introducing custom replacements for standard macOS controls.

## Architectural Decision

Use a dedicated native conversation panel coordinated with the existing character and settings panels.

```text
                         +---------------------------+
                         | ConversationSurfaceModel  |
                         +-------------+-------------+
                                       |
                                       v
Codex app-server -> PetSession -> ConversationPanelController
                         |             |
                         |             +--> ConversationSurfaceView
                         |
                         +--> PetPanelController --> reorganized PetRootView
                         |
                         +--> CharacterCoordinator --> CharacterPanel / WebKit
```

The conversation panel and settings panel have distinct purposes:

- The conversation panel is transient, head-anchored, and limited to conversation entry and passive summaries.
- The settings panel is durable, adjacent to the character, and owns every detailed or security-sensitive interaction.

The character renderer remains unaware of both surfaces.

## Conversation Surface

### Window behavior

`ConversationPanelController` owns one transparent, borderless native panel for the application lifetime. It hosts a SwiftUI `ConversationSurfaceView` and switches between a nonactivating passive presentation and a key composing presentation.

- The tightly fitted passive panel accepts native reply-scrolling input within its visible bounds while remaining nonactivating; it does not create a large invisible click-blocking region.
- Composing mode accepts keyboard and pointer input and focuses the editor immediately.
- Resigning key status collapses the composer without clearing its draft.
- Escape explicitly performs the same collapse.
- No global click monitor is needed.
- The panel never becomes the application's main window.
- Hiding the surface orders it out instead of recreating it.

The conversation surface is approximately 300 points wide and content-sized vertically. Its final width may be tuned during visual verification, but it must remain compact enough to read as part of the character rather than as a separate application window.

### Placement

The surface is centered above the character's head with a small gap and a restrained two-dot thought connection. Placement uses the character frame, selected character size, and the active display's visible frame.

- Horizontal placement is clamped into the visible frame.
- Character movement, size changes, screen changes, and display removal recompute placement.
- Above-head placement is preferred consistently.
- If there is genuinely insufficient usable space above, the general placement policy may place it below the character rather than allowing inaccessible content off-screen.
- The settings panel and conversation panel use the same screen-geometry inputs but have independent placement results.

### Passive presentation

Passive mode contains no composition or action controls and shows one assistant reply or one replaceable live status:

- The current item is closest to the character.
- A short reply keeps its intrinsic height; a long reply keeps its complete text in the bounded native vertical viewport.
- A new reply immediately replaces the previously retained reply.
- When a task replacement or status change leaves no useful content, the entire panel orders out and leaves only the character visible.

Streaming response changes update one stable thought at a bounded cadence. They do not generate one item per response delta and do not continuously resize the window for tiny updates. Turn completion finalizes the latest reply but does not itself begin expiration.

Reply retention and dismissal follow [Single Reply Persistence](2026-07-18-single-reply-persistence-design.md). The passive surface retains one assistant reply. Live status temporarily occupies that slot without deleting the reply. The latest reply persists by default; when the persisted setting is disabled, a completed reply begins an immediate linear 30-second fade after genuine conversation focus loss. Reopening cancels the fade.

Live statuses such as "Thinking..." are replaceable state, not historical messages. They disappear or change when the underlying state changes. Optional completed-reply dismissal never applies to live approval or input status, and attention remains authoritative in the settings panel until the request is resolved.

### Display content policy

Thoughts may contain:

- Verbatim, plain-text assistant responses.
- A small allowlist of deterministic application statuses, such as ready, thinking, approval needed, or input needed.

Thoughts never independently project:

- The user's prompt.
- Commands, tool names or output, file paths, diffs, approval payloads, or diagnostics.
- HTML or rendered Markdown.

The conversation projection keeps the current assistant reply verbatim and only in memory; it does not parse Markdown or turn URLs, paths, tools, or diagnostics into interactive content. It never separately projects operational payloads, although those diagnostic-like strings may be present if the assistant's own reply includes them. Every reply uses one intrinsically sized vertical scroll container capped at 120 points, so short text has no reserved blank space and overflow begins at one consistent rendered height. The native indicator stays hidden, while trackpad and wheel scrolling remain available; there is no horizontal scroll or second content truncation. Measured overflow, rather than transient AppKit subview presence, controls whether a passive reply accepts mouse events. This avoids an excerpt/fallback path and favors complete replies, but means sensitive content present in an assistant reply can be visible while the floating surface is on screen. The complete selectable response remains available in the settings panel's Activity disclosure.

### Active composer

A click that ends below the existing drag threshold activates the conversation surface. Dragging continues to move the character and does not activate conversation. Clicking an already active character restores composer focus.

The composer:

- Starts at one line and grows to at most four lines.
- Uses `PetSession.composerText` directly so dismissal never loses the draft.
- Uses Return for a newline and Command-Return to submit, matching the current application behavior.
- Uses a quiet send control with a clear accessibility label and tooltip.
- Collapses immediately after a successful submit and changes to a live thinking status.
- Collapses on Escape or click-away while preserving the draft.

When a pet-owned turn can be steered, the same composer submits steering text and exposes a quiet Stop control. When work is externally owned, the app is disconnected, no folder is selected, or another condition prevents submission, clicking the character presents a compact explanatory status instead of a misleading enabled editor. Reconnect, folder selection, and other recovery operations remain in the settings panel.

Click Through intentionally makes all direct character interaction unavailable. The menu-bar status item remains the guaranteed recovery route for opening the settings panel and turning Click Through off.

## Conversation State and Data Flow

`ConversationSurfaceModel` is a main-actor observable presentation model. It owns only:

- `hidden`, `passive`, `composing`, or `waiting` surface state.
- At most one reply display-message value plus one replaceable live status.
- The identity of the current streaming item.
- Dismissal scheduling metadata for the retained reply.

`PetSession` remains the single source of truth for:

- Composer draft text.
- Full response text and revisions.
- Turn ownership and ability to send or steer.
- Pending requests and responding state.
- Connection, task, and health state.
- Tool activity and error detail.

The model observes presentation-neutral session changes and projects only the content allowed by the display policy. It does not issue Codex requests directly; user intents call the existing `PetSession.send`, `steer`, and `stop` operations.

One bounded projection-owned scheduler wakes for the next required dismissal transition instead of creating a controller timer. Scheduled work is cancelled when the model is disposed. Streaming projection is rate-limited, and disposal removes all observations and window references.

Conceptual state flow:

```text
hidden -- useful response/status --> passive
passive -- character click -------> composing
composing -- send ----------------> waiting
waiting -- turn update -----------> passive/thinking
composing -- Escape/resign key ---> passive or hidden
any -- approval/input request ----> passive status + settings panel presentation
passive -- content cleared -------> hidden
```

## Character Interaction Changes

The native interaction overlay remains responsible for distinguishing clicks from drags and for forwarding hover to the renderer.

- Normal left-click requests conversation activation rather than toggling the settings panel.
- Right-click opens the settings panel directly.
- Accessibility press requests conversation activation.
- Drag behavior, drag threshold, hover throttling, and direct-interaction renderer state remain unchanged.

`CharacterCoordinator` creates and retains the conversation controller, routes interaction intents, and requests placement updates. It does not own message expiration or response display-projection rules.

## Settings and Attention Panel

The side panel becomes a native control center rather than a permanently expanded chat window. It grows modestly from 376 points to approximately 420 points wide and uses a screen-aware height capped around 640 points. The content scrolls as one form when the available display height is smaller.

The panel uses one continuous material surface, system controls, thin separators, secondary section labels, consistent 16-point outer margins, and an 8-point row rhythm. It avoids a sidebar, tabs, nested card stacks, custom switches, and decorative color. Color is reserved for meaningful status.

### Header

The header contains:

- Application identity.
- One concise health line.
- Collapse and Quit controls.

Detailed model, sandbox, path, and version fields do not appear in the header.

### Attention

An Attention section appears directly below the header only when there is a pending approval, permission request, structured question, missing setup, or recoverable failure.

Existing detailed request cards and safe response controls remain native and complete. The panel opens automatically for attention without activating the application or stealing keyboard focus. Once the user interacts with it, normal key focus applies.

### Task

The Task section contains:

- Workspace folder selection.
- Current or recent thread selection.
- New Thread.
- Model selection.
- Approval policy selection and its concise explanatory text.

Controls align to a consistent grid and use standard control sizes.

### Character

The Character section keeps all character settings visible and organized:

- Avatar and size use compact segmented controls.
- Click Through, Pause Animations, Reduce Motion, and Dancing use standard trailing switches.
- Reset Position is a quiet secondary action.
- Retry Character appears only when the renderer can be retried.
- Dancing remains visibly disabled with a short explanation when effective reduced motion suppresses it.

### Activity

Activity shows one compact current-state summary by default. A disclosure reveals:

- The full latest selectable response.
- Tool activity.
- Resumed-thread context.
- Operational errors and warnings.
- Technical status and diagnostics currently shown permanently by `statusPanel`.

This preserves existing information and copyability while removing it from the default visual hierarchy. The disclosure state is session-only and defaults to collapsed at launch.

### Footer

The footer shows connection status and Codex version on the left. Reconnect appears on the right and becomes visually prominent only when it is useful.

## Menu and Window Behavior

- Left-clicking the character activates conversation.
- Right-clicking the character opens the settings panel.
- The status item continues to offer exactly Open Panel and Quit.
- Approvals and structured input automatically present the settings panel without focus theft.
- The settings panel retains its adjacent, display-aware placement and follows character movement while visible.
- The conversation surface moves with the character independently of settings-panel visibility.

## Visual and Accessibility System

The design uses native macOS materials and controls rather than custom approximations.

- System type and semantic foreground styles.
- Continuous 14-to-16-point corners for the conversation surface.
- A subtle hairline border and restrained window shadow.
- Neutral surfaces during normal operation.
- Accent color only for focus, send, or meaningful status.
- Approximately 150-millisecond opacity and small scale transitions.
- Reduce Motion removes positional and scale movement, retaining only necessary opacity changes.
- Reduce Transparency replaces material with an appropriate opaque system background.
- VoiceOver announces finalized replies and attention-state changes, not every streaming delta.
- Every composer action and status has a meaningful accessibility label.
- Keyboard focus order follows the visible hierarchy and never enters passive thoughts.

## Reliability, Privacy, and Security

- The conversation surface is native SwiftUI/AppKit and does not expand the WebKit trust boundary.
- Display text is plain text; no response-controlled markup or command action is created.
- Raw tool and request payloads remain in `PetSession` and existing request views; they are not independently projected into thoughts.
- The thought buffer is bounded and never persisted; it holds the visible verbatim replies without adding a content-truncation layer.
- Full drafts and responses are not copied into a persistent second store.
- Window placement is a general screen-geometry policy, not a collection of avatar- or display-specific offsets.
- Window observers, Combine subscriptions, and scheduled work are cancelled during disposal.
- Tightly fitted passive panels accept native reply-scrolling input within their visible bounds while remaining nonactivating, without creating a large invisible click-blocking region.
- Auto-presented attention does not unexpectedly take focus from another application.
- Renderer failure and WebView recovery cannot erase the native draft or prevent settings-panel access.

The floating surface can contain complete assistant text that may itself be sensitive. Its bounded vertical viewport and non-persistence do not provide screen-sharing privacy. The latest reply persists by default until replacement or task replacement; the optional focus-loss fade reduces, but does not eliminate, this exposure. Verbatim display therefore increases the screen-sharing trade-off compared with an excerpt; a separate privacy mode would require an explicit product decision and is outside this scope.

## Rejected Alternatives

### Expand the character window upward

Putting conversation UI inside `CharacterPanel` would couple text layout to the WebKit renderer's viewport, avatar scaling, transparent hit-testing, dragging, and screen clamping. It would also enlarge the invisible character interaction region. The apparent reduction in window count would create tighter and more brittle responsibilities.

### Reuse the settings panel as a morphing conversation window

Moving and collapsing `PetPanel` above the character would make one window alternate between a minimal thought bubble and a dense control form. Settings placement would vary with conversation state, transitions would be visually heavy, and approvals could compete with the composer. It does not give either surface a clear role.

### Put actions in thought bubbles

Approvals and structured requests need complete context, robust focus handling, and existing native validation. Adding actions to the passive surface would increase visual weight and duplicate security-sensitive UI. The thought may announce attention, but the settings panel owns the action.

## Test Plan

### Pure model tests

- User prompts and independently projected operational payloads are excluded; verbatim assistant replies may themselves contain tools, paths, or diagnostic-like strings.
- Streaming revisions coalesce into one stable display item.
- Finalization does not start expiration or duplicate the response; qualified focus loss may dismiss a completed reply when persistence is disabled.
- Reply count never exceeds one, with one replaceable live status.
- Dismissal is idempotent, linear over 30 seconds, and cancellable by reopening or enabling persistence.
- Live statuses replace rather than accumulate.
- Scheduler cancellation prevents post-disposal changes.
- Draft content is never owned or cleared by the presentation model.

### Interaction and controller tests

- A click activates the composer; a drag does not.
- Right-click opens the settings panel.
- Accessibility press activates conversation.
- Passive mode remains nonactivating while its visible reply viewport accepts native scrolling input.
- Active mode can become key and focuses the editor.
- Escape and resigning key status collapse while preserving the draft.
- Submit, steer, and Stop call the existing session operations correctly.
- Pending requests collapse composition and present the settings panel without forcing application activation.
- Disposal removes observations and scheduled work.

### Placement tests

- Above-head placement is correct for every character size.
- Horizontal clamping stays inside each display's visible frame.
- Insufficient top space uses the defined fallback placement.
- Character movement and display changes update both panels without feedback loops.
- Removing the current display resolves both windows onto a remaining display.

### Settings-panel tests

- The default hierarchy contains Header, Task, Character, collapsed Activity, and Footer.
- Attention appears only when actionable and precedes all ordinary sections.
- Full response and tool information remain available through Activity.
- Diagnostics default to collapsed and do not persist across launch.
- Character settings publish existing model intents without duplicating coordinator state.
- Reconnect visibility and enabled state match session state.

### Accessibility and hosted verification

- Reduce Motion removes movement without preventing state changes.
- Reduce Transparency produces a readable opaque surface.
- VoiceOver labels and announcements are bounded and meaningful.
- Keyboard navigation reaches every active control but never passive thoughts.
- A hosted test verifies passive transparency, active focus, click-away collapse, and settings-panel attention presentation.
- Existing character rendering, recovery, click-through, approval, session, and lifecycle suites continue to pass.

## Acceptance Criteria

- With no recent useful message, the idle desktop shows only the character.
- A normal character click produces a focused composer above the character without opening the settings panel.
- Sending collapses the composer and produces one bounded thinking/response thought.
- Escape and click-away preserve the draft.
- Passive thoughts show verbatim assistant replies and allowlisted statuses in one shared slot. A completed reply persists by default or, when persistence is disabled, fades for 30 seconds after genuine focus loss; reopening cancels the fade. Replies use intrinsic height up to a fixed 120-point vertical viewport; measured overflow enables wheel and trackpad scrolling without a visible indicator.
- User prompts and independently projected operational payloads never appear in passive thoughts; verbatim replies may contain such strings.
- Right-click opens the reorganized settings panel.
- Approvals and structured questions open the complete native attention UI automatically without stealing application focus.
- Full latest response, tool activity, and diagnostics remain accessible in the panel.
- Character settings remain complete and easier to scan.
- Conversation and settings placement remains usable across character sizes, screen edges, and display changes.
- No new network layer, WebKit surface, persistent message store, global event monitor, or accessibility permission is introduced.
