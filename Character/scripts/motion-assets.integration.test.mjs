import { readFile } from "node:fs/promises";

import { VRMLoaderPlugin } from "@pixiv/three-vrm";
import { VRMAnimationLoaderPlugin } from "@pixiv/three-vrm-animation";
import { Box3, PerspectiveCamera, Vector3 } from "three";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { describe, expect, it } from "vitest";

import { PRODUCTION_MOTIONS } from "../src/productionMotionCatalog.generated";
import { computeCameraFrame, framePerspectiveCamera } from "../src/cameraFrame";
import { THREE_VRM_PLAYBACK } from "../src/threeVrmPlayback";

globalThis.self = globalThis;

const PRODUCTION_CHARACTER_ASPECT = 5 / 8;
const POSE_SAMPLE_COUNT = 24;
const FRUSTUM_EPSILON = 1e-6;

describe("canonical production motion construction", () => {
  it("constructs every seven-primary humanoid clip on both production avatars", async () => {
    const motions = await Promise.all(PRODUCTION_MOTIONS.map(async (definition) => {
      const asset = await parseAsset(new URL(`../public/${definition.path}`, import.meta.url));
      expect(asset.userData.vrmAnimations).toHaveLength(1);
      return [definition.id, asset.userData.vrmAnimations[0]];
    }));

    for (const avatarId of ["female", "male"]) {
      const asset = await parseAsset(
        new URL(`../public/models/${avatarId}.vrm`, import.meta.url),
      );
      const vrm = asset.userData.vrm;
      expect(vrm).toBeDefined();

      for (const [id, animation] of motions) {
        const clip = THREE_VRM_PLAYBACK.createClip(id, animation, vrm);
        expect(clip.duration).toBeGreaterThan(0);
        expect(clip.tracks).toHaveLength(53);
        expect(clip.tracks.every((track) =>
          Number.isFinite(track.times[0]) &&
          Number.isFinite(track.times.at(-1)) &&
          [...track.values].every(Number.isFinite)
        )).toBe(true);
      }
    }
  }, 30_000);

  it("keeps sampled production poses inside the shared 5:8 camera frame", async () => {
    const motions = await Promise.all(PRODUCTION_MOTIONS.map(async (definition) => {
      const asset = await parseAsset(new URL(`../public/${definition.path}`, import.meta.url));
      return [definition.id, asset.userData.vrmAnimations[0]];
    }));

    for (const avatarId of ["female", "male"]) {
      const asset = await parseAsset(
        new URL(`../public/models/${avatarId}.vrm`, import.meta.url),
      );
      const vrm = asset.userData.vrm;
      expect(vrm).toBeDefined();
      THREE_VRM_PLAYBACK.prepareVrm(vrm);
      vrm.scene.updateMatrixWorld(true);

      const avatarBounds = new Box3().setFromObject(vrm.scene);
      const camera = new PerspectiveCamera(30, PRODUCTION_CHARACTER_ASPECT, 0.01, 100);
      framePerspectiveCamera(camera, avatarBounds);
      camera.updateMatrixWorld(true);
      const exactCamera = exactCameraFor(avatarBounds);

      for (const [id, animation] of motions) {
        const mixer = THREE_VRM_PLAYBACK.createMixer(vrm.scene);
        const clip = THREE_VRM_PLAYBACK.createClip(id, animation, vrm);
        const action = mixer.clipAction(clip);
        action.play();
        const worst = emptyProjectedBounds();
        const exactWorst = avatarId === "female" && id === "hand_raising"
          ? emptyProjectedBounds()
          : null;

        for (let sample = 0; sample <= POSE_SAMPLE_COUNT; sample += 1) {
          mixer.setTime(clip.duration * sample / POSE_SAMPLE_COUNT);
          vrm.update(0);
          vrm.scene.updateMatrixWorld(true);
          includeProjectedVertices(worst, vrm.scene, camera);
          if (exactWorst !== null) {
            includeProjectedVertices(exactWorst, vrm.scene, exactCamera);
          }
        }

        const label = `${avatarId}/${id}`;
        expect(worst.left, `${label} left edge`).toBeGreaterThanOrEqual(-1 - FRUSTUM_EPSILON);
        expect(worst.right, `${label} right edge`).toBeLessThanOrEqual(1 + FRUSTUM_EPSILON);
        expect(worst.bottom, `${label} bottom edge`).toBeGreaterThanOrEqual(-1 - FRUSTUM_EPSILON);
        expect(worst.top, `${label} top edge`).toBeLessThanOrEqual(1 + FRUSTUM_EPSILON);
        if (exactWorst !== null) {
          expect(exactWorst.top, `${label} exact-fit regression control`).toBeGreaterThan(1);
          expect(worst.top, `${label} shared-margin headroom`).toBeLessThan(0.99);
        }

        mixer.stopAllAction();
        mixer.uncacheClip(clip);
        mixer.uncacheRoot(vrm.scene);
        vrm.humanoid.resetNormalizedPose();
        vrm.update(0);
      }

      THREE_VRM_PLAYBACK.disposeVrm(vrm);
    }
  }, 60_000);
});

function exactCameraFor(bounds) {
  const camera = new PerspectiveCamera(30, PRODUCTION_CHARACTER_ASPECT, 0.01, 100);
  const frame = computeCameraFrame(bounds, camera.fov, camera.aspect);
  camera.position.set(
    frame.target.x,
    frame.target.y,
    frame.target.z + frame.distance,
  );
  camera.near = Math.max(0.01, frame.distance / 100);
  camera.far = Math.max(100, frame.distance * 10);
  camera.lookAt(frame.target);
  camera.updateProjectionMatrix();
  camera.updateMatrixWorld(true);
  return camera;
}

function emptyProjectedBounds() {
  return {
    bottom: Number.POSITIVE_INFINITY,
    left: Number.POSITIVE_INFINITY,
    right: Number.NEGATIVE_INFINITY,
    top: Number.NEGATIVE_INFINITY,
  };
}

function includeProjectedVertices(worst, root, camera) {
  const point = new Vector3();
  root.traverse((object) => {
    const position = object.geometry?.attributes?.position;
    if (position === undefined || typeof object.getVertexPosition !== "function") {
      return;
    }
    for (let index = 0; index < position.count; index += 1) {
      object.getVertexPosition(index, point);
      object.localToWorld(point);
      point.project(camera);
      worst.left = Math.min(worst.left, point.x);
      worst.right = Math.max(worst.right, point.x);
      worst.bottom = Math.min(worst.bottom, point.y);
      worst.top = Math.max(worst.top, point.y);
    }
  });
}

async function parseAsset(url) {
  const loader = new GLTFLoader();
  loader.register((parser) => new VRMLoaderPlugin(parser));
  loader.register((parser) => new VRMAnimationLoaderPlugin(parser));
  const bytes = await readFile(url);
  const data = bytes.buffer.slice(
    bytes.byteOffset,
    bytes.byteOffset + bytes.byteLength,
  );
  return loader.parseAsync(data, new URL("./", url).href);
}
