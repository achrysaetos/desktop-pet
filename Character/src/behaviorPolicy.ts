import type { BaseState, Reaction } from "./runtimeProtocol";
import type { MotionId } from "./catalog";

export interface ActiveReaction {
  reaction: Reaction;
  sequence: number;
}

export interface BehaviorState {
  baseMotion: MotionId;
  activeReaction: ActiveReaction | null;
  latestSequence: number;
}

export type BehaviorEvent =
  | { type: "intent"; base: BaseState; speaking: boolean }
  | {
      type: "reaction";
      reaction: Reaction;
      sequence: number;
      reduceMotion: boolean;
    }
  | { type: "reactionCompleted"; sequence: number };

export interface BodyMotionEffect {
  motion: MotionId;
  replace: boolean;
  sequence?: number;
}

export interface BehaviorResult {
  state: BehaviorState;
  effect: BodyMotionEffect | null;
}

const INTERRUPTING_STATES = new Set<BaseState>([
  "waitingForApproval",
  "waitingForInput",
  "error",
]);

export function initialBehaviorState(): BehaviorState {
  return {
    baseMotion: "standing_idle",
    activeReaction: null,
    latestSequence: 0,
  };
}

export function reduceBehavior(
  state: BehaviorState,
  event: BehaviorEvent,
): BehaviorResult {
  switch (event.type) {
    case "intent": {
      const baseMotion: MotionId = event.speaking
        ? "talking"
        : "standing_idle";
      const nextState = { ...state, baseMotion };
      if (
        INTERRUPTING_STATES.has(event.base) &&
        state.activeReaction !== null
      ) {
        return {
          state: { ...nextState, activeReaction: null },
          effect: { motion: baseMotion, replace: true },
        };
      }
      if (
        state.activeReaction !== null ||
        state.baseMotion === baseMotion
      ) {
        return { state: nextState, effect: null };
      }
      return {
        state: nextState,
        effect: { motion: baseMotion, replace: false },
      };
    }
    case "reaction": {
      if (event.sequence <= state.latestSequence) {
        return { state, effect: null };
      }
      const activeReaction = {
        reaction: event.reaction,
        sequence: event.sequence,
      };
      return {
        state: {
          ...state,
          activeReaction,
          latestSequence: event.sequence,
        },
        effect: {
          motion: reactionMotion(event.reaction, event.reduceMotion),
          replace: state.activeReaction !== null,
          sequence: event.sequence,
        },
      };
    }
    case "reactionCompleted": {
      if (state.activeReaction?.sequence !== event.sequence) {
        return { state, effect: null };
      }
      return {
        state: { ...state, activeReaction: null },
        effect: { motion: state.baseMotion, replace: false },
      };
    }
  }
}

function reactionMotion(
  reaction: Reaction,
  reduceMotion: boolean,
): MotionId {
  switch (reaction) {
    case "rejection":
    case "interruption":
      return "thoughtful_head_shake";
    case "playfulDanceArms":
      return reduceMotion
        ? "thoughtful_head_nod"
        : "arms_hip_hop_dance";
    case "playfulDanceSnake":
      return reduceMotion
        ? "thoughtful_head_nod"
        : "snake_hip_hop_dance";
    case "greeting":
    case "acknowledge":
    case "success":
    case "click":
    case "pet":
      return "thoughtful_head_nod";
  }
}
