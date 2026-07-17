import { describe, expect, it } from "vitest";

import html from "../index.html?raw";
import {
  CHARACTER_VITE_CONFIG,
  classicFileEntry,
} from "../vite.config";
import mainSource from "./main.ts?raw";

describe("production character entry", () => {
  it("builds relocatable URLs without production source maps", () => {
    expect(CHARACTER_VITE_CONFIG).toMatchObject({
      base: "./",
      build: { sourcemap: false },
    });
    expect(classicFileEntry(`
      <script type="module" crossorigin src="./assets/index-hash.js"></script>
      <link rel="stylesheet" crossorigin href="./assets/index-hash.css">
    `)).toBe(`
      <script defer src="./assets/index-hash.js"></script>
      <link rel="stylesheet" href="./assets/index-hash.css">
    `);
  });

  it("contains only the render canvas and a strict local-only policy", () => {
    expect(html).toMatch(/<canvas\s+id="character-canvas"/);
    expect(html).toContain('src="./src/main.ts"');
    expect(html).toContain("default-src 'none'");
    expect(html).toContain(
      "connect-src 'self' blob: desktop-pet-asset:",
    );
    expect(html).toContain("desktop-pet-asset:");
    expect(html).not.toContain("<select");
    expect(html).not.toContain("<button");
    expect(html).not.toContain('id="controls"');
  });

  it("waits for native configuration and surfaces renderer failures", () => {
    expect(mainSource).toContain("installCharacterFacade");
    expect(mainSource).toContain("classifyBootstrapFailure");
    expect(mainSource).toContain("context_lost");
    expect(mainSource).toContain('runtime?.suspend("newest")');
    expect(mainSource).toContain("resumeAndSignalReady");
    expect(mainSource).toContain("reportError:");
    expect(mainSource).toContain("onDispose: clearMetricsTimer");
    expect(mainSource).not.toContain('controller.initialize("female")');
    expect(mainSource.indexOf("try {")).toBeLessThan(
      mainSource.indexOf('requiredElement("character-canvas"'),
    );

    const catchStart = mainSource.indexOf("} catch (error) {");
    const catchEnd = mainSource.indexOf("let tornDown", catchStart);
    const catchBlock = mainSource.slice(catchStart, catchEnd);
    expect(catchBlock).toContain("classifyBootstrapFailure");
    expect(catchBlock).toContain("callbacks.error");
    expect(catchBlock).not.toContain("callbacks.ready");
  });
});
