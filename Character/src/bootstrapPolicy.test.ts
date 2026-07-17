import { describe, expect, it } from "vitest";

import {
  RuntimeRootMismatchError,
  classifyBootstrapFailure,
} from "./bootstrapPolicy";

describe("bootstrap failure policy", () => {
  it("marks a persistent runtime-root mismatch as nonrecoverable", () => {
    expect(
      classifyBootstrapFailure(
        new RuntimeRootMismatchError("Missing character canvas"),
      ),
    ).toEqual({
      code: "runtime_mismatch",
      message: "Missing character canvas",
      recoverable: false,
    });
  });

  it("keeps transient renderer initialization failures recoverable", () => {
    expect(
      classifyBootstrapFailure(new Error("WebGL temporarily unavailable")),
    ).toEqual({
      code: "bootstrap_failed",
      message: "WebGL temporarily unavailable",
      recoverable: true,
    });
  });
});
