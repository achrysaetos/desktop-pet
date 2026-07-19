import type { CharacterSnapshot } from "./protocol";

export interface LifeState {
  energy: number;
  restlessness: number;
  engagement: number;
  valence: number;
}

export interface LifeEffect {
  energy?: number;
  restlessness?: number;
  engagement?: number;
  valence?: number;
  valenceRecovery?: number;
}

export type LifeOutcome = "success" | "failure" | "interruption";

const INITIAL_RESTLESSNESS = 0.15;
const READY_ENGAGEMENT = 0.35;
const WORKING_ENGAGEMENT = 0.85;
const ATTENTION_ENGAGEMENT = 0.95;
const OFFLINE_ENGAGEMENT = 0.15;
const QUIET_RESTLESSNESS = 0.65;
const ENERGY_RATE = 0.08;
const RESTLESSNESS_RATE = 0.04;
const ENGAGEMENT_RATE = 0.2;
const VALENCE_RATE = 0.04;
const MAX_ELAPSED_SECONDS = 60;

export function initialLifeState(snapshot: CharacterSnapshot): LifeState {
  return {
    energy: temperamentEnergy(snapshot),
    restlessness: INITIAL_RESTLESSNESS,
    engagement: engagementTarget(snapshot),
    valence: 0,
  };
}

export function advanceLifeState(
  previous: LifeState,
  input: { elapsedSeconds: number; snapshot: CharacterSnapshot; quiet: boolean },
): LifeState {
  const elapsedSeconds = boundedElapsed(input.elapsedSeconds);
  const energy = unitValue(previous.energy);
  const restlessness = unitValue(previous.restlessness);
  const engagement = unitValue(previous.engagement);
  const valence = valenceValue(previous.valence);
  const visibleQuiet = input.quiet && input.snapshot.renderPolicy !== "suspended";
  const quietRestlessnessEligible = visibleQuiet &&
    isQuietRestlessnessEligible(input.snapshot);

  return {
    energy: visibleQuiet
      ? unitValue(approach(energy, temperamentEnergy(input.snapshot), ENERGY_RATE, elapsedSeconds))
      : energy,
    restlessness: quietRestlessnessEligible
      ? unitValue(approach(restlessness, QUIET_RESTLESSNESS, RESTLESSNESS_RATE, elapsedSeconds))
      : restlessness,
    engagement: unitValue(
      approach(engagement, engagementTarget(input.snapshot), ENGAGEMENT_RATE, elapsedSeconds),
    ),
    valence: valenceValue(approach(valence, 0, VALENCE_RATE, elapsedSeconds)),
  };
}

export function applyLifeEffect(previous: LifeState, effect: LifeEffect): LifeState {
  const additiveValence = valenceValue(
    valenceValue(previous.valence) + effectValue(effect.valence),
  );
  return {
    energy: unitValue(unitValue(previous.energy) + effectValue(effect.energy)),
    restlessness: unitValue(unitValue(previous.restlessness) + effectValue(effect.restlessness)),
    engagement: unitValue(unitValue(previous.engagement) + effectValue(effect.engagement)),
    valence: recoverValence(additiveValence, effect.valenceRecovery),
  };
}

export function applyOutcomeImpulse(
  previous: LifeState,
  outcome: LifeOutcome,
): LifeState {
  const valence = outcome === "success"
    ? 0.2
    : outcome === "failure"
      ? -0.25
      : -0.15;
  return applyLifeEffect(previous, { valence });
}

function temperamentEnergy(snapshot: CharacterSnapshot): number {
  return unitValue(0.35 + 0.5 * unitValue(snapshot.temperament.vitality));
}

function engagementTarget(snapshot: CharacterSnapshot): number {
  if (snapshot.isStreaming || snapshot.mode === "working") {
    return WORKING_ENGAGEMENT;
  }
  switch (snapshot.mode) {
    case "needsApproval":
    case "needsAttention":
    case "needsInput":
      return ATTENTION_ENGAGEMENT;
    case "offline":
      return OFFLINE_ENGAGEMENT;
    default:
      return READY_ENGAGEMENT;
  }
}

function isQuietRestlessnessEligible(snapshot: CharacterSnapshot): boolean {
  return !snapshot.isStreaming && snapshot.mode !== "working";
}

function boundedElapsed(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), MAX_ELAPSED_SECONDS) : 0;
}

function approach(current: number, target: number, rate: number, delta: number): number {
  return current + (target - current) * (1 - Math.exp(-rate * delta));
}

function effectValue(value: number | undefined): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

function unitValue(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), 1) : 0;
}

function valenceValue(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, -1), 1) : 0;
}

function recoverValence(value: number, recovery: number | undefined): number {
  const amount = Math.max(0, effectValue(recovery));
  if (value < 0) {
    return Math.min(0, value + amount);
  }
  if (value > 0) {
    return Math.max(0, value - amount);
  }
  return 0;
}
