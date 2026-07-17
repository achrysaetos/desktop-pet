import {
  CHARACTER_OPERATIONS,
  validateCharacterCallback,
} from "./runtimeProtocol";

export interface RendererMessageHandler {
  postMessage(payload: unknown): void;
}

export class RendererCallbacks {
  public constructor(
    private readonly handler: RendererMessageHandler | null,
    private readonly debug: boolean,
  ) {}

  public ready(): void {
    this.post({
      type: "ready",
      protocolVersion: 1,
      capabilities: [...CHARACTER_OPERATIONS],
    });
  }

  public error(code: string, message: string, recoverable: boolean): void {
    this.post({
      type: "error",
      protocolVersion: 1,
      code,
      message: [...message].slice(0, 512).join(""),
      recoverable,
    });
  }

  public metrics(counters: Record<string, number>): void {
    if (!this.debug) {
      return;
    }
    this.post({
      type: "metrics",
      protocolVersion: 1,
      counters,
    });
  }

  private post(payload: unknown): void {
    const validated = validateCharacterCallback(payload, {
      allowMetrics: this.debug,
    });
    this.handler?.postMessage(validated);
  }
}
