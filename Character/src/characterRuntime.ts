import {
  CharacterProtocolError,
  validateCharacterCommand,
  type AvatarId,
  type CharacterOperation,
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
  setIntent(mood: Mood, speaking: boolean): void;
  setAttentionTarget(x: number, y: number, active: boolean): void;
}

export interface CharacterRuntimeOptions {
  animations: CharacterAnimationPort;
  renderer: CharacterRendererPort;
  life: ProceduralLifePort;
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

    switch (command.operation) {
      case "configure": {
        const configuration = command.payload;
        this.reduceMotion = configuration.reduceMotion;
        this.options.life.configure(configuration.reduceMotion);
        this.options.renderer.setReduceMotion(configuration.reduceMotion);
        this.options.renderer.setMaximumPixelRatio(
          configuration.maximumPixelRatio,
        );
        const result =
          this.options.animations.snapshot.avatar === null
            ? await this.options.animations.initialize(configuration.avatar)
            : await this.options.animations.switchAvatar(configuration.avatar);
        if (result !== "applied") {
          throw new Error("Avatar configuration was superseded");
        }
        return { configured: true, avatar: configuration.avatar };
      }
      case "setIntent": {
        const intent = command.payload;
        this.options.life.setIntent(intent.mood, intent.speaking);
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
      case "dispose":
        this.disposed = true;
        this.options.animations.dispose();
        this.options.renderer.dispose();
        return { disposed: true };
    }
  }

  public completeActiveReaction(): void {
    const sequence = this.behavior.activeReaction?.sequence;
    if (sequence === undefined) {
      return;
    }
    this.behavior = reduceBehavior(this.behavior, {
      type: "reactionCompleted",
      sequence,
    }).state;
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
