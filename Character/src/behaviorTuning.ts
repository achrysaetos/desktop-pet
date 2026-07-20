export interface PlaybackTuning {
  readonly crossfadeMilliseconds: number;
}

export const BehaviorTuning = Object.freeze({
  playback: Object.freeze({
    crossfadeMilliseconds: 250,
  }) satisfies PlaybackTuning,
});
