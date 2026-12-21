# #1110 — read-only app-events v1 refinement

## Contract and current code

The accepted 2026-11-24 issue is authoritative: implement all four events on one `/ws/v1/app/events` socket, not the historical workflow-only slice. L3: a new public contract crosses workflow state, WebUI listener generations, admission and consumer cleanup.

`WorkflowController` commits synchronously and increments its existing process-local revision on every update, including no-op writes. Preserve its JSON and plugin ChangeNotifier contract. Capture each committed revision with its complete `currentWorkflow.toJson()`; serialize subscription snapshot initialization and subsequent live occurrences without asynchronous gaps. Account for reentrant controller listeners; do not pair an old revision with newer state or lose an intermediate commit.

`WebUIService.serveFolderAtPath` owns skin binding, entry redirect, aliases and lifecycle fencing. Publish ready only after successful skin and entry bindings for the current generation, never from `isServing` alone. Stop/restart/recovery must report actual shutdown with previous public skin ID/port and reject superseded readiness. Its internal identity can be a filesystem path, so it must not be forwarded as a skin ID. No native SkinView event is implemented.

`startWebServer` registers handlers once and reuses them during listener recovery. Register the new channel through the existing router and `admittedWebSocketHandler`, preserving all middleware, admission, plugin events and typed sockets. Keep live occurrence encoding shared across subscribers and snapshot IDs connection-specific. Inbound data is ignored, not dispatched.

## Smallest design choices

- A dedicated app-events handler owns socket listeners and shared occurrences; no universal bus or plugin delivery.
- A minimal committed-workflow observation surface is acceptable if ChangeNotifier cannot guarantee reentrant ordering, with unchanged existing notifications and revision policy.
- A public-data-only WebUI lifecycle observation surface is independent of native view adoption. Optional skin ID is omitted if no authoritative public ID is available; never infer it from a directory basename. Wire an explicit public-ID lookup separately from the internal stable-port identity.
- Maintainer refinement: stopped describes actual shutdown of the previously active listener, including replacement and failed replacement, not only explicit stopServing. Capture the previous public ID/port; publish after confirmed closure, before subsequent ready, without late stops from an obsolete attempt.
- No changes to REST revisions/ETags, authorization policy or plugin permissions.
- Document forward compatibility, best-effort live delivery, initial snapshots and reconnect reconciliation in AsyncAPI, Api.md and Skins.md.

## Implementation and proof

1. Delegate one writer to add failing workflow/socket and WebUI lifecycle tests, then implementation and docs. Preserve red output before implementation. Focus: app-events tests, WebUI lifecycle tests, existing workflow/plugin/admission and listener recovery tests.
2. Lead independently inspects scope/status and runs focused tests. Archive this design rationale before final capture.
3. Freeze against `95f8b4703e744d1802e790f922e766b00b96e330`; lead runs scoped CI-pinned formatting, focused tests, analyzer, full suite, isolated two-client persistent WebSocket smoke and executable invariant/counterexample/control probes through candidate helper.
4. Two independent different-model reviewers inspect the same packet; bounded cross-exam for disputed claims; new candidate/gates/review for any fix. Local conventional commit only, committed mapping and `.lane/closeout.md`.

## Environment and explicit decisions

Lead tools verified: native inspection/edit/write, working ctx_shell, subagent, native bg_wait and subagent_supervisor. Flutter 3.47.9 / Dart 3.13.7 match CI. Clean starting tree at pinned base. No hardware, publication or GitHub mutations.

Supervisor approved ignored lane-local flutter-tester harness with real main/router/controllers/producers/sockets; only platform/storage/transport boundaries may be faked. Try no production changes first; no runtime configuration or injection seams solely for smoke without further approval. Fixed ports may be used only if free and exclusively owned. Retain source/trace and label simulated flutter-tester, not native view/hardware proof. Use sb-dev where supported, explicitly record limitations.

The supplemental council-mode pass-contracts reference is missing; supervisor approved following the complete A-Team Phase 3b two-model independent review and bounded cross-exam protocol directly.
