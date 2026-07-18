# Tight Character Framing and Conversation Overlap

## Goal

Make the character window visually as tight as the existing static avatar bounds permit and move the conversation surface substantially lower so its tail may overlap the character. Preserve the current scale choices, screen clamping, fallback renderer, and conversation lifecycle.

## Character framing

The native panel, WebView, viewport, and canvas already fill one another without layout padding. The remaining intentional visual inset comes from the Three.js camera fit margin.

Change the default camera fit margin from `1.15` to `1.0`. The camera will continue to fit the complete static `Box3` avatar bounds and account for model depth, but it will add no extra animation safety margin. Animated limbs may touch or cross the canvas edge; that is accepted by this design.

The fixed character panel sizes remain unchanged:

- Small: 160 × 256
- Medium: 220 × 352
- Large: 280 × 448

## Conversation placement

Keep the conversation surface horizontally centered on the character. Replace the positive gap above the character with a proportional overlap equal to 18% of the character panel height. The bottom edge of an above-positioned conversation surface will therefore sit inside the top portion of the character panel.

For the default medium character, the overlap is 63.36 points. Proportional placement keeps the relationship consistent across all scales and avoids scale-specific constants.

The placement policy still:

- Prefers the overlapping above position when it fits within the inset visible screen frame.
- Falls back below when the overlapping above position does not fit.
- Chooses the side with more room and clamps when neither candidate fully fits.
- Uses the existing below-position gap without adding overlap there.

This makes the default/reset character position compatible with an above conversation surface while allowing the bubble tail to visually enter the character area.

## Conversation interaction

The conversation surface is a compact, one-line composer by default. Return and keypad Enter submit the non-empty draft; Shift+Return adds an explicit hard newline. The composer grows only for those hard newlines, up to four lines. Command+Return also submits, Escape collapses the surface, and marked-text IME composition always takes precedence over shortcut handling.

Submitting immediately replaces the composer with a `Thinking…` row and a Stop icon. Stop becomes available only once the pet owns the turn, is disabled while a successful interrupt awaits completion, and is restored if that interrupt fails. The active-turn surface offers no steering control; steering remains a session capability rather than chat UI.

The panel does not collapse merely because a send starts. It stays interactive during waiting. Composer focus is restored after completion only while the same task is still selected, the panel remains key, no attention is pending, and the controller has not been disposed. Outside interaction, app deactivation, Settings presentation, required attention, task replacement, and disposal all suppress delayed refocus.

Reply retention and dismissal follow [Single Reply Persistence](2026-07-18-single-reply-persistence-design.md). The passive surface retains one assistant reply. Live status temporarily occupies that slot without deleting the reply. The latest reply persists by default; when the persisted setting is disabled, a completed reply begins an immediate linear 30-second fade after genuine conversation focus loss. Reopening cancels the fade.

Character clicks keep their assigned entry points: left opens chat and right opens Settings. Repeated clicks may reopen or refocus the appropriate surface; they are not character-click toggles.

## Settings dismissal

Settings dismissal is owned narrowly by `PetPanelController`. An ordinary visible Settings panel persists `isCollapsed = true` and hides when its panel resigns key or the application deactivates. Programmatic hiding and repeated notifications are harmless no-ops after the panel is hidden. No global event monitor is used.

Required attention is the exception: outside dismissal is blocked and Settings remains presented until the request is resolved. Status-menu and attention entry points continue to open Settings unconditionally.

## Boundaries

No renderer-to-native geometry protocol is added. The conversation anchor remains based on the fixed character panel frame rather than dynamically measured projected head bounds. This keeps the change local, deterministic, and lightweight.

No changes are made to character panel dimensions, persisted normalized positions, or the active-turn steering API.

## Verification

Tests will establish the behavior before implementation:

1. Camera framing with default parameters uses a margin of exactly `1.0`.
2. Conversation placement at the default/reset medium character position selects `above` and uses an 18% overlap.
3. Composer shortcut, height, waiting/Stop, conditional-refocus, single-reply retention, and focus-loss dismissal tests cover the interaction lifecycle.
4. An ordinary Settings panel collapses and persists state on key loss or application deactivation; required attention keeps it open, without retaining the controller through notification observers.
5. Character TypeScript tests and the relevant Swift placement and panel tests pass, followed by the repository's full verification commands.
