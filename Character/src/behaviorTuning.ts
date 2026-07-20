export interface PlaybackTuning {
  readonly crossfadeMilliseconds: number;
}

export interface DirectorTuning {
  readonly noticeMilliseconds: number;
  readonly defaultSettleMilliseconds: number;
  readonly completionSettleMilliseconds: number;
  readonly requestProtectedMilliseconds: number;
  readonly longWorkMilliseconds: number;
  readonly quietThresholdMinimumMilliseconds: number;
  readonly quietThresholdMaximumMilliseconds: number;
  readonly requestMaximumAgeMilliseconds: number;
  readonly terminalMaximumAgeMilliseconds: number;
}

export interface AttentionTuning {
  readonly pointerHoldMilliseconds: number;
  readonly pointerExitGraceMilliseconds: number;
  readonly pointerCooldownMilliseconds: number;
  readonly gazeTimeConstantMilliseconds: number;
}

export interface PhysiologyTuning {
  readonly mouthTargetMinimumMilliseconds: number;
  readonly mouthTargetMaximumMilliseconds: number;
  readonly mouthWeightMinimum: number;
  readonly mouthWeightMaximum: number;
  readonly mouthAttackMilliseconds: number;
  readonly mouthDecayMilliseconds: number;
  readonly blinkMinimumMilliseconds: number;
  readonly blinkMaximumMilliseconds: number;
  readonly blinkAttackMilliseconds: number;
  readonly blinkHoldMilliseconds: number;
  readonly blinkDecayMilliseconds: number;
}

export const BehaviorTuning = Object.freeze({
  director: Object.freeze({
    noticeMilliseconds: 160,
    defaultSettleMilliseconds: 800,
    completionSettleMilliseconds: 1_200,
    requestProtectedMilliseconds: 350,
    longWorkMilliseconds: 25_000,
    quietThresholdMinimumMilliseconds: 240_000,
    quietThresholdMaximumMilliseconds: 360_000,
    requestMaximumAgeMilliseconds: 1_500,
    terminalMaximumAgeMilliseconds: 4_000,
  }) satisfies DirectorTuning,
  attention: Object.freeze({
    pointerHoldMilliseconds: 800,
    pointerExitGraceMilliseconds: 350,
    pointerCooldownMilliseconds: 12_000,
    gazeTimeConstantMilliseconds: 100,
  }) satisfies AttentionTuning,
  physiology: Object.freeze({
    mouthTargetMinimumMilliseconds: 120,
    mouthTargetMaximumMilliseconds: 250,
    mouthWeightMinimum: 0.12,
    mouthWeightMaximum: 0.30,
    mouthAttackMilliseconds: 80,
    mouthDecayMilliseconds: 140,
    blinkMinimumMilliseconds: 4_000,
    blinkMaximumMilliseconds: 8_000,
    blinkAttackMilliseconds: 90,
    blinkHoldMilliseconds: 30,
    blinkDecayMilliseconds: 120,
  }) satisfies PhysiologyTuning,
  playback: Object.freeze({
    crossfadeMilliseconds: 250,
  }) satisfies PlaybackTuning,
});
