Runtime reports exact: codex-cli 0.145.0
Experimental privacy disclosure accepted for this release
Built apps contain usage text plus `voice.html` and `voice-runtime.mjs` only
All automated gates pass

# Live Voice release checklist

Record the exact Codex version, macOS version, input and output routes, and whether the backend path was usable. A fake-server pass is not evidence of live WebRTC.

## Hardware and permissions

- [ ] Exercise the built-in microphone and speaker, a wired headset, and Bluetooth input/output when available.
- [ ] Test permission allow, denial, System Settings recovery, and verify one Start click does not produce a second permission grant.
- [ ] Confirm capture is microphone-only; manually verify the local page cannot initiate camera or display capture.
- [ ] Verify listening, remote audio, mute/unmute, barge-in, and acoustic echo cancellation.

## Lifecycle and recovery

- [ ] End during permission, each connecting milestone, active listening, and stopping.
- [ ] Test network loss and the upstream `call_id_not_found` path.
- [ ] Change thread/folder, reconnect, sleep the system, lock/unlock, and quit in every voice phase. Confirm screen sleep alone leaves voice running.
- [ ] Collapse the pet and verify status-menu Mute/Unmute and End remain available.
- [ ] Confirm no automatic voice restart after wake, reconnect, or failure.

## Privacy and interaction boundaries

- [ ] Verify delegated work and native approval remain usable with no captions or transcript-derived speaking state.
- [ ] End an unfinished utterance and confirm no client-synthesized transcript tail appears.
- [ ] Read-only observe representative Codex SQLite log growth and confirm the privacy disclosure remains accurate. Never mutate or delete the shared database.
- [ ] Use Instruments to check for leaked WebViews, media tracks, peers, data channels, tasks, and excessive idle energy.

## Evidence

- [ ] Attach build/test output and hardware route notes to the release record.
- [ ] Record whether the upstream backend completed a live WebRTC session; record failures separately from local UI and fake-server checks.
