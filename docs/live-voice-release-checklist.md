Runtime reports exact: codex-cli 0.145.0
Experimental privacy disclosure accepted for this release
Built Debug and Release apps contain usage text and exact Voice resources
- [ ] All automated gates pass

# Live Voice release checklist

Record the exact Codex version, macOS version, input and output routes, and whether the backend path was usable. A fake-server pass is not evidence of live WebRTC.

## Automated gate

- [ ] Run [the canonical repository gate](../scripts/check) with `./scripts/check` and attach its complete output to the release record.

The remaining checks are manual release evidence; the automated gate does not
replace microphone hardware, TCC, route, real-backend, Instruments, or SQLite
observation.

## Hardware and permissions

- [ ] Exercise the built-in microphone and speaker, a wired headset, and Bluetooth input/output when available.
- [ ] Test permission allow, denial, System Settings recovery, and verify one Start click does not produce a second permission grant.
- [ ] Confirm capture is microphone-only; manually verify the local page cannot initiate camera or display capture.
- [ ] Verify listening, speaking, mute/unmute, barge-in, and acoustic echo cancellation.

## Lifecycle and recovery

- [ ] End during permission, each connecting milestone, active speech, and stopping.
- [ ] Confirm local microphone release completes before the epoch-bound remote Stop is admitted, while the peer and WebView remain owned until remote settlement or deadline.
- [ ] Confirm normal stop waits for the owned terminal close (`requested` or `transport_closed`); abnormal close reasons and pre-stop close notifications remain reconnect-gated.
- [ ] Test network loss and the upstream `call_id_not_found` path.
- [ ] Change thread/folder, reconnect, sleep the system, lock/unlock, and quit in every voice phase. Confirm screen sleep alone leaves voice running.
- [ ] Collapse the pet and verify status-menu Mute/Unmute and End remain available.
- [ ] Confirm no automatic voice restart after wake, reconnect, or failure.

## Privacy and interaction boundaries

- [ ] Verify delegated work status and native approval work without pet-owned transcript or tool leakage.
- [ ] End an unfinished utterance and confirm no client-synthesized transcript tail appears.
- [ ] Read-only observe representative Codex SQLite log growth and confirm the privacy disclosure remains accurate. Never mutate or delete the shared database.
- [ ] Use Instruments to check for leaked WebViews, media tracks, peers, data channels, tasks, and excessive idle energy.

## Evidence

- [ ] Attach build/test output and hardware route notes to the release record.
- [ ] Record whether the upstream backend completed a live WebRTC session; record failures separately from local UI and fake-server checks.
