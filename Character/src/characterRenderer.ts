import {
  Box3,
  DirectionalLight,
  HemisphereLight,
  PerspectiveCamera,
  Scene,
  SRGBColorSpace,
  WebGLRenderer,
} from "three";
import type { VRM } from "@pixiv/three-vrm";

import { framePerspectiveCamera } from "./cameraFrame";
import {
  AdaptiveFrameScheduler,
  type FrameSchedulerMetrics,
} from "./frameScheduler";

const CAMERA_FOV = 30;
const MAXIMUM_PIXEL_RATIO = 1.5;
const MINIMUM_PIXEL_RATIO = 0.5;

export interface CharacterRendererOptions {
  onContextLost?: () => void;
  onContextRestored?: () => void | Promise<void>;
  scheduler?: AdaptiveFrameScheduler;
}

export interface CharacterRendererMetrics extends FrameSchedulerMetrics {
  geometries: number;
  textures: number;
}

export class CharacterRenderer {
  public readonly scene = new Scene();

  private readonly camera = new PerspectiveCamera(CAMERA_FOV, 1, 0.01, 100);
  private readonly renderer: WebGLRenderer;
  private readonly scheduler: AdaptiveFrameScheduler;
  private avatarBounds: Box3 | null = null;
  private updateFrame: ((delta: number) => void) | null = null;
  private maximumPixelRatio = MAXIMUM_PIXEL_RATIO;
  private contextGeneration = 0;
  private disposed = false;

  public constructor(
    private readonly canvas: HTMLCanvasElement,
    private readonly options: CharacterRendererOptions = {},
  ) {
    this.scheduler = options.scheduler ?? new AdaptiveFrameScheduler();
    this.scene.background = null;
    this.scene.add(new HemisphereLight(0xffffff, 0x444444, 2));

    const keyLight = new DirectionalLight(0xffffff, Math.PI);
    keyLight.position.set(1, 1, 1).normalize();
    this.scene.add(keyLight);

    this.renderer = new WebGLRenderer({
      alpha: true,
      antialias: true,
      canvas: this.canvas,
    });
    this.renderer.outputColorSpace = SRGBColorSpace;
    this.renderer.setClearColor(0x000000, 0);
    this.updatePixelRatio();
    this.resize();
    window.addEventListener("resize", this.resize);
    document.addEventListener("visibilitychange", this.visibilityChanged);
    this.canvas.addEventListener("webglcontextlost", this.contextLost);
    this.canvas.addEventListener("webglcontextrestored", this.contextRestored);
    this.scheduler.setDocumentVisible(!document.hidden);
  }

  public get metrics(): CharacterRendererMetrics {
    return {
      ...this.scheduler.metrics,
      geometries: this.renderer.info.memory.geometries,
      textures: this.renderer.info.memory.textures,
    };
  }

  public start(updateFrame: (delta: number) => void): void {
    if (this.disposed) {
      return;
    }

    this.updateFrame = updateFrame;
    this.scheduler.start((delta) => {
      this.updateFrame?.(delta);
      this.renderer.render(this.scene, this.camera);
    });
  }

  public setMaximumPixelRatio(maximum: number): void {
    this.maximumPixelRatio = effectivePixelRatio(
      maximum,
      MAXIMUM_PIXEL_RATIO,
    );
    this.updatePixelRatio();
    this.resize();
  }

  public setReduceMotion(reduceMotion: boolean): void {
    this.scheduler.setReduceMotion(reduceMotion);
  }

  public setVisible(visible: boolean): void {
    this.scheduler.setNativeVisible(visible);
  }

  public noteInteraction(): void {
    this.scheduler.noteInteraction();
  }

  public frameAvatar(vrm: VRM): void {
    vrm.scene.updateMatrixWorld(true);
    const bounds = new Box3().setFromObject(vrm.scene);
    framePerspectiveCamera(this.camera, bounds);
    this.avatarBounds = bounds;
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }

    this.disposed = true;
    this.avatarBounds = null;
    this.updateFrame = null;
    this.scheduler.dispose();
    window.removeEventListener("resize", this.resize);
    document.removeEventListener("visibilitychange", this.visibilityChanged);
    this.canvas.removeEventListener("webglcontextlost", this.contextLost);
    this.canvas.removeEventListener("webglcontextrestored", this.contextRestored);
    this.renderer.dispose();
  }

  private readonly visibilityChanged = (): void => {
    this.scheduler.setDocumentVisible(!document.hidden);
  };

  private readonly contextLost = (event: Event): void => {
    event.preventDefault();
    this.contextGeneration += 1;
    this.scheduler.setContextAvailable(false);
    this.options.onContextLost?.();
  };

  private readonly contextRestored = (): void => {
    const generation = this.contextGeneration;
    void this.finishContextRestoration(generation).catch(() => undefined);
  };

  private async finishContextRestoration(generation: number): Promise<void> {
    await this.options.onContextRestored?.();
    if (!this.disposed && generation === this.contextGeneration) {
      this.scheduler.setContextAvailable(true);
    }
  }

  private updatePixelRatio(): void {
    this.renderer.setPixelRatio(
      effectivePixelRatio(this.maximumPixelRatio, window.devicePixelRatio),
    );
  }

  private readonly resize = (): void => {
    const width = Math.max(1, this.canvas.clientWidth);
    const height = Math.max(1, this.canvas.clientHeight);
    this.camera.aspect = width / height;
    this.renderer.setSize(width, height, false);
    if (this.avatarBounds === null) {
      this.camera.updateProjectionMatrix();
    } else {
      framePerspectiveCamera(this.camera, this.avatarBounds);
    }
  };
}

export function effectivePixelRatio(
  configuredMaximum: number,
  devicePixelRatio: number,
): number {
  const maximum = Number.isFinite(configuredMaximum)
    ? Math.min(
        MAXIMUM_PIXEL_RATIO,
        Math.max(MINIMUM_PIXEL_RATIO, configuredMaximum),
      )
    : MAXIMUM_PIXEL_RATIO;
  const device = Number.isFinite(devicePixelRatio)
    ? Math.max(MINIMUM_PIXEL_RATIO, devicePixelRatio)
    : 1;
  return Math.min(maximum, device);
}
