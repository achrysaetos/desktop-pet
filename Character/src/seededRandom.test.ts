import { describe, expect, it } from "vitest";

import { SeededBehaviorRandom } from "./seededRandom";

function values(seed: bigint, count = 12): number[] {
  const random = new SeededBehaviorRandom(seed);
  return Array.from({ length: count }, () => random.next());
}

describe("SeededBehaviorRandom", () => {
  it("produces reproducible values in the half-open unit interval", () => {
    const first = values(0x1234_5678_9abcn);
    const second = values(0x1234_5678_9abcn);
    expect(first).toEqual(second);
    for (const value of first) {
      expect(value).toBeGreaterThanOrEqual(0);
      expect(value).toBeLessThan(1);
    }
  });

  it("restarts the sequence when reseeded", () => {
    const random = new SeededBehaviorRandom(42n);
    const first = Array.from({ length: 8 }, () => random.next());
    random.next();
    random.reseed(42n);
    expect(Array.from({ length: 8 }, () => random.next())).toEqual(first);
  });

  it("produces different sequences for distinct seeds", () => {
    expect(values(1n)).not.toEqual(values(2n));
  });

  it("maps zero to one deterministic nonzero sequence", () => {
    const random = new SeededBehaviorRandom(0n);
    const first = Array.from({ length: 4 }, () => random.next());
    random.reseed(0n);
    expect(Array.from({ length: 4 }, () => random.next())).toEqual(first);
    expect(new Set(first).size).toBeGreaterThan(1);
  });
});
