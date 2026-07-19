import { Object3D } from "three";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { type VRM, VRMLoaderPlugin } from "@pixiv/three-vrm";
import {
  VRMAnimation,
  VRMAnimationLoaderPlugin,
} from "@pixiv/three-vrm-animation";

import {
  avatarDefinition,
  type AvatarId,
} from "./catalog";
import {
  bootstrapMotions,
  motionDefinition,
  productionMotions,
  type MotionId,
} from "./motionManifest";

export interface LoadedAsset {
  userData: Record<string, unknown>;
}

export interface AssetLoader {
  loadAsync(url: string): Promise<LoadedAsset>;
}

export type MotionLoadStatus =
  | "unrequested"
  | "loading"
  | "loaded"
  | "unavailable";

export interface MotionAssetLoading {
  loadBootstrap(): Promise<void>;
  loadMotion(id: MotionId): Promise<VRMAnimation | null>;
  motionStatus(id: MotionId): MotionLoadStatus;
}

interface MotionRequest {
  status: MotionLoadStatus;
  promise: Promise<VRMAnimation | null>;
}

export const BUNDLED_ASSET_BASE_URL = "desktop-pet-asset://runtime/";

export function runtimeAssetBaseUrl(
  pageProtocol: string,
  webBaseUrl: string,
): string {
  return pageProtocol === "file:" ? BUNDLED_ASSET_BASE_URL : webBaseUrl;
}

export function createAssetLoader(): AssetLoader {
  const loader = new GLTFLoader();
  loader.register((parser) => new VRMLoaderPlugin(parser));
  loader.register((parser) => new VRMAnimationLoaderPlugin(parser));
  return loader;
}

export class AssetRepository implements MotionAssetLoading {
  private readonly motionRequests = new Map<MotionId, MotionRequest>();

  public constructor(
    private readonly loader: AssetLoader,
    private readonly baseUrl: string,
  ) {}

  public loadMotion(id: MotionId): Promise<VRMAnimation | null> {
    const existing = this.motionRequests.get(id);
    if (existing !== undefined) {
      return existing.promise;
    }

    let request: MotionRequest;
    const promise = this.loadMotionAsset(id).then(
      (animation) => {
        request.status = "loaded";
        return animation;
      },
      () => {
        request.status = "unavailable";
        return null;
      },
    );
    request = { status: "loading", promise };
    this.motionRequests.set(id, request);
    return promise;
  }

  public motionStatus(id: MotionId): MotionLoadStatus {
    return this.motionRequests.get(id)?.status ?? "unrequested";
  }

  public async loadBootstrap(): Promise<void> {
    const definitions = bootstrapMotions();
    const motions = await Promise.all(
      definitions.map(async ({ id }) => [id, await this.loadMotion(id)] as const),
    );
    const unavailable = motions.find(
      ([, animation]) => animation === null,
    );

    if (unavailable !== undefined) {
      throw new Error(
        `Required bootstrap motion ${unavailable[0]} is unavailable`,
      );
    }
  }

  public async loadMotions(): Promise<ReadonlyMap<MotionId, VRMAnimation>> {
    const definitions = productionMotions();
    const entries = await Promise.all(
      definitions.map(async ({ id }) => [id, await this.loadMotion(id)] as const),
    );
    const motions = new Map<MotionId, VRMAnimation>();

    for (const [id, animation] of entries) {
      if (animation !== null) {
        motions.set(id, animation);
      }
    }

    for (const { id } of bootstrapMotions()) {
      if (!motions.has(id)) {
        throw new Error(`Required bootstrap motion ${id} is unavailable`);
      }
    }

    return motions;
  }

  public async loadAvatar(id: AvatarId): Promise<VRM> {
    const { path } = avatarDefinition(id);
    const asset = await this.load(path);
    const vrm = asset.userData.vrm;

    if (!isVrm(vrm)) {
      throw new Error(`${path} did not contain a valid VRM`);
    }

    return vrm;
  }

  private async load(path: string): Promise<LoadedAsset> {
    try {
      return await this.loader.loadAsync(joinUrl(this.baseUrl, path));
    } catch (error) {
      const detail = error instanceof Error ? error.message : "Unknown error";
      throw new Error(`Unable to load ${path}: ${detail}`, { cause: error });
    }
  }

  private async loadMotionAsset(id: MotionId): Promise<VRMAnimation> {
    const { path } = motionDefinition(id);
    const asset = await this.load(path);
    const animations = asset.userData.vrmAnimations;

    if (
      !Array.isArray(animations) ||
      animations.length !== 1 ||
      !(animations[0] instanceof VRMAnimation)
    ) {
      throw new Error(`${path} did not contain exactly one VRM animation`);
    }

    return animations[0];
  }
}

function joinUrl(baseUrl: string, path: string): string {
  return `${baseUrl.endsWith("/") ? baseUrl : `${baseUrl}/`}${path}`;
}

function isVrm(value: unknown): value is VRM {
  if (typeof value !== "object" || value === null) {
    return false;
  }

  const candidate = value as Partial<VRM>;
  return candidate.scene instanceof Object3D && typeof candidate.update === "function";
}
