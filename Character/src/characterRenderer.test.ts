import { describe, expect, it } from "vitest";

import { effectivePixelRatio } from "./characterRenderer";

describe("character renderer policy", () => {
  it("defensively clamps configured pixel density to 0.5 through 1.5", () => {
    expect(effectivePixelRatio(3, 2)).toBe(1.5);
    expect(effectivePixelRatio(0.25, 2)).toBe(0.5);
    expect(effectivePixelRatio(1.25, 2)).toBe(1.25);
    expect(effectivePixelRatio(1, Number.NaN)).toBe(1);
  });
});
