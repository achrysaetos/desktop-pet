import { describe, expect, it } from "vitest";

import html from "../index.html?raw";
import { CHARACTER_VITE_CONFIG } from "../vite.config";

describe("production character entry", () => {
  it("builds relocatable URLs without production source maps", () => {
    expect(CHARACTER_VITE_CONFIG).toMatchObject({
      base: "./",
      build: { sourcemap: false },
    });
  });

  it("contains only the render canvas and a strict local-only policy", () => {
    expect(html).toMatch(/<canvas\s+id="character-canvas"/);
    expect(html).toContain('src="./src/main.ts"');
    expect(html).toContain("default-src 'none'");
    expect(html).toContain("connect-src 'self'");
    expect(html).not.toContain("<select");
    expect(html).not.toContain("<button");
    expect(html).not.toContain('id="controls"');
  });
});
