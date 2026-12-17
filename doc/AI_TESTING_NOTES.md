# AI Testing Notes

Read this when writing tests, choosing test tiers, debugging widget tests, or adding test helpers. Skip it for pure doc/config changes.

## Test Commands

The six-shard workflow creates one attempt-qualified manifest from the checked-out revision. The manifest job resolves the latest DYE2 release once, fetches all four official bundles, and records their installed versions and canonical content digests. Static analysis and each shard fetch the exact manifest-selected DYE2 tag independently, verify all four dependency fingerprints before work, and remeasure them in success receipts. Manifest, receipts, and machine streams use immutable run/attempt-qualified artifact names. The aggregate downloads all same-run attempts and resolves the complete public jobs snapshot before reading artifacts: GitHub may expose a successful prior execution as a newer copied job row, so a row created after its unchanged execution range is accepted only with a contiguous, matching predecessor chain to the original row. Every producer must have a current attempt view; missing or ambiguous history fails closed, and artifacts never identify the selected execution. A successful real rerun selects its own attempt and requires its exact artifacts. A full rerun creates a new manifest generation. A failed-only rerun may reuse a selected successful producer only when its job, receipt, checkout, PR head, workflow ref/SHA, generation, and dependency context all match; an older successful receipt cannot mask a newer failed, cancelled, skipped, missing, or mismatched execution.

Flutter CI runs the checked-out `test/**/*_test.dart` inventory as six deterministic
largest-first shards. `tool/ci/flutter_test_timings.json` is scheduling data only: it
was measured from Actions run 48239527576 (API head
`fa00a76703a5edc3f0e12bcb7094628e39b92f76`, checkout merge ref
`6692075c807e768860522697eab550cb65958fe3`) and must never decide test membership.
New files use the median positive loading-plus-active weight; removed historical files
are ignored. To refresh, download the `flutter-ci-events-<run>-<attempt>-*` artifacts for one run and attempt from a successful
pinned-SDK run with `gh run download`. Read them as text with `parse_events` from
`tool/ci/summarize_flutter_tests.py` (never execute artifact content). Require successful
`done`, all expected files, and no duplicate paths across shards. For each file in
`report["files"]`, keep only `path`, `loading_ms`, and `active_ms`; sort by `path`.
Set `source_run`, `source_head_sha` (Actions API), and `source_checkout_sha` (checkout
step) in the version-1 JSON. Compare unsharded and six-shard runs at the same revision
before reporting wall time, queue/setup time, and runner-minutes.

Each shard retains raw machine stdout, validates one complete `start`/`allSuites`/`done`
stream and matches its observed suite paths to its checked-out assignment. Compare
full visible test identities/results and skip reasons offline using the raw events.
A success receipt is emitted only after stream validation and the 20-second active-suite gate. The stable `Analyze / test` aggregate
requires successful policy, static, manifest, and matrix jobs plus exactly one receipt
for each of the six shard indices; missing, duplicate, malformed, or cross-run receipts
fail closed. Paths containing `?` are rejected because Flutter treats it as a test
name/line/column selector even when passed as a separate argv item.

In a fresh worktree, acquire the pinned Auto Flow Calibration bundle with
`python3 scripts/fetch_auto_flow_cal_plugin.py` before running plugin tests. Its
validation suite runs offline:

```bash
python3 tool/ci/flutter_test_shards_test.py
python3 tool/ci/summarize_flutter_tests_test.py
python3 tool/ci/fetch_auto_flow_cal_plugin_test.py
actionlint .github/workflows/pr-checks.yml
python3 tool/ci/flutter_test_shards.py manifest \
  --timings tool/ci/flutter_test_timings.json --source-sha "$(git rev-parse HEAD)" \
  --output build/test-results/flutter-manifest.json
python3 tool/ci/flutter_test_shards.py run \
  --manifest build/test-results/flutter-manifest.json \
  --events build/test-results/flutter-events-0.json --shard 0 -- \
  flutter test --no-pub --machine --concurrency=4
python3 tool/ci/flutter_test_shards.py verify \
  --manifest build/test-results/flutter-manifest.json \
  --events build/test-results/flutter-events-0.json --shard 0
```

```bash
flutter test                              # All tests
flutter test test/path/to_test.dart       # Specific file
flutter test --name "test pattern"        # Specific test
flutter analyze                           # Static analysis (required before commit)
```

## Stalled Test Runs

`flutter test` can stall with no output, no failure line and no error. Do not judge liveness by the log:
output redirected to a file is buffered, so a healthy run can look frozen for minutes. Check for a live
worker and for disk headroom instead.

```bash
ps -Ao pid,etime,%cpu,command | grep flutter_tester   # empty => no worker ever started
df -h /System/Volumes/Data                            # full volume => the worker cannot write
```

| Signature | Cause | Action |
|-----------|-------|--------|
| No `flutter_tester` child, tool at `0.0%` CPU | Blocked before the first test, almost always on writes | Check free space; a full data volume reproduces this exactly (observed at 405 MiB free of 460 GiB) and hangs every worktree identically |
| `ENOSPC` while writing `output.dill` | The compile step wrote nothing, so the tool waits for a result that never arrives | Free space and rerun; nothing about the code is wrong |
| `flutter_tester` processes with `PPID 1` | Workers leaked from earlier killed runs; they stay resident for days | Kill them before diagnosing a new stall |

Run long suites detached with an exit-status file instead of inside a command timeout, so a stall is
visible rather than reported as a timeout:

```bash
( flutter test > /tmp/flutter-test.log 2>&1; echo $? > /tmp/flutter-test.exit ) &
```

## Test Tiers

| Tier | What | Mock boundary |
|------|------|---------------|
| **Unit** | Single controller, model, DAO, handler | Direct collaborators mocked |
| **Integration** | Multi-component flows (e.g., scan → connect → measure) | Only hardware/transport edge mocked |
| **End-to-end** | API surface, WebSocket streams, full-stack through running app | App in simulate mode (MockDe1, MockScale) |

All Dart tests (unit + integration) live in `test/` and run via `flutter test`. End-to-end regression recipes live under `.agents/skills/decent-app/scenarios/` — run them via `scripts/sb-dev.sh` + `curl` / `websocat`.

## Test Helpers (`test/helpers/`)

- **`FakeBleTransport`:** `queueOnConnectResponses()` also queues `MMRItem.calFlowEst` (raw `1000` = `1.0`; override via `calFlowEst:`). Without it, every `onConnect()` pays the full MMR timeout (~12.6s: 3 x 4s + 2 x 300ms) because `UnifiedDe1.onConnect()` reads flow calibration last. `emitNotification(Endpoint, bytes)` pushes a characteristic notification through the registered subscriber (e.g. `Endpoint.shotSample`), keeping notification/input boundary tests out of private internals.
- **`MockDeviceDiscoveryService`:** Controllable discovery for widget tests. Add/remove specific devices at specific times via `addDevice()`, `removeDevice()`, `clear()`.
- **`TestScale`:** See
  [`device-notes/simulators.md`](device-notes/simulators.md#test-behavior).
- **`MockSettingsService`:** In-memory `SettingsService`. Sets `telemetryPromptShown` and `telemetryConsentDialogShown` to `true` to skip dialogs.

## Widget Test Patterns

### fake_async
`fakeAsync` does not cooperate with rxdart `BehaviorSubject` seed delivery (the `StartWithStreamTransformer` seed event never reaches the fake zone's microtask queue). Prefer a plain `Stream.multi` replay (e.g. `Stream.multi((c) { c.add(value); c.close(); })`) for test doubles whose connection state must be visible under `fakeAsync`.

Standard stream subscription `cancel()` futures also never complete under `fakeAsync` (plain `StreamController`, broadcast, single-sub, and rxdart alike). If a test double's `cancel()` hangs, fix the test double or its stream implementation — do not weaken production to accommodate it. `test/helpers/completing_cancel_stream.dart` exposes any controller-backed stream through a subscription whose `cancel()` completes immediately while delegating event delivery; Acaia and DecentScale tests use it for their connection-state streams. Production code should keep `await subscription.cancel()` unless the lifecycle semantics explicitly do not require cancellation completion (then `unawaited` is fine, but that is a production decision, not a fake-time workaround).

### fakeAsync + wall clock
`fakeAsync` virtualizes timers but code that reads `DateTime.now()` still sees real time. When watchdog/throttle logic combines timers and wall-clock comparisons, make both controllable: inject `DateTime Function() now` at the device boundary, defaulting to `clock.now` (`package:clock` is fake_async-aware, and identical to `DateTime.now` outside a fake zone). Then `fakeAsync` tests get deterministic liveness/watchdog coverage with production durations, no manual clock bookkeeping.

### New explicit waits: diff-aware CI check

`Analyze / test` rejects added/edited `Future.delayed` (including generic and
multiline calls) and `sleep` expressions in Dart files under `test/`. Explicit
`Duration.zero` yields are allowed. Unchanged legacy waits stay out of scope,
including across detected renames; a newly copied test file is new code.
Generic arguments are scanned with balanced delimiters, including nested,
record and function types. Comparison uses comment-free Dart tokens:
comment/whitespace edits preserve legacy calls only when Dart tokens stay
unchanged. Operator boundaries matter: `a++ + b` and `a + ++b` differ.
Duration, callback, type-argument or call-structure edits are checked. String
literals are retained in comparisons, and diagnostics use original source lines.

Run locally against the PR target (includes tracked edits and untracked tests):

```bash
python3 tool/ci/check_test_time.py origin/main
```

CI supplies both base and exact head SHAs; it reads committed head content and
compares from their merge base. Git/input errors fail rather than reporting an
empty comparison. The guard's regression tests run with Python tools tests.

Prefer `fakeAsync`/`time.elapse`, widget pumping, or an explicit completion event.
An unavoidable real boundary needs a human-reviewed exception on the call's
starting line or the immediately preceding line:

```dart
// real-time-test: real socket timeout runs outside the fake-time isolate
await Future<void>.delayed(socketDeadline);
```

The reason marker is not approval; reviewers must confirm the boundary cannot
be verified with synthetic time and that the wait is bounded. No file-wide
opt-out exists. This is a spelling-based check, not Dart zone/alias analysis:
intentional delayed futures inside `fakeAsync` also need a reason marker.

**Reviewer check:** adding an enum/list/table value can create new tests through
an unchanged body. Inspect all newly instantiated cases for inherited waits,
wall-clock reads, aliases and helper calls; a green syntax check does not prove
synthetic timing. `Timer`, `Stopwatch`, and `DateTime.now` are not banned by this
check. Keep production durations under virtual time when timing is the subject.

### Hardware settle delays
See [`device-notes/simulators.md`](device-notes/simulators.md#test-behavior).

### Backoff semantics vs post-backoff behavior
Distinguish: (1) tests proving the duration/backoff policy itself — use `fakeAsync` and keep production durations virtually; and (2) tests proving behavior that occurs *after* a delay (e.g. `ConnectionManager` scale reacquisition) — inject a zero/small base delay (`scaleReconnectBaseDelay`, `machineReconnectBaseDelay` are `@visibleForTesting` seams) and synchronize on the resulting event. Do not spend real seconds merely to reach the state being asserted.

### Expensive setup inside parameterized tests
A loop that re-constructs and fully initializes a simulated hardware device per case multiplies protocol settle time by the number of cases. When the subject is parsing/encoding rather than connection init, use a cheap deterministic initialized fixture (`Duration.zero` settles). Do not shrink the test matrix because its setup was accidentally expensive.

### UnifiedDe1 connect fixtures
A silent DE1 transport that intentionally causes the MMR timeout is appropriate only when timeout/retry behavior is the subject. Unrelated parser, state, notification, or error-surfacing tests should provide complete connect responses — normally `FakeBleTransport.queueOnConnectResponses()` — then emit input through `emitNotification()`/`queueRead()`.

### Suite wall span vs active test time
Under concurrent `flutter test` runs, a suite's wall span (first test start to last test end) is not equivalent to its CPU/active cost — an isolate can sit idle waiting on the scheduler while another suite runs. When identifying optimization candidates use the cumulative sum of individual test durations (the `duration_ms` field in `--machine` events), not the suite wall span. Inspect the individual tests in a file before assuming a long suite span means expensive tests.

### Mock simulator tick cadence
See [`device-notes/simulators.md`](device-notes/simulators.md#test-behavior).

### Stream Propagation
Add devices to mock service *before* building widgets, then `await tester.pump()` to flush microtasks before `pumpWidget()`.

### ShadApp Wrapping
Use `ShadApp(home: Scaffold(body: child))` — `Scaffold` provides `Material` ancestor for `ListTile`/`Checkbox`.

### Animations
Use `pump()` not `pumpAndSettle()` when tree has `CircularProgressIndicator` or ongoing animations.

### StreamBuilder Patterns
- Check both `hasData` AND `data != null` for nullable streams (e.g., `De1Interface?`)
- Use explicit type parameters: `StreamBuilder<De1Interface?>`
- Lifecycle-aware widgets: implement `WidgetsBindingObserver`, set stream to `null` when backgrounded

## Simulated Devices

See [`device-notes/simulators.md`](device-notes/simulators.md). For end-to-end
API smoke tests, `scripts/sb-dev.sh start` defaults to simulated devices.

## Pre-Commit Checklist

1. Run relevant tests + `flutter analyze`. Fix immediately if anything fails.
2. Run full `flutter test` before committing and before claiming done.
3. Evidence before assertions — show test output, not just "tests pass."

## Verification Tiers (non-code changes)

- **Analyze only** — `flutter analyze`. Minimum for any change.
- **Run app** — run with `simulate=1` so user can visually verify. For GUI/UX changes.
- **End-to-end smoke test** — use `scripts/sb-dev.sh` + `curl` / `websocat` to exercise affected endpoints.
- **Custom check** — user specifies (e.g., real hardware test, WebSocket stream check).

## Keeping Notes Fresh

Add widget test gotchas, mock helper changes, and test infrastructure patterns. Prune when test APIs change.

## Plugin transport tests (`test/plugins/plugin_manager_transport*_test.dart`)

QuickJS can report an async helper's synchronous fast-path rejection as unhandled
before its caller attaches an await handler. Verify asynchronous plugin error
paths in the native runtime as well as Node, including intermediate promises.

Notification widget checks should preserve an existing persistent snackbar and
its action, isolate unrelated plugin notices, and exercise small viewports.
Use a URL-launcher platform fake to assert external-browser mode; lifecycle
callbacks alone do not verify iOS launch behavior. Post-consent proxy checks must
distinguish completed logins, unfinished credential writes, and generation
changes during reads. A credential reread failure must leave an upstream 401 intact.

`PluginManager` accepts optional `connectWebSocket` / `connectSocket` /
`connectSecureSocket` connectors (defaulting to `WebSocket.connect` /
`Socket.connect` / `SecureSocket.connect`) forwarded to
`PluginTransportService`. Tests use them for:

- **Backpressure accounting:** `_BlockingWebSocket` never completes
  `addStream`, so the test deterministically exercises the outbound byte
  limit without depending on kernel socket-buffer sizes.
- **TLS/WSS positive paths:** platform trust validation cannot be exercised
  offline. Verified empirically that dart:io on this platform ignores
  user-supplied trust anchors: `SecureSocket.connect(context:
  SecurityContext()..setTrustedCertificates(ca))` and
  `WebSocket.connect(customClient: HttpClient(context: ...))` both fail with
  CERTIFICATE_VERIFY_FAILED for a CA-signed local server cert. The rejection
  tests prove the default connectors validate against the platform store; the
  positive tests inject connectors that accept the local self-signed
  certificate (`onBadCertificate` / `badCertificateCallback`) and still run a
  real TLS / TLS-wrapped-WebSocket round trip.
