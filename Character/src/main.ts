import "./styles.css";

import { AmbientScheduler } from "./ambientScheduler";
import { AnimationController, type ControllerSnapshot } from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import { AttentionController } from "./attentionController";
import { BEHAVIOR_DEFINITIONS } from "./behaviorDefinitions";
import { BehaviorDirector, type BehaviorClock } from "./behaviorDirector";
import {
  AVATARS,
  MOTIONS,
  type AvatarId,
  type MotionId,
} from "./catalog";
import { CharacterRenderer } from "./characterRenderer";
import { DecisionTrace } from "./decisionTrace";
import type { CharacterSnapshot } from "./protocol";
import { SeededBehaviorRandom } from "./seededRandom";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";
import { VrmBehaviorApplicator, type BehaviorMotionPort } from "./vrmBehaviorApplicator";

const viewport = requiredElement("viewport", HTMLDivElement);
const avatarSelect = requiredElement("avatar", HTMLSelectElement);
const motionContainer = requiredElement("motions", HTMLDivElement);
const status = requiredElement("status", HTMLOutputElement);
const diagnostics = document.createElement("output");
diagnostics.id = "diagnostics";
diagnostics.setAttribute("aria-live", "polite");
requiredElement("controls", HTMLElement).append(diagnostics);

for (const avatar of AVATARS) {
  const option = document.createElement("option");
  option.value = avatar.id;
  option.textContent = avatar.label;
  avatarSelect.append(option);
}

const motionButtons = new Map<MotionId, HTMLButtonElement>();
for (const motion of MOTIONS) {
  const button = document.createElement("button");
  button.type = "button";
  const label = document.createElement("span");
  label.className = "motion-label";
  label.textContent = motion.label;
  const metadata = document.createElement("span");
  metadata.className = "motion-metadata";
  metadata.textContent = [
    motion.role,
    motion.preload,
    motion.availability,
    `premise:${motion.premise}`,
  ].join(" · ");
  button.append(label, metadata);
  button.setAttribute(
    "aria-label",
    `${motion.label}; ${metadata.textContent}`,
  );
  button.disabled = true;
  button.setAttribute("aria-pressed", "false");
  motionContainer.append(button);
  motionButtons.set(motion.id, button);
}

let renderer: CharacterRenderer;
try {
  renderer = new CharacterRenderer(viewport);
} catch {
  status.textContent = "WebGL is unavailable; the character cannot be rendered.";
  throw new Error("Unable to create the WebGL renderer");
}

const repository = new AssetRepository(
  createAssetLoader(),
  import.meta.env.BASE_URL,
);
const clock: BehaviorClock = { nowMilliseconds: () => performance.now() };
const trace = new DecisionTrace();
const attention = new AttentionController();
const ambient = new AmbientScheduler(clock, Math.random);
let controller: AnimationController;
const motionPort: BehaviorMotionPort = {
  requestMotion: (id, completion) => controller.requestMotion(id, completion),
  cancelFullBody: () => undefined,
};
const applicator = new VrmBehaviorApplicator(motionPort);
const director = new BehaviorDirector(
  applicator,
  attention,
  {
    clock,
    random: new SeededBehaviorRandom(7n),
    definitions: BEHAVIOR_DEFINITIONS,
    isMotionAvailable: (id) => repository.motionStatus(id) !== "unavailable",
    trace,
  },
);
controller = new AnimationController({
  scene: renderer.scene,
  assets: repository,
  adapters: THREE_VRM_PLAYBACK,
  applyBehavior: (vrm) => applicator.applyTo(vrm),
  onStateChange: renderState,
  preflightAvatar: (vrm) => renderer.frameAvatar(vrm),
});

for (const [id, button] of motionButtons) {
  button.addEventListener("click", () => {
    void auditionMotion(id);
  });
}

avatarSelect.addEventListener("change", () => {
  const id = avatarSelect.value;
  if (!isAvatarId(id)) {
    return;
  }

  void switchAvatar(id);
});

ambient.configure({ reducedMotion: false, speaking: false });
renderer.start((delta) => {
  director.tick(delta, ambient.tick());
  controller.update(delta);
  renderDiagnostics();
});
void initialize();

let tornDown = false;
window.addEventListener("pagehide", (event) => {
  if (event.persisted || tornDown) {
    return;
  }
  tornDown = true;
  ambient.dispose();
  director.dispose();
  controller.dispose();
  renderer.dispose();
});

function renderState(snapshot: ControllerSnapshot): void {
  const selectedAvatar = snapshot.requestedAvatar ?? snapshot.avatar ?? "female";
  avatarSelect.value = selectedAvatar;
  avatarSelect.disabled = snapshot.avatar === null;

  for (const [id, button] of motionButtons) {
    button.disabled = snapshot.avatar === null;
    button.setAttribute("aria-pressed", String(snapshot.motion === id));
  }

  const avatarLabel = labelForAvatar(snapshot.avatar);
  const motionLabel = labelForMotion(snapshot.motion);
  if (snapshot.error !== null) {
    status.textContent = snapshot.avatar === null
      ? `Unable to initialize: ${snapshot.error}`
      : `${snapshot.error}. Continuing ${motionLabel} on ${avatarLabel}.`;
  } else if (snapshot.loading) {
    const requestedLabel = labelForAvatar(snapshot.requestedAvatar);
    status.textContent = snapshot.avatar === null
      ? `Loading ${requestedLabel} and motions…`
      : `Loading ${requestedLabel}… Playing ${motionLabel} on ${avatarLabel}.`;
  } else if (snapshot.avatar !== null && snapshot.motion !== null) {
    status.textContent = `Playing ${motionLabel} on ${avatarLabel}.`;
  } else {
    status.textContent = "Character is not ready.";
  }
}

let snapshotRevision = 0n;
let currentSnapshot = developmentSnapshot(snapshotRevision, "female");
let auditionGeneration = 0;
let unavailableAudition: MotionId | null = null;

async function initialize(): Promise<void> {
  try {
    const result = await controller.initialize("female");
    if (result === "applied") {
      snapshotRevision += 1n;
      currentSnapshot = developmentSnapshot(snapshotRevision, "female");
      director.setSnapshot(currentSnapshot);
      renderDiagnostics();
    }
  } catch {
    renderState(controller.snapshot);
  }
}

async function switchAvatar(id: AvatarId): Promise<void> {
  const generation = ++auditionGeneration;
  unavailableAudition = null;
  try {
    const result = await controller.switchAvatar(id);
    if (result === "applied" && generation === auditionGeneration) {
      snapshotRevision += 1n;
      currentSnapshot = {
        ...currentSnapshot,
        revision: snapshotRevision,
        avatar: id,
      };
      director.setSnapshot(currentSnapshot);
    }
  } catch {
    renderState(controller.snapshot);
  }
  renderDiagnostics();
}

async function auditionMotion(id: MotionId): Promise<void> {
  const generation = ++auditionGeneration;
  unavailableAudition = null;
  director.suspend(clock.nowMilliseconds());
  const definition = MOTIONS.find((motion) => motion.id === id);
  const completion = definition?.loop === "once"
    ? () => {
      if (generation === auditionGeneration) {
        director.resume(clock.nowMilliseconds());
        renderDiagnostics();
      }
    }
    : undefined;
  let result: Awaited<ReturnType<AnimationController["requestMotion"]>>;
  try {
    result = await controller.requestMotion(id, completion);
  } catch {
    result = "unavailable";
  }
  if (generation !== auditionGeneration) {
    return;
  }
  if (result === "unavailable") {
    unavailableAudition = id;
    director.resume(clock.nowMilliseconds());
    status.textContent = `${labelForMotion(id)}: unavailable.`;
  } else {
    renderState(controller.snapshot);
  }
  renderDiagnostics();
}

function renderDiagnostics(): void {
  const debug = director.readDebugState();
  const state = debug.lifeState;
  const decision = debug.lastDecision;
  diagnostics.textContent = [
    `life e:${formatState(state.energy)} r:${formatState(state.restlessness)} ` +
      `g:${formatState(state.engagement)} v:${formatState(state.valence)}`,
    `debt ${formatState(debug.motionDebt)}`,
    `active ${debug.activeBehavior ?? "quiet"}`,
    decision === null
      ? "decision none"
      : `decision ${decision.cause}/${decision.selected}/` +
        `${decision.motion ?? "procedural"}/${decision.outcome}`,
  ].join(" · ");
  if (unavailableAudition !== null) {
    status.textContent = `${labelForMotion(unavailableAudition)}: unavailable.`;
  }
}

function formatState(value: number): string {
  return value.toFixed(2);
}

function developmentSnapshot(
  revision: bigint,
  avatar: AvatarId,
): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar,
    scale: "medium",
    panelSide: null,
    dancing: false,
    temperament: {
      vitality: 0.41,
      curiosity: 0.47,
      sociability: 0.53,
      expressiveness: 0.59,
      seed: 7n,
    },
  };
}

function labelForAvatar(id: AvatarId | null): string {
  return AVATARS.find((avatar) => avatar.id === id)?.label ?? "avatar";
}

function labelForMotion(id: MotionId | null): string {
  return MOTIONS.find((motion) => motion.id === id)?.label ?? "motion";
}

function isAvatarId(value: string): value is AvatarId {
  return AVATARS.some(({ id }) => id === value);
}

function requiredElement<T extends HTMLElement>(
  id: string,
  constructor: { new (): T },
): T {
  const element = document.getElementById(id);
  if (!(element instanceof constructor)) {
    throw new Error(`Missing required element: ${id}`);
  }
  return element;
}
