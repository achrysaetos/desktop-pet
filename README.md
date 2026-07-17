# Desktop Pet Codex Bridge MVP

Desktop Pet is a macOS 14+ SwiftUI/AppKit overlay backed by one long-lived local Codex app-server process. It is intentionally thin: one normalized folder, one selected task, one visible turn, and no second transcript or task database.

By default the pet inherits the selected task's Codex configuration. It never overrides sandbox or approval policy. A user may explicitly queue a model or approval reviewer override for the next turn only.

The app is an unsigned local Xcode build and is not sandboxed at the macOS app level. Codex remains responsible for its own sandbox and approval policy.

## Run

Requirements:

- macOS 14 or newer
- Xcode 26 or a compatible Swift 6 toolchain
- Node.js 20.19 or newer, or Node.js 22.12 or newer
- Authenticated Codex 0.144.4 at `/opt/homebrew/bin/codex`

Install the lockfile-pinned character build dependencies once:

```sh
cd Character
npm ci
```

Open `DesktopPet.xcodeproj`, select the `DesktopPet` scheme, and Run. The accessory app has no Dock icon. A draggable VRM character appears near the upper-right of the main display and joins every Space. Xcode builds the renderer from the existing local dependencies; it never installs packages or accesses the network. If dependencies are missing, the build prints the recovery command above.

From the command line:

```sh
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO
```

## Folder and task management

Desktop Pet persists only the selected normalized folder, selected task ID, collapsed state, and versioned character preferences. Character preferences contain avatar, size, normalized display placement, interaction/motion settings, and celebration timing; they contain no task content. The control panel remains anchored beside the character and has no independently persisted position. The app does not persist prompts, responses, credentials, environment variables, or protocol traffic.

At startup it connects to app-server and validates the saved folder. A saved task is resumed; if that task is specifically stale or unavailable, a fresh task is started in the same folder. Authentication, transport, configuration, and other resume failures remain visible errors and do not silently create a replacement.

Folder changes are transactional from the user's perspective: the new task must start successfully before the folder/task pair is saved. **New Thread** creates a task in the current folder. **Recent** lists at most 10 non-archived tasks for the exact normalized cwd, newest first, from these sources:

```text
cli, vscode, appServer
```

Switching commits the new selection immediately, then best-effort unsubscribes the previous idle task. Events from every unselected task are ignored.

Resuming shows the task name or preview and last-active time. The prior conversation remains stored by Codex, but Desktop Pet intentionally does not render historical transcript messages.

## Turns, steering, and settings

Left-click the character to open its native conversation composer above or below the character. When the composer is inactive, a bounded passive thought history fades near the character. While a turn started by Desktop Pet is active, the same character composer sends `turn/steer` with that turn's expected ID; **Stop** also applies only to that pet-owned turn. Text is cleared only after a successful submission and is restored without overwriting newly typed text after failure.

Right-click the character, or choose **Open Panel** from the status item, to open the settings and Activity panel. The panel contains attention requests, task and character settings, a session-only Activity disclosure with the full selectable latest response and diagnostics, and recovery controls. It no longer contains a conversation transcript or composer. Pending attention may reveal this panel with `orderFrontRegardless` without activating Desktop Pet, taking key focus, or interrupting work in another application.

An externally active task resumed from CLI, VS Code, or another app-server client shows **Working**. Desktop Pet does not steer or stop that external turn, and its composer stays disabled until the task becomes idle.

Settings begin at **Codex Default**:

- **Model:** selecting another model queues only a model override.
- **Ask me:** sends the `user` approval reviewer override.
- **Auto-review:** sends `auto_review`; Codex reviews each request and may approve or deny it. This is not unconditional approval.

Queued fields are included only in the next `turn/start`. After a successful start they become the displayed effective values and the pending override clears; later starts omit unchanged fields and inherit the task's effective Codex configuration. Failed starts preserve both the prompt and queued overrides. Reviewer selection is disabled when the effective approval policy is `never`.

## Health and requests

The paw badge and expanded header use the same icon, label, and color. Health is derived in this order:

1. **Error** — bridge, task, or terminal turn error.
2. **Offline** — app-server is disconnected.
3. **Connecting** — connecting, starting, resuming, or switching.
4. **Choose a folder** — connected without a loaded folder/task.
5. **Needs attention** — both an approval and input need a response.
6. **Needs approval** — command, file-change, or permission approval needs a response.
7. **Needs input** — structured user input or MCP elicitation needs a response.
8. **Working** — the selected task is active.
9. **Ready** — the selected task is idle.
10. **Unknown** — the selected task reports a future or unavailable status.

Only unresolved server requests for the selected task drive actionable health. After an answer is written, its card remains visible and disabled as **Resolving…** until app-server emits the matching resolution event. A write failure makes the same card actionable again. Completion, interruption, disconnect, and task replacement defensively clear stale requests.

## Startup and compatibility

Desktop Pet resolves the user's login-shell environment, launches `/opt/homebrew/bin/codex app-server --stdio` with the user home directory as the process cwd, then performs the `initialize`/`initialized` handshake. Folder-specific cwd values are supplied by explicit task requests.

There is no separate `codex --version` preflight. The detected version is extracted from the app-server `initialize` response's `userAgent`. The protocol subset is pinned and verified against Codex 0.144.4; another or missing detected version produces a nonfatal warning in the status panel.

Child stderr is retained only as a bounded 64 KiB in-memory tail for disconnect diagnostics. Unknown notification fields are ignored, unknown future task statuses map to **Unknown**, and malformed known notifications close the connection. Unsupported server request methods receive JSON-RPC `-32601`; malformed known requests receive `-32602`, surface a compatibility error for the selected task, and leave the connection usable.

## Architecture

- `ProcessRPCTransport` owns the child process, login-shell environment, serialized stdin writes, bounded JSONL framing, and bounded stderr.
- `CodexAppServer` correlates JSON-RPC requests, performs the handshake, exposes typed task/turn/model operations, maps notifications, and rejects unsupported server requests.
- `PetSession` owns main-thread selection, persistence, steering ownership, optional overrides, streaming assembly, request resolution, and health derivation.
- `PetPanelController` hosts the SwiftUI surface in a floating `NSPanel` that joins all Spaces.
- `CharacterCoordinator` owns character placement, interaction, native menus, semantic state adaptation, and renderer recovery.
- `CharacterWebViewHost` embeds one nonpersistent local `WKWebView`; the bundled TypeScript runtime owns VRM loading, animation blending, gaze, expressions, and adaptive frame scheduling.

## Character renderer workflow

The proof-of-concept page remains available for motion and avatar inspection:

```sh
cd Character
npm run dev
```

Run the complete renderer gate—including tests, typechecking, development build, production build, and deterministic production-bundle verification—with:

```sh
cd Character
npm run check
```

Production uses only local, hash-verified assets under `Character/public`. The WebView receives semantic state such as `working`, `streaming`, or `needsApproval`; prompt text, response text, paths, tool arguments, approval details, credentials, raw errors, and Codex protocol traffic never cross the bridge. Navigation, popups, downloads, capture, file selection, authentication prompts, and remote executable references are denied. The immutable VRM binaries retain their inert license/source metadata, including source URLs, but CSP and file-scoped WebKit access prevent runtime network use.

Motion behavior is catalog-driven. `standing_idle.vrma` is the temporary focused/thinking placeholder. The talking asset remains disabled as a persistent loop until a manual seam review passes, so streaming currently uses standing idle plus restrained procedural vowel expressions. Replace or approve motions by changing the catalog policy and its integrity tests, not by adding state-specific branches.

If WebGL, the page, or the Web content process fails, the native fallback and status menu remain usable. Choose **Retry Character** for a new bounded recovery attempt; **Open Panel**, **Click Through**, **Pause Animations**, **Reduce Motion**, **Reset Position**, and **Quit** remain native and independent of the renderer.

## Smoke test

1. Select a folder and create a task.
2. Quit and relaunch; confirm the same task resumes with the resume banner.
3. Start a harmless turn, steer it, and confirm it completes without creating a second turn.
4. Resume a recent CLI, VS Code, or app-server task.
5. Select a model and Auto-review; confirm the UI returns to inherited settings after the next successful start.
6. Exercise Ready, Working, streaming, actionable request, Connecting, Offline, and Error states; confirm the character reacts without exposing task content.
7. Verify click, drag, hover gaze, right-click, status-menu recovery from Click Through, avatar/size persistence, and panel anchoring.
8. Resume an externally active task and confirm Desktop Pet exposes neither Stop nor Steer.
