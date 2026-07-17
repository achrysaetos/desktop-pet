import {
  BufferGeometry,
  Group,
  Mesh,
  MeshBasicMaterial,
  NumberKeyframeTrack,
  QuaternionKeyframeTrack,
  Texture,
  VectorKeyframeTrack,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMUtils } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { afterEach, describe, expect, it, vi } from "vitest";

import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

afterEach(() => vi.restoreAllMocks());

describe("THREE_VRM_PLAYBACK", () => {
  it("applies the supported VRM runtime optimizations before playback", () => {
    const combineSkeletons = vi
      .spyOn(VRMUtils, "combineSkeletons")
      .mockImplementation(() => undefined);
    const combineMorphs = vi
      .spyOn(VRMUtils, "combineMorphs")
      .mockImplementation(() => undefined);
    const removeUnnecessaryVertices = vi
      .spyOn(VRMUtils, "removeUnnecessaryVertices")
      .mockImplementation(() => undefined);
    const vrm = { scene: new Group() } as unknown as VRM;
    THREE_VRM_PLAYBACK.prepareVrm(vrm);

    expect(removeUnnecessaryVertices).toHaveBeenCalledWith(vrm.scene);
    expect(combineSkeletons).toHaveBeenCalledWith(vrm.scene);
    expect(combineMorphs).toHaveBeenCalledWith(vrm);
  });

  it("disposes shared GPU resources once and makes repeated teardown harmless", () => {
    const geometry = new BufferGeometry();
    const texture = new Texture();
    const material = new MeshBasicMaterial({ map: texture });
    const root = new Group();
    root.add(new Mesh(geometry, material), new Mesh(geometry, material));
    const disposeGeometry = vi.spyOn(geometry, "dispose");
    const disposeTexture = vi.spyOn(texture, "dispose");
    const disposeMaterial = vi.spyOn(material, "dispose");
    const vrm = { scene: root } as unknown as VRM;

    THREE_VRM_PLAYBACK.disposeVrm(vrm);
    THREE_VRM_PLAYBACK.disposeVrm(vrm);

    expect(disposeGeometry).toHaveBeenCalledOnce();
    expect(disposeTexture).toHaveBeenCalledOnce();
    expect(disposeMaterial).toHaveBeenCalledOnce();
  });

  it("keeps only humanoid body tracks when source VRMA contains facial tracks", () => {
    const scene = new Group();
    const hips = new Group();
    hips.name = "normalizedHips";
    scene.add(hips);

    const animation = new VRMAnimation();
    animation.duration = 1;
    animation.restHipsPosition.set(0, 1, 0);
    animation.humanoidTracks.translation.set(
      "hips",
      new VectorKeyframeTrack("hips.position", [0, 1], [0, 1, 0, 0, 1, 0]),
    );
    animation.humanoidTracks.rotation.set(
      "hips",
      new QuaternionKeyframeTrack(
        "hips.quaternion",
        [0, 1],
        [0, 0, 0, 1, 0, 0, 0, 1],
      ),
    );
    animation.expressionTracks.preset.set(
      "happy",
      new NumberKeyframeTrack("happy", [0, 1], [0, 1]),
    );
    animation.lookAtTrack = new QuaternionKeyframeTrack(
      "lookAt.quaternion",
      [0, 1],
      [0, 0, 0, 1, 0, 0, 0, 1],
    );

    const vrm = {
      scene,
      humanoid: {
        getNormalizedBoneNode: () => hips,
        normalizedRestPose: { hips: { position: [0, 1, 0] } },
      },
      meta: { metaVersion: "1" },
      expressionManager: {},
      lookAt: {},
    } as unknown as VRM;
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);

    const clip = THREE_VRM_PLAYBACK.createClip(
      "standing_idle",
      animation,
      vrm,
    );

    expect(clip.tracks.map(({ name }) => name)).toEqual([
      "normalizedHips.position",
      "normalizedHips.quaternion",
    ]);
    expect(scene.children).toEqual([hips]);
    expect(warn).not.toHaveBeenCalled();
  });
});
