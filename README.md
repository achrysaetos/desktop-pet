# Desktop Pet Codex Bridge MVP

Desktop Pet is a macOS 14+ SwiftUI/AppKit overlay that uses the local Codex app-server as a long-lived child process. It intentionally does not set model, sandbox, approval, personality, or configuration overrides, so Codex resolves the same local configuration, `AGENTS.md`, skills, plugins/apps, MCP servers, hooks, authentication, and filesystem context it would resolve for another local Codex client.

The app is an unsigned local Xcode build. It is not sandboxed at the macOS app level; Codex remains responsible for its own sandbox and approval policy.

## Run

Requirements:

- macOS 14 or newer
- Xcode 26 or a compatible Swift 6 toolchain
- Authenticated Codex 0.144.4 at `/opt/homebrew/bin/codex`
- Project path `/Users/lecktang/Documents/desktop-pet`

Open `DesktopPet.xcodeproj`, select the `DesktopPet` scheme, and Run. The app is an accessory app without a Dock icon. A draggable paw appears near the upper-right of the main display and joins every Space.

From the command line:

```sh
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS'
```

## Behavior

- Startup runs `codex --version`, starts `codex app-server --stdio`, performs the initialize/initialized handshake, and resumes the saved pet-owned task or starts a new one.
- Messages use only `threadId` and text input. Responses stream from `item/agentMessage/delta`; `turn/completed.turn.status` ends the turn.
- Command, file, permission, structured user-input, and MCP elicitation requests are rendered in the overlay. Unknown server request methods receive JSON-RPC `-32601` and produce a visible compatibility error.
- A crashed/interrupted turn is never resent automatically. Reconnect resumes the task and leaves retrying to the user.
- Only the task ID, panel origin, and collapsed state are stored in `UserDefaults`. Prompts, responses, credentials, environment variables, and protocol traffic are not logged or persisted by Desktop Pet.
- Child stderr is retained only as a bounded 64 KiB in-memory tail for disconnect diagnostics.

The status block exposes detected Codex version, `CODEX_HOME`, cwd, model, sandbox policy, approval policy, and approval reviewer so parity can be checked without introducing overrides.

## Architecture

- `ProcessRPCTransport` resolves a login-shell environment and owns the child process, serialized stdin writes, JSONL stdout framing, and bounded stderr.
- `CodexAppServer` correlates JSON-RPC requests, performs the handshake and task/turn operations, maps notifications, and rejects unsupported server requests.
- `PetSession` owns main-thread UI state, persistence, reconnect semantics, streaming assembly, request queues, and timed user-input resolution.
- `PetPanelController` hosts the SwiftUI surface in a floating `NSPanel` that joins all Spaces.

The client implements a deliberately small, lenient protocol subset and ignores unknown notification fields. It was verified against Codex 0.144.4; another detected version is shown as a warning because app-server remains experimental.

## Optional real smoke test

After reviewing the visible effective settings in the overlay:

1. Send a harmless text-only message and confirm streamed output.
2. Quit and relaunch; confirm the same pet-owned task ID resumes.
3. Use the fake/unit fixtures for risky approval paths. Do not deliberately trigger destructive commands to test the live UI.

The pet owns its own task. It does not inject into the task currently focused in the Codex desktop app, and desktop-only capture UI, attachments, voice, model selectors, and custom plugin rendering are outside this MVP.
