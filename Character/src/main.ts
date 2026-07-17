import "./styles.css";

import { AnimationController } from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import { CharacterRenderer } from "./characterRenderer";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

const canvas = requiredElement("character-canvas", HTMLCanvasElement);
const renderer = new CharacterRenderer(canvas);

const repository = new AssetRepository(
  createAssetLoader(),
  import.meta.env.BASE_URL,
);
const controller = new AnimationController({
  scene: renderer.scene,
  assets: repository,
  adapters: THREE_VRM_PLAYBACK,
  onAvatarCommitted: (vrm) => renderer.frameAvatar(vrm),
});

renderer.start((delta) => controller.update(delta));
void controller.initialize("female").catch(() => undefined);

let tornDown = false;
window.addEventListener("pagehide", (event) => {
  if (event.persisted || tornDown) {
    return;
  }
  tornDown = true;
  controller.dispose();
  renderer.dispose();
});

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
