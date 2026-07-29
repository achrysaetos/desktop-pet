import { createVoiceRuntime } from "./voice-runtime.mjs";

const runtime = createVoiceRuntime({
  adapter: {
    getUserMedia: (constraints) => navigator.mediaDevices.getUserMedia(constraints),
    createPeerConnection: () => new RTCPeerConnection(),
    createMediaStream: (tracks) => new MediaStream(tracks),
    audioElement: document.getElementById("remote-audio"),
  },
  emit: (message) => globalThis.webkit.messageHandlers.desktopPetVoice.postMessage(message),
});

globalThis.desktopPetVoice = Object.freeze({
  start: (generation) => runtime.start(generation),
  applyAnswer: (generation, sdp) => runtime.applyAnswer(generation, sdp),
  setMuted: (generation, muted) => runtime.setMuted(generation, muted),
  stopMedia: (generation) => runtime.stopMedia(generation),
  closeTransport: (generation) => runtime.closeTransport(generation),
});
globalThis.dispatchEvent(new Event("desktopPetVoiceReady"));
