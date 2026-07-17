import {
  CharacterProtocolError,
  validateCharacterCommand,
  type AttentionMode,
  type AvatarId,
  type CharacterCommand,
  type Mood,
} from "./runtimeProtocol";
import {
  initialBehaviorState,
  reduceBehavior,
  type BehaviorState,
  type BodyMotionEffect,
} from "./behaviorPolicy";
import type { MotionId } from "./catalog";

type AvatarSwitchResult = "applied" | "superseded";
type BufferedCommand = Exclude<
  CharacterCommand,
  { operation: "dispose" }
>;
type BufferedOperation = BufferedCommand["operation"];
export type SuspendedReactionPolicy = "discard" | "newest";

interface PendingCommand {
  command: BufferedCommand;
  reject: (reason: unknown) => void;
  resolve: (value: unknown) => void;
}

interface ResumeRequest {
  generation: number;
  promise: Promise<boolean>;
}

const REPLAY_ORDER: readonly BufferedOperation[] = [
  "configure",
  "setIntent",
  "setAttentionTarget",
  "setVisibility",
  "react",
];

export interface CharacterAnimationPort {
  readonly snapshot: { avatar: AvatarId | null };
  initialize(id: AvatarId): Promise<AvatarSwitchResult>;
  switchAvatar(id: AvatarId): Promise<AvatarSwitchResult>;
  requestMotion(id: MotionId): void;
  replaceMotion(id: MotionId): void;
  dispose(): void;
}

export interface CharacterRendererPort {
  setMaximumPixelRatio(maximum: number): void;
  setReduceMotion(reduceMotion: boolean): void;
  setVisible(visible: boolean): void;
  noteInteraction(): void;
  dispose(): void;
}

export interface ProceduralLifePort {
  configure(reduceMotion: boolean): void;
  setIntent(
    mood: Mood,
    speaking: boolean,
    attention: AttentionMode,
  ): void;
  setAttentionTarget(x: number, y: number, active: boolean): void;
}

export interface CharacterRuntimeOptions {
  animations: CharacterAnimationPort;
  renderer: CharacterRendererPort;
  life: ProceduralLifePort;
  reportError?: (
    code: string,
    message: string,
    recoverable: boolean,
  ) => void;
  onDispose?: () => void;
}

export interface DesktopPetCharacterFacade {
  receive(operation: unknown, payload: unknown): Promise<unknown>;
}

const DIRECT_INTERACTIONS = new Set([
  "click",
  "pet",
  "playfulDanceArms",
  "playfulDanceSnake",
]);

export class CharacterRuntime {
  private behavior: BehaviorState = initialBehaviorState();
  private reduceMotion = false;
  private disposed = false;
  private suspended = false;
  private suspensionGeneration = 0;
  private reactionPolicy: SuspendedReactionPolicy = "discard";
  private readonly pending = new Map<BufferedOperation, PendingCommand>();
  private resumeBarrier: Promise<void> = Promise.resolve();
  private resumeRequest: ResumeRequest | null = null;

  public constructor(private readonly options: CharacterRuntimeOptions) {}

  public async receive(
    operation: unknown,
    payload: unknown,
  ): Promise<unknown> {
    const command = validateCharacterCommand(operation, payload);
    if (this.disposed) {
      if (command.operation === "dispose") {
        return { disposed: true };
      }
      throw new CharacterProtocolError("Character runtime is disposed");
    }
    if (command.operation === "dispose") {
      return this.dispose();
    }
    if (this.suspended) {
      return this.enqueue(command);
    }
    return this.execute(command);
  }

  public suspend(reactionPolicy: SuspendedReactionPolicy): void {
    if (this.disposed) {
      return;
    }
    this.suspended = true;
    this.reactionPolicy = reactionPolicy;
    this.suspensionGeneration += 1;
    if (reactionPolicy === "discard") {
      const reaction = this.pending.get("react");
      if (reaction !== undefined) {
        this.pending.delete("react");
        reaction.resolve({ applied: false, discarded: true });
      }
    }
  }

  public resume(): Promise<boolean> {
    if (this.disposed || !this.suspended) {
      return Promise.resolve(!this.disposed);
    }
    const generation = this.suspensionGeneration;
    if (this.resumeRequest?.generation === generation) {
      return this.resumeRequest.promise;
    }
    const promise = this.resumeBarrier.then(() =>
      this.replaySuspendedCommands(generation),
    );
    this.resumeBarrier = promise.then(
      () => undefined,
      () => undefined,
    );
    const request = { generation, promise };
    this.resumeRequest = request;
    const clearRequest = (): void => {
      if (this.resumeRequest === request) {
        this.resumeRequest = null;
      }
    };
    void promise.then(clearRequest, clearRequest);
    return promise;
  }

  private async replaySuspendedCommands(
    generation: number,
  ): Promise<boolean> {
    while (
      !this.disposed &&
      this.suspended &&
      generation === this.suspensionGeneration
    ) {
      const pending = this.takeNextPending();
      if (pending === null) {
        this.suspended = false;
        return true;
      }
      try {
        pending.resolve(await this.execute(pending.command));
      } catch (error) {
        pending.reject(error);
      }
    }
    return false;
  }

  public completeActiveReaction(): void {
    const sequence = this.behavior.activeReaction?.sequence;
    if (sequence === undefined) {
      return;
    }
    const result = reduceBehavior(this.behavior, {
      type: "reactionCompleted",
      sequence,
    });
    this.behavior = result.state;
    this.applyEffect(result.effect);
  }

  private async execute(command: BufferedCommand): Promise<unknown> {
    switch (command.operation) {
      case "configure": {
        const configuration = command.payload;
        this.reduceMotion = configuration.reduceMotion;
        this.options.life.configure(configuration.reduceMotion);
        this.options.renderer.setReduceMotion(configuration.reduceMotion);
        this.options.renderer.setMaximumPixelRatio(
          configuration.maximumPixelRatio,
        );
        let result: AvatarSwitchResult;
        try {
          result =
            this.options.animations.snapshot.avatar === null
              ? await this.options.animations.initialize(configuration.avatar)
              : await this.options.animations.switchAvatar(configuration.avatar);
        } catch (error) {
          if (this.disposed) {
            throw new CharacterProtocolError("Character runtime is disposed");
          }
          this.reportError(
            "avatar_configuration_failed",
            errorMessage(error),
            true,
          );
          throw error;
        }
        if (this.disposed) {
          throw new CharacterProtocolError("Character runtime is disposed");
        }
        if (result !== "applied") {
          const error = new Error("Avatar configuration was superseded");
          this.reportError(
            "avatar_configuration_superseded",
            error.message,
            true,
          );
          throw error;
        }
        return { configured: true, avatar: configuration.avatar };
      }
      case "setIntent": {
        const intent = command.payload;
        this.options.life.setIntent(
          intent.mood,
          intent.speaking,
          intent.attention,
        );
        const result = reduceBehavior(this.behavior, {
          type: "intent",
          base: intent.base,
          speaking: intent.speaking,
        });
        this.behavior = result.state;
        this.applyEffect(result.effect);
        return { applied: true };
      }
      case "react": {
        const reaction = command.payload;
        const result = reduceBehavior(this.behavior, {
          type: "reaction",
          reaction: reaction.reaction,
          sequence: reaction.sequence,
          reduceMotion: this.reduceMotion,
        });
        this.behavior = result.state;
        this.applyEffect(result.effect);
        if (DIRECT_INTERACTIONS.has(reaction.reaction)) {
          this.options.renderer.noteInteraction();
        }
        return { applied: result.effect !== null };
      }
      case "setAttentionTarget": {
        const target = command.payload;
        this.options.life.setAttentionTarget(
          target.x,
          target.y,
          target.active,
        );
        return { applied: true };
      }
      case "setVisibility":
        this.options.renderer.setVisible(command.payload.visible);
        return { applied: true };
    }
  }

  private enqueue(command: BufferedCommand): Promise<unknown> {
    if (command.operation === "react" && this.reactionPolicy === "discard") {
      return Promise.resolve({ applied: false, discarded: true });
    }
    return new Promise((resolve, reject) => {
      const previous = this.pending.get(command.operation);
      previous?.resolve({ applied: false, coalesced: true });
      this.pending.set(command.operation, { command, reject, resolve });
    });
  }

  private takeNextPending(): PendingCommand | null {
    for (const operation of REPLAY_ORDER) {
      const pending = this.pending.get(operation);
      if (pending !== undefined) {
        this.pending.delete(operation);
        return pending;
      }
    }
    return null;
  }

  private dispose(): { disposed: true } {
    this.disposed = true;
    this.suspended = false;
    this.suspensionGeneration += 1;
    const terminalError = new CharacterProtocolError(
      "Character runtime was disposed before applying the command",
    );
    for (const pending of this.pending.values()) {
      pending.reject(terminalError);
    }
    this.pending.clear();

    let firstFailure: { error: unknown } | null = null;
    for (const cleanup of [
      () => this.options.animations.dispose(),
      () => this.options.renderer.dispose(),
      () => this.options.onDispose?.(),
    ]) {
      try {
        cleanup();
      } catch (error) {
        firstFailure ??= { error };
      }
    }
    if (firstFailure !== null) {
      throw firstFailure.error;
    }
    return { disposed: true };
  }

  private reportError(
    code: string,
    message: string,
    recoverable: boolean,
  ): void {
    try {
      this.options.reportError?.(code, message, recoverable);
    } catch {
      // A native callback failure must not replace the operation's rejection.
    }
  }

  private applyEffect(effect: BodyMotionEffect | null): void {
    if (effect === null) {
      return;
    }
    if (effect.replace) {
      this.options.animations.replaceMotion(effect.motion);
    } else {
      this.options.animations.requestMotion(effect.motion);
    }
  }
}

export function installCharacterFacade(
  runtime: Pick<CharacterRuntime, "receive">,
  target: Record<string, unknown> = globalThis as Record<string, unknown>,
): DesktopPetCharacterFacade {
  if (Object.prototype.hasOwnProperty.call(target, "desktopPetCharacter")) {
    throw new Error("desktopPetCharacter is already installed");
  }
  const facade = Object.freeze({
    receive: (operation: unknown, payload: unknown) =>
      runtime.receive(operation, payload),
  });
  Object.defineProperty(target, "desktopPetCharacter", {
    value: facade,
    configurable: false,
    enumerable: false,
    writable: false,
  });
  return facade;
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : "Avatar configuration failed";
}
