# P1 Robustness Fixes Design

## Goal

Resolve the three agreed P1 issues with surgical changes: make approvals fully informed, preserve JSON-RPC traffic in order without silent loss, and bound all RPC and subprocess operations with deterministic cleanup.

## Constraints

- Work directly on `master`.
- Preserve the existing SwiftUI, actor, and JSON-RPC architecture.
- Add no third-party dependencies.
- Make no unrelated refactors or P2 fixes.
- Preserve current functionality and protocol compatibility.

## Approval presentation

Replace the single first-match approval context string with a small typed presentation model. Approval cards will render every security-relevant value that is present: command, working directory, reason, file-change item or diff, granted write root, network approval context, additional permissions, and proposed execution or network policy amendments.

When the request supplies `availableDecisions`, the card will render only those decisions, in protocol order. When the field is absent, the current four decisions remain available for backward compatibility. Unknown decision values will not create a button.

The response wire format remains unchanged.

## Ordered, lossless transport

Replace both `.bufferingNewest(500)` streams with lossless streams so JSON-RPC responses, server requests, and lifecycle events cannot be silently discarded.

Replace per-read unstructured tasks with one long-lived reader per child-process output pipe. Each reader will consume its pipe sequentially, keeping stdout byte chunks in read order and draining stderr concurrently. Stdout remains framed by the existing `JSONLineFramer`; stderr remains limited to its existing 64 KiB diagnostic tail.

The transport will continue to serialize writes through its actor.

## Deadlines and deterministic recovery

Each JSON-RPC request will have an injectable deadline, defaulting to 30 seconds. Completion, failure, timeout, cancellation, and shutdown will all remove and resume the pending continuation exactly once. A malformed JSON-RPC line is treated as connection corruption: the bridge shuts down and fails every pending request rather than remaining connected with an unknowable pending state.

Login-shell environment resolution will drain stdout and stderr while the process runs and enforce a 10-second deadline. The standalone `codex --version` subprocess will be removed; the displayed version will instead be parsed from the app-server initialization metadata, avoiding a redundant startup process.

Transport shutdown will close standard input, request graceful termination, wait for a one-second grace period, then send `SIGKILL` and reap the child if it does not exit. Reader tasks and pipe handles will be cleaned up once.

## Testing

Focused regression tests will cover:

- simultaneous display of approval reason and file-change data;
- network and policy context display;
- filtering buttons by `availableDecisions`;
- ordered delivery across a burst larger than the former 500-event buffers;
- RPC timeout and task cancellation cleanup;
- malformed-message shutdown and failure of pending work;
- subprocess output draining, timeout, and termination escalation where practical without timing-sensitive UI tests.

The full macOS test suite, static analyzer, and Release build must pass before completion.

## Non-goals

This change will not address thread-resume fallback policy, MCP schema coverage, activity deduplication, general configuration cleanup, app signing, sandbox policy, window placement, or other P2 findings.
