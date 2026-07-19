import { VRMAnimation } from "@pixiv/three-vrm-animation";

export const MAX_REPEAT_VECTOR_SEAM = 0.02;
export const MAX_REPEAT_ROTATION_SEAM_RADIANS = 0.05;
export const MAX_IN_PLACE_ROOT_DISPLACEMENT = 0.05;

export function validateMotionAnimation(definition, animations) {
  if (
    !Array.isArray(animations) ||
    animations.length !== 1 ||
    !(animations[0] instanceof VRMAnimation)
  ) {
    throw new Error(`Motion ${definition.id} must contain exactly one VRM animation`);
  }
  const animation = animations[0];
  if (!Number.isFinite(animation.duration) || animation.duration <= 0) {
    throw new Error(`Motion ${definition.id} must have a finite positive duration`);
  }
  const tracks = animationTracks(animation);
  if (tracks.length === 0) {
    throw new Error(`Motion ${definition.id} must contain a nonempty animation`);
  }
  validateFiniteTracks(definition.id, tracks);
  return animation;
}

export function validateMotionPhysicalPolicy(definition, animation) {
  if (definition.loop === "repeat") {
    const vectorSeam = maximumVectorSeam(animation);
    if (vectorSeam > MAX_REPEAT_VECTOR_SEAM) {
      throw new Error(
        `Motion ${definition.id} vector loop seam ${vectorSeam} exceeds ${MAX_REPEAT_VECTOR_SEAM}`,
      );
    }
    const rotationSeam = maximumRotationSeam(animation);
    if (rotationSeam > MAX_REPEAT_ROTATION_SEAM_RADIANS) {
      throw new Error(
        `Motion ${definition.id} rotation loop seam ${rotationSeam} exceeds ` +
          `${MAX_REPEAT_ROTATION_SEAM_RADIANS}`,
      );
    }
  }

  if (definition.rootPolicy === "inPlace" && definition.availability !== "quarantined") {
    const displacement = netRootDisplacement(animation);
    if (displacement > MAX_IN_PLACE_ROOT_DISPLACEMENT) {
      throw new Error(
        `Motion ${definition.id} in-place root displacement ${displacement} exceeds ` +
          `${MAX_IN_PLACE_ROOT_DISPLACEMENT}`,
      );
    }
  }
}

export function validateRetargetedMotionClip(definition, avatarId, clip) {
  if (
    clip === null ||
    typeof clip !== "object" ||
    !Number.isFinite(clip.duration) ||
    clip.duration <= 0 ||
    !Array.isArray(clip.tracks) ||
    clip.tracks.length === 0
  ) {
    throw new Error(
      `Motion ${definition.id} did not produce a finite nonempty clip for ${avatarId}`,
    );
  }
  validateFiniteTracks(`${definition.id} clip for ${avatarId}`, clip.tracks);
}

function animationTracks(animation) {
  return [
    ...animation.humanoidTracks.translation.values(),
    ...animation.humanoidTracks.rotation.values(),
    ...animation.expressionTracks.preset.values(),
    ...animation.expressionTracks.custom.values(),
    ...(animation.lookAtTrack === null ? [] : [animation.lookAtTrack]),
  ];
}

function validateFiniteTracks(label, tracks) {
  for (const track of tracks) {
    if (
      track.times.length === 0 ||
      track.values.length === 0 ||
      !Array.from(track.times).every(Number.isFinite) ||
      !Array.from(track.values).every(Number.isFinite)
    ) {
      throw new Error(`Motion ${label} must contain finite keyframes`);
    }
  }
}

function maximumVectorSeam(animation) {
  const tracks = [
    ...animation.humanoidTracks.translation.values(),
    ...animation.expressionTracks.preset.values(),
    ...animation.expressionTracks.custom.values(),
    ...(animation.lookAtTrack === null ? [] : [animation.lookAtTrack]),
  ];
  return tracks.reduce((maximum, track) => Math.max(maximum, vectorTrackSeam(track)), 0);
}

function vectorTrackSeam(track) {
  const size = track.getValueSize();
  const last = track.values.length - size;
  const differences = [];
  for (let index = 0; index < size; index += 1) {
    differences.push(track.values[last + index] - track.values[index]);
  }
  return Math.hypot(...differences);
}

function maximumRotationSeam(animation) {
  let maximum = 0;
  for (const track of animation.humanoidTracks.rotation.values()) {
    const values = track.values;
    const last = values.length - 4;
    const dot = Math.abs(
      values[0] * values[last] +
      values[1] * values[last + 1] +
      values[2] * values[last + 2] +
      values[3] * values[last + 3],
    );
    maximum = Math.max(maximum, 2 * Math.acos(Math.min(1, dot)));
  }
  return maximum;
}

function netRootDisplacement(animation) {
  const track = animation.humanoidTracks.translation.get("hips");
  if (track === undefined) {
    return 0;
  }
  return vectorTrackSeam(track);
}
