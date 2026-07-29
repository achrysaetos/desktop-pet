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

Desktop Pet persists only the selected normalized folder, selected task ID, **Keep Latest Reply Visible** preference, and versioned character preferences. Character preferences persist avatar, size, normalized display placement, and interaction/motion choices. Behavioral selection history and timing are runtime-only, and no collapsed-surface state or task content is persisted. The app does not persist prompts, responses, credentials, environment variables, or protocol traffic.

At startup it connects to app-server and validates the saved folder. A saved task is resumed; if that task is specifically stale or unavailable, a fresh task is started in the same folder. Authentication, transport, configuration, and other resume failures remain visible errors and do not silently create a replacement.

Folder changes are transactional from the user's perspective: the new task must start successfully before the folder/task pair is saved. The native **Task** submenu contains **Choose Folder…**, **Recent Tasks**, **New Task**, **Model**, **Approval Reviewer**, and **Keep Latest Reply Visible**. **New Task** creates a task in the current folder. **Recent Tasks** lists at most 10 non-archived tasks for the exact normalized cwd, newest first, from these sources:

```text
cli, vscode, appServer
```

Switching commits the new selection immediately, then best-effort unsubscribes the previous idle task. Events from every unselected task are ignored.

Recent Tasks uses name/preview labels ordered by recency. The prior conversation remains stored by Codex, but Desktop Pet intentionally does not render historical transcript messages.

## Turns, steering, and native menus

An idle composer starts a turn. While a turn started by Desktop Pet is active, the same composer sends `turn/steer` with that turn's expected ID; **Stop** also applies only to that pet-owned turn. Text is cleared only after a successful submission and is restored without overwriting newly typed text after failure.

An externally active task resumed from CLI, VS Code, or another app-server client shows **Working**. Desktop Pet does not steer or stop that external turn, and its composer stays disabled until the task becomes idle.

Model and reviewer selections in the **Task** submenu begin at **Codex Default**:

- **Model:** selecting another model queues only a model override.
- **Ask me:** sends the `user` approval reviewer override.
- **Auto-review:** sends `auto_review`; Codex reviews each request and may approve or deny it. This is not unconditional approval.

Queued fields are included only in the next `turn/start`. After a successful start they become the displayed effective values and the pending override clears; later starts omit unchanged fields and inherit the task's effective Codex configuration. Failed starts preserve both the prompt and queued overrides. Reviewer selection is disabled when the effective approval policy is `never`.

The native **Character** submenu contains avatar and size choices, **Click Through**, **Pause Animations**, **Reduce Motion**, **Dancing**, and **Reset Position**. **Retry Character** appears there only when renderer recovery is available. The same current-state menu is used by the menu-bar status item and by right-clicking the character. Left-clicking the character continues to open the conversation. When **Click Through** prevents character input, the status item remains available to turn it off. A conditional root **Reconnect** item appears only when connection recovery is relevant. The conversation surface mirrors vertically around the character: its textbox stays nearest the character while replies extend upward above it or downward below it.

## Health, status, and requests

The paw badge and conversation surface use the same icon, label, and color. Health is derived in this order:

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

Only unresolved server requests for the selected task drive actionable health. `AttentionPanelController` automatically presents pending forms without activating the app or stealing focus. The root menu action changes from **Open Conversation** to **Attention Required (n)…** while requests are pending; choosing it explicitly focuses the form. After an answer is written, its card remains visible and disabled as **Resolving…** until app-server emits the matching resolution event. Server resolution hides the attention panel without opening the conversation. A write failure makes the same card actionable again. Completion, interruption, disconnect, and task replacement defensively clear stale requests.

The compact **Status** submenu shows connection and effective runtime facts. **Copy Diagnostics** copies stable labeled, non-content fields only: connection, Codex version and home, workspace, effective model, sandbox, approval policy, effective reviewer, and any connection warning, discovery warning, or error. It never copies prompt or response text, request values, response bodies, tool commands, credentials, environment variables, or protocol traffic.

## Startup and compatibility

Desktop Pet resolves the user's login-shell environment, launches `/opt/homebrew/bin/codex app-server --stdio` with the user home directory as the process cwd, then performs the `initialize`/`initialized` handshake. Folder-specific cwd values are supplied by explicit task requests.

There is no separate `codex --version` preflight. The detected version is extracted from the app-server `initialize` response's `userAgent`. The protocol subset is pinned and verified against Codex 0.144.4; another or missing detected version produces a nonfatal warning in the **Status** submenu.

Child stderr is retained only as a bounded 64 KiB in-memory tail for disconnect diagnostics. Unknown notification fields are ignored, unknown future task statuses map to **Unknown**, and malformed known notifications close the connection. Unsupported server request methods receive JSON-RPC `-32601`; malformed known requests receive `-32602`, surface a compatibility error for the selected task, and leave the connection usable.

## Architecture

- `ProcessRPCTransport` owns the child process, login-shell environment, serialized stdin writes, bounded JSONL framing, and bounded stderr.
- `CodexAppServer` correlates JSON-RPC requests, performs the handshake, exposes typed task/turn/model operations, maps notifications, and rejects unsupported server requests.
- `PetSession` owns main-thread selection, persistence, steering ownership, optional overrides, streaming assembly, request resolution, and health derivation.
- `ConversationPanelController` hosts the left-click conversation surface in a floating `NSPanel` that joins all Spaces.
- `AttentionPanelController` hosts pending forms, presents them without focus theft, and hides them after resolution.
- `DesktopPetMenuController` builds the shared status-item and character right-click menu from current session and character state.
- `CharacterCoordinator` owns character placement, menu commands, semantic state adaptation, and renderer recovery; it coordinates a full-size event-transparent renderer panel with a centered one-third-width interaction child.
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

The character normally loops Standard Idle. Pointer entry, prolonged ready quiet,
prolonged silent work, requests, completion, failure, and explicit exceptional
success may trigger bounded weighted one-shots. Reduced Motion suppresses these
reactions. Manual Dancing remains an explicit separate mode.

Hand Raising, Victory, and Snake Hip Hop Dance are quarantined after the
two-avatar audition exposed camera clipping. Until an approved replacement
exists, request events are consumed quietly: they do not sample a fallback
motion or preempt body work already in progress. Exceptional success samples
only Fist Pump or Clapping, and Manual Dancing repeats Arms Hip Hop Dance.

Motion behavior is catalog-driven. Replace or approve motions through the asset
manifest, behavior policy, and their integrity tests, not by adding
state-specific branches.

If WebGL, the page, or the Web content process fails, the native character fallback and shared menu remain usable. Choose **Retry Character** in the **Character** submenu for a new bounded recovery attempt. Renderer recovery is menu-only; there is no separate renderer window command.

## Smoke test

1. Open the status-item menu and confirm **Open Conversation**, **Task**, **Character**, **Status**, and **Quit**; confirm **Reconnect** is absent while healthy and that every checkmark and enabled state matches the current session and character state.
2. Right-click the centered character region and confirm the same menu appears at the pointer. Left-click and drag there, then click both transparent side regions and confirm those clicks reach the application underneath.
3. Turn on **Click Through**, confirm the character no longer accepts input, then recover by turning it off from the status item.
4. Use **Copy Diagnostics** and confirm complete labeled fields are stable while prompt text, response bodies, request values, and tool commands are absent.
5. With a harmless structured request already available from the connected session, confirm the attention panel appears without activating the app, the root menu reads **Attention Required (1)…**, and choosing that action focuses the form.
6. Submit the request and confirm its disabled card remains as **Resolving…** until server resolution hides the attention panel without reopening the conversation.
7. Confirm no separate preference window, activity-history UI, renderer window command, or independently openable configuration surface remains.
