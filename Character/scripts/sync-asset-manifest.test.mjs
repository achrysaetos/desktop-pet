import { describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import { renderCatalog, validateManifest } from "./sync-asset-manifest.mjs";

const productionIds = [
  "standing_idle", "standing_greeting", "quick_formal_bow", "thankful",
  "weight_shift", "neck_stretching", "looking_down", "look_around",
  "shoulder_rubbing", "happy", "looking_behind", "listening_to_music",
  "texting", "bashful", "thinking", "excited", "hand_raising",
  "acknowledging", "nod", "head_nod_yes", "lengthy_head_nod",
  "relieved_sigh", "head_shake", "shaking_head_no", "reacting", "pouting",
  "fist_pump", "clapping", "victory", "arms_dance", "snake_dance",
];

describe("asset manifest", () => {
  it("contains one persistent idle, thirty one production motions, and one quarantine", () => {
    expect(validateManifest(manifest)).toEqual([]);
    expect(manifest.motions.filter(({ availability }) => availability === "production")
      .map(({ id }) => id)).toEqual(productionIds);
    expect(manifest.motions.filter(({ availability }) => availability === "quarantined")
      .map(({ id }) => id)).toEqual(["idle_transition"]);
    expect(manifest.motions.filter(({ role, availability }) =>
      role === "persistent" && availability === "production"
    ).map(({ id }) => id)).toEqual(["standing_idle"]);
  });

  it("renders a stable const catalog", () => {
    expect(renderCatalog(manifest)).toContain("export const GENERATED_MOTIONS");
    expect(renderCatalog(manifest)).toContain('id: "standing_idle"');
    expect(renderCatalog(manifest)).toContain('id: "idle_transition"');
  });

  it("reports invalid manifest records deterministically", () => {
    expect(validateManifest({
      avatars: [{ id: "Female", label: "Female", path: "models/../female.vrm" }],
      motions: [{
        id: "standing_idle",
        label: "Idle",
        path: "motions/idle.vrma",
        role: "persistent",
        loop: "once",
        availability: "production",
        unexpected: true,
      }],
    })).toEqual([
      'avatars[0].id must match ^[a-z][a-z0-9_]*$',
      'avatars[0].path must not contain . or .. segments',
      'motions[0] has unknown key "unexpected"',
      'motions[0] role "persistent" must use loop "repeat"',
    ]);
  });
});
