import { describe, expect, it, vi } from "vitest";

import { CHARACTER_OPERATIONS } from "./runtimeProtocol";
import { RendererCallbacks } from "./rendererCallbacks";

describe("RendererCallbacks", () => {
  it("publishes the complete ready capability set through one handler", () => {
    const postMessage = vi.fn();
    const callbacks = new RendererCallbacks({ postMessage }, false);

    callbacks.ready();

    expect(postMessage).toHaveBeenCalledWith({
      type: "ready",
      protocolVersion: 1,
      capabilities: CHARACTER_OPERATIONS,
    });
  });

  it("bounds visible errors to 512 Unicode scalars", () => {
    const postMessage = vi.fn();
    const callbacks = new RendererCallbacks({ postMessage }, false);

    callbacks.error("bootstrap_failed", `start${"😀".repeat(600)}`, true);

    const payload = postMessage.mock.calls[0]?.[0] as { message: string };
    expect([...payload.message]).toHaveLength(512);
    expect(payload.message.startsWith("start")).toBe(true);
  });

  it("emits metrics only when constructed for Debug", () => {
    const releasePost = vi.fn();
    const debugPost = vi.fn();
    new RendererCallbacks({ postMessage: releasePost }, false).metrics({
      renderedFrames: 2,
    });
    new RendererCallbacks({ postMessage: debugPost }, true).metrics({
      renderedFrames: 2,
    });

    expect(releasePost).not.toHaveBeenCalled();
    expect(debugPost).toHaveBeenCalledWith({
      type: "metrics",
      protocolVersion: 1,
      counters: { renderedFrames: 2 },
    });
  });
});
