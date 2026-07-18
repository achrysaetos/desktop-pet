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

## Boundaries

No renderer-to-native geometry protocol is added. The conversation anchor remains based on the fixed character panel frame rather than dynamically measured projected head bounds. This keeps the change local, deterministic, and lightweight.

No changes are made to message ordering, bubble sizing, hit testing, character panel dimensions, persisted normalized positions, or the settings panel.

## Verification

Tests will establish the behavior before implementation:

1. Camera framing with default parameters uses a margin of exactly `1.0`.
2. Conversation placement at the default/reset medium character position selects `above` and uses an 18% overlap.
3. Existing narrow-screen clamping and below-fallback tests continue to pass, with expected coordinates updated only where the new above overlap intentionally applies.
4. Character TypeScript tests and the relevant Swift placement tests pass, followed by the repository's full verification commands.
