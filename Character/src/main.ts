import "./styles.css";

import { AnimationController } from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import {
  CharacterRuntime,
  installCharacterFacade,
} from "./characterRuntime";
import { CharacterRenderer } from "./characterRenderer";
import {
  ProceduralLife,
  applyProceduralFrame,
} from "./proceduralLife";
import { RendererCallbacks } from "./rendererCallbacks";
import {
  validateCharacterCommand,
} from "./runtimeProtocol";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

declare global {
  interface Window {
    webkit?: {
      messageHandlers?: {
        desktopPetRenderer?: {
          postMessage(payload: unknown): void;
        };
      };
    };
  }
}

interface RuntimeReceiver {
  receive(operation: unknown, payload: unknown): Promise<unknown>;
}

class UnavailableCharacterRuntime implements RuntimeReceiver {
  private disposed = false;

  public constructor(private readonly reason: string) {}

  public async receive(operation: unknown, payload: unknown): Promise<unknown> {
    const command = validateCharacterCommand(operation, payload);
    if (command.operation === "dispose") {
      this.disposed = true;
      return { disposed: true };
    }
    if (this.disposed) {
      throw new Error("Character runtime is disposed");
    }
    throw new Error(this.reason);
  }
}

const callbacks = new RendererCallbacks(
  window.webkit?.messageHandlers?.desktopPetRenderer ?? null,
  import.meta.env.DEV,
);
let receiver: RuntimeReceiver;
let metricsTimer: number | null = null;

try {
  const canvas = requiredElement("character-canvas", HTMLCanvasElement);
  const renderer = new CharacterRenderer(canvas, {
    onContextLost: () =>
      callbacks.error(
        "context_lost",
        "The WebGL rendering context was lost.",
        true,
      ),
    onContextRestored: () => callbacks.ready(),
  });
  const life = new ProceduralLife();
  const repository = new AssetRepository(
    createAssetLoader(),
    import.meta.env.BASE_URL,
  );
  let runtime: CharacterRuntime | null = null;
  const controller = new AnimationController({
    scene: renderer.scene,
    assets: repository,
    adapters: THREE_VRM_PLAYBACK,
    onAvatarCommitted: (vrm) => renderer.frameAvatar(vrm),
    onProceduralUpdate: (vrm, delta) =>
      applyProceduralFrame(vrm, life.update(delta)),
    onOneShotCompleted: () => runtime?.completeActiveReaction(),
  });
  runtime = new CharacterRuntime({
    animations: controller,
    renderer,
    life,
  });
  receiver = runtime;
  installCharacterFacade(runtime);
  renderer.start((delta) => controller.update(delta));
  callbacks.ready();

  if (import.meta.env.DEV) {
    metricsTimer = window.setInterval(
      () => callbacks.metrics({ ...renderer.metrics }),
      5_000,
    );
  }
} catch (error) {
  receiver = new UnavailableCharacterRuntime(errorMessage(error));
  installCharacterFacade(receiver);
  callbacks.ready();
  callbacks.error("bootstrap_failed", errorMessage(error), true);
}

let tornDown = false;
window.addEventListener("pagehide", (event) => {
  if (event.persisted || tornDown) {
    return;
  }
  tornDown = true;
  if (metricsTimer !== null) {
    window.clearInterval(metricsTimer);
    metricsTimer = null;
  }
  void receiver.receive("dispose", { protocolVersion: 1 });
});

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : "Renderer initialization failed";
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
