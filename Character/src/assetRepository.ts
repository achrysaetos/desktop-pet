import { Object3D } from "three";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { type VRM, VRMLoaderPlugin } from "@pixiv/three-vrm";
import {
  VRMAnimation,
  VRMAnimationLoaderPlugin,
} from "@pixiv/three-vrm-animation";

import {
  MOTIONS,
  avatarDefinition,
  type AvatarId,
  type MotionId,
} from "./catalog";

export interface LoadedAsset {
  userData: Record<string, unknown>;
}

export interface AssetLoader {
  loadAsync(url: string): Promise<LoadedAsset>;
}

export function runtimeAssetBaseUrl(
  pageProtocol: string,
  webBaseUrl: string,
): string {
  return pageProtocol === "file:"
    ? "desktop-pet-asset://runtime/"
    : webBaseUrl;
}

export function createAssetLoader(): AssetLoader {
  const loader = new GLTFLoader();
  loader.register((parser) => new VRMLoaderPlugin(parser));
  loader.register((parser) => new VRMAnimationLoaderPlugin(parser));
  return loader;
}

export class AssetRepository {
  private readonly motionRequests = new Map<
    MotionId,
    Promise<VRMAnimation>
  >();
  private motionRequest: Promise<ReadonlyMap<MotionId, VRMAnimation>> | null =
    null;

  public constructor(
    private readonly loader: AssetLoader,
    private readonly baseUrl: string,
  ) {}

  public loadMotions(): Promise<ReadonlyMap<MotionId, VRMAnimation>> {
    if (this.motionRequest !== null) {
      return this.motionRequest;
    }

    const request = Promise.all(
      MOTIONS.map(async ({ id, path }) =>
        [id, await this.loadMotion(id, path)] as const,
      ),
    )
      .then((entries) => new Map<MotionId, VRMAnimation>(entries))
      .catch((error: unknown) => {
        if (this.motionRequest === request) {
          this.motionRequest = null;
        }

        throw error;
      });

    this.motionRequest = request;
    return request;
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

  private loadMotion(id: MotionId, path: string): Promise<VRMAnimation> {
    const cached = this.motionRequests.get(id);
    if (cached !== undefined) {
      return cached;
    }

    const request = this.load(path)
      .then((asset) => {
        const animations = asset.userData.vrmAnimations;
        if (
          !Array.isArray(animations) ||
          animations.length !== 1 ||
          !(animations[0] instanceof VRMAnimation)
        ) {
          throw new Error(
            `${path} did not contain exactly one VRM animation`,
          );
        }
        return animations[0];
      })
      .catch((error: unknown) => {
        if (this.motionRequests.get(id) === request) {
          this.motionRequests.delete(id);
        }
        throw error;
      });
    this.motionRequests.set(id, request);
    return request;
  }

  private async load(path: string): Promise<LoadedAsset> {
    try {
      return await this.loader.loadAsync(joinUrl(this.baseUrl, path));
    } catch (error) {
      const detail = error instanceof Error ? error.message : "Unknown error";
      throw new Error(`Unable to load ${path}: ${detail}`, { cause: error });
    }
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
