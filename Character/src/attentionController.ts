import type { NormalizedPointer } from "./protocol";

export type AttentionTarget =
  | "neutral"
  | "user"
  | "panel"
  | "work"
  | "pointer"
  | "ambient";

export interface ResolvedAttention {
  target: AttentionTarget;
  point: NormalizedPointer | null;
  stableDuringPerform: boolean;
  blinkRequested: boolean;
}

interface PointerAttention {
  point: NormalizedPointer;
  endsAt: number;
}

const POINTER_DWELL_MILLISECONDS = 900;
const POINTER_HABITUATION_MILLISECONDS = 4_000;
const SHARP_SPEED_UNITS_PER_SECOND = 0.9;
const SPEED_COMPARISON_TOLERANCE = 1e-12;
const QUIET_MILLISECONDS = POINTER_DWELL_MILLISECONDS;

export class AttentionController {
  private lastNow = Number.NEGATIVE_INFINITY;
  private lastPointer: NormalizedPointer | null = null;
  private lastPointerAt: number | null = null;
  private pointerWasPersonal = false;
  private pointerAttention: PointerAttention | null = null;
  private pointerHabituatedUntil = Number.NEGATIVE_INFINITY;
  private resolvedTarget: AttentionTarget | null = null;

  public observePointer(
    pointer: NormalizedPointer | null,
    nowMilliseconds: number,
    directInteraction = false,
  ): void {
    if (!this.acceptTime(nowMilliseconds)) {
      return;
    }

    if (pointer === null) {
      this.lastPointer = null;
      this.lastPointerAt = nowMilliseconds;
      this.pointerWasPersonal = false;
      return;
    }

    const personal = isPersonal(pointer);
    const enteredPersonal = personal && !this.pointerWasPersonal;
    const sharpAfterQuiet = this.isSharpAfterQuiet(pointer, nowMilliseconds);

    if (this.pointerAttention !== null && nowMilliseconds < this.pointerAttention.endsAt) {
      this.pointerAttention.point = copyPointer(pointer);
    } else if (
      nowMilliseconds >= this.pointerHabituatedUntil &&
      (directInteraction || enteredPersonal || sharpAfterQuiet)
    ) {
      const endsAt = nowMilliseconds + POINTER_DWELL_MILLISECONDS;
      this.pointerAttention = { point: copyPointer(pointer), endsAt };
      this.pointerHabituatedUntil = endsAt + POINTER_HABITUATION_MILLISECONDS;
    }

    this.lastPointer = copyPointer(pointer);
    this.lastPointerAt = nowMilliseconds;
    this.pointerWasPersonal = personal;
  }

  public resolve(input: {
    nowMilliseconds: number;
    semanticTarget: Exclude<AttentionTarget, "pointer">;
    panelSide: "left" | "right" | null;
    reducedMotion: boolean;
    stableDuringPerform: boolean;
  }): ResolvedAttention {
    const now = this.monotonicTime(input.nowMilliseconds);
    if (
      this.pointerAttention !== null &&
      now >= this.pointerAttention.endsAt
    ) {
      this.pointerAttention = null;
    }
    if (input.reducedMotion) {
      this.pointerAttention = null;
    }

    const semanticWins = input.semanticTarget !== "neutral" &&
      input.semanticTarget !== "ambient";
    const target = semanticWins || this.pointerAttention === null
      ? input.semanticTarget
      : "pointer";
    const point = target === "pointer"
      ? copyPointer(this.pointerAttention!.point)
      : semanticPoint(target, input.panelSide);
    const blinkRequested = this.resolvedTarget !== null &&
      this.resolvedTarget !== target;
    this.resolvedTarget = target;

    return {
      target,
      point,
      stableDuringPerform: input.stableDuringPerform,
      blinkRequested,
    };
  }

  public reset(nowMilliseconds: number): void {
    const baseline = Number.isFinite(nowMilliseconds)
      ? Math.max(nowMilliseconds, this.lastNow)
      : this.lastNow;
    this.lastNow = Number.isFinite(baseline) ? baseline : Number.NEGATIVE_INFINITY;
    this.lastPointer = null;
    this.lastPointerAt = null;
    this.pointerWasPersonal = false;
    this.pointerAttention = null;
    this.pointerHabituatedUntil = this.lastNow;
    this.resolvedTarget = null;
  }

  private isSharpAfterQuiet(
    pointer: NormalizedPointer,
    nowMilliseconds: number,
  ): boolean {
    if (this.lastPointer === null || this.lastPointerAt === null) {
      return false;
    }
    const elapsedMilliseconds = nowMilliseconds - this.lastPointerAt;
    if (elapsedMilliseconds < QUIET_MILLISECONDS) {
      return false;
    }
    const distance = Math.hypot(
      pointer.x - this.lastPointer.x,
      pointer.y - this.lastPointer.y,
    );
    const speed = distance * 1_000 / elapsedMilliseconds;
    return Number.isFinite(speed) &&
      speed + SPEED_COMPARISON_TOLERANCE >= SHARP_SPEED_UNITS_PER_SECOND;
  }

  private acceptTime(nowMilliseconds: number): boolean {
    if (!Number.isFinite(nowMilliseconds) || nowMilliseconds < this.lastNow) {
      return false;
    }
    this.lastNow = nowMilliseconds;
    return true;
  }

  private monotonicTime(nowMilliseconds: number): number {
    if (this.acceptTime(nowMilliseconds)) {
      return nowMilliseconds;
    }
    return Number.isFinite(this.lastNow) ? this.lastNow : 0;
  }
}

function isPersonal(pointer: NormalizedPointer): boolean {
  return pointer.x >= 0.2 && pointer.x <= 0.8 &&
    pointer.y >= 0.05 && pointer.y <= 0.7;
}

function copyPointer(pointer: NormalizedPointer): NormalizedPointer {
  return { x: pointer.x, y: pointer.y };
}

function semanticPoint(
  target: Exclude<AttentionTarget, "pointer">,
  panelSide: "left" | "right" | null,
): NormalizedPointer | null {
  switch (target) {
    case "panel":
      return panelSide === null
        ? null
        : { x: panelSide === "left" ? 0.25 : 0.75, y: 0.45 };
    case "user":
      return { x: 0.5, y: 0.35 };
    case "work":
      return { x: 0.5, y: 0.45 };
    case "ambient":
    case "neutral":
      return null;
  }
}
