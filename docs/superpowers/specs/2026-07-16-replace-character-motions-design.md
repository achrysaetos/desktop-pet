# Replace Character Motions

## Goal

Replace the seven existing Character VRMA motions with the six newly supplied
motions. The Character harness must expose only the new set and retain its
current persistent-motion and one-shot playback behavior.

## Motion Catalog

The new files will be normalized to the repository's existing snake-case asset
naming convention and catalogued as follows:

| Motion ID | UI label | Asset path | Role |
| --- | --- | --- | --- |
| `standing_idle` | Standing Idle | `motions/standing_idle.vrma` | Persistent |
| `arms_hip_hop_dance` | Arms Hip Hop Dance | `motions/arms_hip_hop_dance.vrma` | One-shot |
| `snake_hip_hop_dance` | Snake Hip Hop Dance | `motions/snake_hip_hop_dance.vrma` | One-shot |
| `talking` | Talking | `motions/talking.vrma` | One-shot |
| `thoughtful_head_nod` | Thoughtful Head Nod | `motions/thoughtful_head_nod.vrma` | One-shot |
| `thoughtful_head_shake` | Thoughtful Head Shake | `motions/thoughtful_head_shake.vrma` | One-shot |

`standing_idle` becomes the initial and fallback motion. When any of the other
five motions completes, the controller crossfades back to `standing_idle` using
the existing playback behavior.

## Asset Replacement

Rename the six newly supplied files to their catalog paths above. Remove the
seven obsolete files: `model_pose.vrma`, `full_body.vrma`, `greeting.vrma`,
`peace_sign.vrma`, `shoot.vrma`, `spin.vrma`, and `squat.vrma`. No compatibility
aliases for the old motion IDs or paths will remain.

## Code and Documentation Changes

Update the typed catalog constants and any tests that refer to the old motion
IDs, paths, counts, or default motion. The UI will continue to build its buttons
from the catalog, so no separate UI structure is needed. Update the Character
README to describe six total motions, Standing Idle as the default, five
one-shots, and six expected VRMA network requests.

## Verification

Use a test-first catalog change: update the catalog expectation and confirm it
fails against the old catalog before changing production code. Then run the
complete Character test and build checks. Finally, search the Character source,
tests, documentation, and motion directory to confirm that no old motion ID or
asset path remains.
