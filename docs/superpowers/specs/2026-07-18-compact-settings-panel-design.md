# Compact Settings Panel Design

## Goal

Make Settings feel like part of the same minimal floating interface as conversation. Settings must keep every existing control and attention workflow while using the conversation surface's width, fitting its visible content, and avoiding a permanently tall control panel.

## Scope

- Use one shared 300-point width for conversation and Settings.
- Replace the fixed 640-point Settings height with content fitting capped at 420 points and the available screen height.
- Present Task, Character, and Activity as a single-selection accordion.
- Make Settings and conversation visually mutually exclusive while retaining separate panels and controllers.
- Preserve all current controls, attention handling, persistence, accessibility, and outside-dismissal behavior.
- Add no dependency, renderer change, persistence format, or new user preference.

This work does not redesign approval or structured-input cards, change conversation projection rules, or combine the Settings and conversation windows.

## Chosen Architecture

`PetPanelController` and `ConversationPanelController` remain independent. This preserves their different focus, attention, sizing, and lifecycle responsibilities. `CharacterCoordinator`, which already routes character gestures and positions both panels, coordinates which surface is visually present.

Opening Settings collapses the interactive conversation surface using the existing semantic collapse path, preserving its draft, reply, and pet-owned turn state, then suppresses its panel while Settings is visible. A later left-click closes Settings and activates conversation through the existing activation path, including restoration of Thinking/Stop for a pet-owned turn. Ordinary Settings dismissal only removes suppression; it never activates the application or focuses the composer. Any passive reply or live status then follows the existing conversation visibility and persistence rules.

Pending attention continues to force Settings open and suppress conversation. Conversation cannot be activated until the unresolved request is handled.

This approach creates one visual slot without making one window swap unrelated root views or duplicating conversation state in Settings.

## Shared Geometry

Conversation and Settings use a shared surface width of 300 points and a maximum height of 420 points. Settings height is derived from its current visible content and clamped to both that maximum and the screen's visible frame. There is no large minimum height.

While visible, Settings uses the conversation surface's existing screen-aware above/below anchor and follows character movement. It does not add a thought tail or enlarge the character interaction region.

Settings refits and repositions when:

- an accordion section opens or closes;
- attention appears or resolves;
- conditional controls such as Retry or Reconnect appear or disappear;
- content that affects a collapsed summary changes; or
- screen geometry or accessibility display options change.

One general content-fitting policy owns these changes. There are no per-section heights, avatar-specific offsets, or delayed resize workarounds. Content scrolls vertically only after the fitted panel reaches its maximum height.

## Visual Structure

Settings uses one continuous native material surface with a restrained hairline border, the same general corner treatment as conversation, and no nested section cards. Neutral separators divide the header and accordion rows. Color remains limited to meaningful health or attention status.

### Compact header

The large avatar treatment and permanent footer are removed. One compact header contains:

- Desktop Pet identity;
- a status dot and concise health label;
- a quiet Close control; and
- a quiet Quit control.

Reconnect appears only when the connection state makes it useful. Codex version and technical connection details remain available in Activity rather than consuming permanent height.

### Accordion

Task, Character, and Activity are disclosure rows backed by one session-only expansion value: none, Task, Character, or Activity. All ordinary sections default to collapsed, and opening one closes the previously open section.

Each collapsed row shows an icon, title, chevron, and a short secondary summary:

- Task: selected workspace and effective model, constrained to one line.
- Character: avatar and size.
- Activity: current activity state or item count.

Summaries are derived from existing models and introduce no duplicated or persisted state. They truncate gracefully and have complete accessibility values.

### Task content

Task retains folder selection, recent tasks, New, model selection, approval policy, its explanation, resumed-task context, and Keep Latest Reply Visible. Controls use compact native sizing and a layout that remains readable at 300 points.

### Character content

Character retains avatar, size, Click Through, Pause Animations, Reduce Motion, Dancing, Reset Position, and conditional Retry Character. Avatar and size remain full-width segmented controls. Switches become single label-and-trailing-switch rows rather than a cramped two-column grid.

### Activity content

Activity retains the selectable complete response, tool activity, resumed-task context, warnings, errors, and diagnostics. Long content participates in the panel's single bounded vertical scrolling behavior.

### Attention

Attention remains a separate, always-expanded block above the ordinary accordion whenever requests are pending. It is not part of the single-selection accordion and cannot be collapsed while action is required. Existing request controls and validation remain unchanged.

## Interaction Rules

- Right-clicking the character opens Settings in the shared visual slot and suppresses conversation. Repeated right-clicks remain idempotent; they do not add a separate toggle lifecycle.
- Left-clicking while Settings is visible switches directly to conversation.
- Left-clicking otherwise retains the existing conversation activation behavior.
- Settings Close, panel key loss, and application deactivation retain the existing dismissal rules and never focus conversation automatically.
- Status-menu and attention-driven Settings openings remain unconditional.
- Unresolved attention continues to prevent Settings dismissal and conversation activation.
- Accordion expansion is session-only and resets to fully collapsed when the app launches.
- Disclosure and panel resizing use native behavior; no decorative or continuous animation is required. Reduce Motion must not introduce positional animation.

## State and Data Flow

`PetRootView` owns only the session-local accordion selection. Section content continues binding directly to `PetSession` and `CharacterSettingsModel`; no settings proxy or copied form state is introduced.

`PetPanelController` owns content measurement, height clamping, and Settings visibility callbacks. `CharacterCoordinator` uses those visibility transitions to suppress or reveal conversation presentation. `ConversationSurfaceModel` remains the sole owner of conversation surface state and reply dismissal timing.

The shared geometry values live in one small UI metric definition so chat and Settings widths cannot drift independently.

## Reliability and Accessibility

- Disclosure rows use native button and accessibility semantics with expanded/collapsed state.
- Keyboard focus follows the visible section; collapsing a section cannot leave focus in hidden controls.
- VoiceOver receives useful collapsed summaries without duplicate decorative labels.
- Attention controls remain first in reading and keyboard order.
- Dynamic fitting is clamped before applying an AppKit frame, including on small or removed displays.
- Visibility coordination is idempotent under repeated right-click, key-loss, and deactivation notifications.
- Controller callbacks and observers use weak ownership and are cancelled during disposal.
- Switching surfaces never clears drafts, response text, pending requests, or turn ownership.
- No response-controlled markup, external content, new persistence, or expanded WebKit trust boundary is introduced.

## Testing

### View-state and layout tests

- All ordinary sections start collapsed.
- Expanding one section closes the previous section.
- Collapsed summaries reflect existing session and character state.
- Settings uses the shared 300-point width, fits short content without blank space, and clamps overflow at the shared maximum and visible screen bounds.
- Attention remains visible independently of accordion state.

### Interaction and controller tests

- Right-click presents Settings and suppresses conversation.
- Left-click while Settings is visible hides Settings and restores conversation activation.
- Ordinary Settings dismissal never activates or focuses conversation.
- Pending attention keeps Settings visible and conversation unavailable.
- Repeated visibility notifications remain idempotent.
- Disposal releases controllers and cancels observation.

### Functional and accessibility tests

- Every existing Task and Character control still invokes the same model intent.
- Conditional Retry and Reconnect controls refit the panel correctly.
- Activity retains complete selectable responses and diagnostics.
- Disclosure state, summaries, Close, Quit, and attention controls expose correct accessibility labels and state.
- Reduce Motion and Reduce Transparency retain usable native presentation.

Run focused panel and interaction tests, the complete macOS suite, `Character/npm run check`, and `git diff --check`.

## Rejected Alternatives

### One morphing panel

Replacing the root view of one panel would make conversation focus, attention requests, reply persistence, and Settings form state share a lifecycle. It saves a window object but increases coupling and regression risk.

### A vertical Settings-and-chat stack

Showing both surfaces avoids visibility coordination but creates a tall floating column, competes with long replies, and defeats the compactness goal.

### Independent disclosure booleans

Allowing all sections to remain open can recreate the current tall panel and requires extra collapse decisions. One expansion value is smaller, deterministic, and easier to test.
