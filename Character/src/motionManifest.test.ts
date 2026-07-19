import { describe, expect, it } from "vitest";

import rawManifest from "../motion-manifest.json";
import {
  AVATARS,
  DEFAULT_IDLE_MOTION_ID,
  MOTIONS,
  bootstrapMotions,
  parseMotionManifest,
  productionMotions,
} from "./motionManifest";

describe("motion manifest", () => {
  it("contains two avatars and all 52 unique VRMA paths", () => {
    expect(AVATARS.map(({ id }) => id)).toEqual(["female", "male"]);
    expect(MOTIONS).toHaveLength(52);
    expect(new Set(MOTIONS.map(({ id }) => id)).size).toBe(52);
    expect(new Set(MOTIONS.map(({ path }) => path)).size).toBe(52);
  });

  it("locks the required curation", () => {
    expect(DEFAULT_IDLE_MOTION_ID).toBe("standing_idle");
    expect(MOTIONS.find(({ id }) => id === "v2_idle_transition")?.availability)
      .toBe("quarantined");
    expect(MOTIONS.find(({ id }) => id === "v2_texting")).toMatchObject({
      availability: "explicitOnly",
      premise: "phone",
    });
    expect(MOTIONS.find(({ id }) => id === "v2_listening_to_music"))
      .toMatchObject({ availability: "explicitOnly", premise: "music" });
    expect(MOTIONS.filter(({ role }) => role === "dance"))
      .toHaveLength(7);
    expect(MOTIONS.filter(({ role }) => role === "dance").every(
      ({ loop, reducedMotionSafe }) => loop === "once" && !reducedMotionSafe,
    )).toBe(true);
    expect(bootstrapMotions().every(
      ({ availability, premise }) => availability === "enabled" && premise === "none",
    )).toBe(true);
    expect(productionMotions().some(({ availability }) => availability === "quarantined"))
      .toBe(false);
    expect(Object.isFrozen(MOTIONS)).toBe(true);
    expect(Object.isFrozen(bootstrapMotions())).toBe(true);
    expect(Object.isFrozen(productionMotions())).toBe(true);
  });

  it.each([
    ["duplicate IDs", duplicateMotion(rawManifest)],
    ["traversal", replacePath(rawManifest, "../escape.vrma")],
    ["URL", replacePath(rawManifest, "https://example.com/a.vrma")],
    ["bad extension", replacePath(rawManifest, "motions/a.glb")],
    ["nested motion path", replacePath(rawManifest, "motions/nested/a.vrma")],
    ["bad bootstrap premise", replaceBootstrapPremise(rawManifest, "phone")],
    ["missing bootstrap idle", removeBootstrapIdle(rawManifest)],
  ])("rejects %s", (_label, value) => {
    expect(() => parseMotionManifest(value)).toThrow();
  });
});

function mutateManifest(
  value: typeof rawManifest,
  mutate: (copy: typeof rawManifest) => void,
): unknown {
  const copy = structuredClone(value);
  mutate(copy);
  return copy;
}

function duplicateMotion(value: typeof rawManifest): unknown {
  return mutateManifest(value, (copy) => {
    copy.motions[1]!.id = copy.motions[0]!.id;
  });
}

function replacePath(value: typeof rawManifest, path: string): unknown {
  return mutateManifest(value, (copy) => {
    copy.motions[0]!.path = path;
  });
}

function replaceBootstrapPremise(
  value: typeof rawManifest,
  premise: "phone" | "music",
): unknown {
  return mutateManifest(value, (copy) => {
    const motion = copy.motions.find(({ preload }) => preload === "bootstrap")!;
    motion.premise = premise;
  });
}

function removeBootstrapIdle(value: typeof rawManifest): unknown {
  return mutateManifest(value, (copy) => {
    const idle = copy.motions.find(
      ({ role, preload }) => role === "idle" && preload === "bootstrap",
    )!;
    idle.preload = "lazy";
  });
}
