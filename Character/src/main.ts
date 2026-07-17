import "./styles.css";

import { AnimationController } from "./animationController";
import {
  AssetRepository,
  createAssetLoader,
  runtimeAssetBaseUrl,
} from "./assetRepository";
import {
  RuntimeRootMismatchError,
  classifyBootstrapFailure,
} from "./bootstrapPolicy";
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
import { validateCharacterCommand } from "./runtimeProtocol";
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

  public constructor(
    private readonly reason: string,
    private readonly onDispose: () => void,
  ) {}

  public async receive(operation: unknown, payload: unknown): Promise<unknown> {
    const command = validateCharacterCommand(operation, payload);
    if (command.operation === "dispose") {
      if (!this.disposed) {
        this.disposed = true;
        this.onDispose();
      }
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
let runtime: CharacterRuntime | null = null;
let renderer: CharacterRenderer | null = null;
let controller: AnimationController | null = null;
let metricsTimer: number | null = null;

try {
  const canvas = requiredElement("character-canvas", HTMLCanvasElement);
  renderer = new CharacterRenderer(canvas, {
    onContextLost: () => {
      runtime?.suspend("newest");
      callbacks.error(
        "context_lost",
        "The WebGL rendering context was lost.",
        true,
      );
    },
    onContextRestored: () => resumeAndSignalReady(runtime),
  });
  const life = new ProceduralLife();
  const repository = new AssetRepository(
    createAssetLoader(),
    runtimeAssetBaseUrl(window.location.protocol, import.meta.env.BASE_URL),
  );
  controller = new AnimationController({
    scene: renderer.scene,
    assets: repository,
    adapters: THREE_VRM_PLAYBACK,
    onAvatarCommitted: (vrm) => renderer?.frameAvatar(vrm),
    onProceduralUpdate: (vrm, delta) =>
      applyProceduralFrame(vrm, life.update(delta)),
    onOneShotCompleted: () => runtime?.completeActiveReaction(),
  });
  runtime = new CharacterRuntime({
    animations: controller,
    renderer,
    life,
    reportError: (code, message, recoverable) =>
      callbacks.error(code, message, recoverable),
    onDispose: clearMetricsTimer,
  });
  runtime.suspend("discard");
  receiver = runtime;
  renderer.start((delta) => controller?.update(delta));

  if (import.meta.env.DEV) {
    metricsTimer = window.setInterval(
      () => callbacks.metrics({ ...renderer!.metrics }),
      5_000,
    );
  }
  installCharacterFacade(runtime);
  void resumeAndSignalReady(runtime);
} catch (error) {
  disposeBootstrapResources(runtime, controller, renderer);
  const failure = classifyBootstrapFailure(error);
  receiver = new UnavailableCharacterRuntime(
    failure.message,
    clearMetricsTimer,
  );
  installCharacterFacade(receiver);
  callbacks.error(failure.code, failure.message, failure.recoverable);
}

let tornDown = false;
window.addEventListener("pagehide", (event) => {
  if (event.persisted || tornDown) {
    return;
  }
  tornDown = true;
  void receiver
    .receive("dispose", { protocolVersion: 1 })
    .catch(() => undefined);
});

async function resumeAndSignalReady(
  target: CharacterRuntime | null,
): Promise<void> {
  if (target !== null && (await target.resume())) {
    callbacks.ready();
  }
}

function clearMetricsTimer(): void {
  if (metricsTimer !== null) {
    window.clearInterval(metricsTimer);
    metricsTimer = null;
  }
}

function disposeBootstrapResources(
  activeRuntime: CharacterRuntime | null,
  partialController: AnimationController | null,
  partialRenderer: CharacterRenderer | null,
): void {
  if (activeRuntime !== null) {
    void activeRuntime
      .receive("dispose", { protocolVersion: 1 })
      .catch(() => undefined);
    return;
  }
  try {
    partialController?.dispose();
  } catch {
    // Continue so a failed animation teardown cannot leak the renderer.
  }
  try {
    partialRenderer?.dispose();
  } catch {
    // Bootstrap failure reporting takes priority over cleanup failures.
  }
  clearMetricsTimer();
}

function requiredElement<T extends HTMLElement>(
  id: string,
  constructor: { new (): T },
): T {
  const element = document.getElementById(id);
  if (!(element instanceof constructor)) {
    throw new RuntimeRootMismatchError(`Missing required element: ${id}`);
  }
  return element;
}
