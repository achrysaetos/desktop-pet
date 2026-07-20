import { describe, expect, it } from "vitest";

import { AUDITION_ONLY_MOTIONS } from "./developmentMotionCatalog.generated";
import { PRODUCTION_MOTIONS } from "./productionMotionCatalog.generated";
import { QUARANTINED_MOTIONS } from "./quarantinedMotionCatalog.generated";

describe("production character catalog", () => {
  it("is generated into exact, non-overlapping release cohorts", () => {
    expect(PRODUCTION_MOTIONS).toHaveLength(7);
    expect(AUDITION_ONLY_MOTIONS).toHaveLength(38);
    expect(QUARANTINED_MOTIONS).toHaveLength(7);
    const allIds = [
      ...PRODUCTION_MOTIONS,
      ...AUDITION_ONLY_MOTIONS,
      ...QUARANTINED_MOTIONS,
    ].map(({ id }) => id);
    expect(new Set(allIds).size).toBe(52);
  });

  it("declares every motion unsafe for reduced-motion playback", () => {
    expect([
      ...PRODUCTION_MOTIONS,
      ...AUDITION_ONLY_MOTIONS,
      ...QUARANTINED_MOTIONS,
    ].every(({ reducedMotionSafe }) => !reducedMotionSafe)).toBe(true);
  });
});
