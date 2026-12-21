# Yield settling and shot-list polling investigation (#1458)

Investigation only. Production code, stopping decisions, thresholds, safety logic, adaptive/learning contracts, REST/WS contracts and storage schemas are unchanged. The committed material is two runnable test/investigation files plus this note; reverting them removes everything. All evidence below is synthetic/virtual: it is not a field incidence estimate, an Android measurement, or a recommendation to change stop or settle behavior.

## 1. Virtual replay of `ShotSequencer` settling

`test/controllers/yield_settling_replay_test.dart` drives the production `ShotSequencer` in `fakeAsync` through `TestDe1` machine snapshots and a `ScaleController` boundary emitting `WeightSnapshot` at virtual timestamps. It injects at the post-estimator scale boundary, so the scale estimator path is not exercised. Fixtures are synthetic: 50.0 g target, stop decision at 2000 ms, stop sample at 50.2 g; the cadences below are test schedules, not measured device frequencies. The harness also counts delivered fixture scale notifications and the scale samples actually attached to machine snapshots on the production `rawData` stream; these are harness/stream observations, not a copy of the production settle counter.

Observed virtual outcomes:

- **Settle count granularity.** The counter advances only on machine snapshots while in `stopping`, reusing the latest scale sample within the 2 s freshness window. Scale notifications alone do not advance it. With the same 100 ms machine cadence, 100 ms versus 700 ms scale delivery both lock at stop+1400 ms (finish 3400 ms) with 50.2 g; delivered scale samples in that stopping window are 10 versus 2.
- **Threshold-crossing reset.** A 0.45 g/s sample observed at stop+1000 ms resets the count: no-reset locks at stop+1000 ms (finish 3000 ms), reset locks at stop+2000 ms (finish 4000 ms), both 50.2 g and one `stop/targetWeight` decision plus one `MachineState.idle` command.
- **Machine cadence sweep on the same reset scale stream.** Finishes from the 2000 ms stop: 100 ms -> 4000 ms normal; 250 ms -> 5500 ms normal; 300 ms -> 5000 ms normal (the 0.45 g/s sample falls between frames and is skipped); 400 ms -> 6000 ms normal; 500 ms -> 6500 ms via `finalize/stoppingBackstop`. All have yield 50.2 g.
- **Bounded fallback and the 16-vs-6 fixture.** A paired fixture uses one synthetic scale source and one fixed 100 ms pre-stop machine schedule for both cadences: a 0.45 g/s reset sample at stop+950 ms (2950 ms), then 16 low-flow samples at stop+1100..4100 ms (3100-6100 ms) every 200 ms. With 500 ms stopping frames the stop is at 2000 ms, the first stopping frame is at 2500 ms, all 16 low-flow samples are delivered after the reset and before the backstop, and the `rawData` stream shows 8 stopping-frame scale observations before the backstop (two resetting picks and six distinct low-flow picks). `finalize/stoppingBackstop` fires at 6500 ms -- exactly 4000 ms after the first stopping frame, not after the stop decision. Decisions are `['stop/targetWeight', 'finalize/stoppingBackstop']`, commands are `[MachineState.idle]`, yield is 50.2 g; 9 machine frames are delivered between stop and finish. The adjacent 100 ms control settles normally at 4000 ms with no finalize decision, 5 low-flow deliveries before finish, and 10 low-flow `rawData` observations over 5 distinct samples, with the same yield and stop decisions/command. This fixture is a structural representation, not a copy of, or frequency claim about, the exact issue trace.
- **Bounded fallback boundary.** A silent machine after the stop frame never arms the backstop (still `stopping` past 10 s); a first stopping frame delayed to 5000 ms moves the backstop to 9000 ms (still +4000 ms).
- **Disturbances.** A late drip observed before the last frame times out at 6500 ms with yield 50.6 g; a 50.9 g drip arriving after the last frame is not used, giving timeout yield 50.2 g while the last delivered scale weight is 50.9 g. Cup removal locks on the first stopping frame that sees it (2500 ms for both 100 ms and 500 ms cadences) at the pre-removal 50.2 g with no finalize. An upward touch spike on the same input scale stream (reset at stop+950 ms, spike at stop+1050 ms, same fixed pre-stop schedule) locks at stop+1100 ms (3100 ms) with pre-spike 50.2 g when 100 ms frames observe it, and is skipped by 500 ms frames, which time out at 6500 ms with 50.2 g. Alternating sub-guard flow (0.15/0.45 g/s) resets repeatedly into the 6100 ms backstop with 50.2 g. With 300 ms frames, continuous low flow locks at 5000 ms; a gap leaving the latest sample stale one frame delays lock to 5300 ms without resetting the count; missing samples beyond the freshness window time out at 6300 ms with 50.2 g. Duplicate stopping samples and machine idle/`pouringDone` reports during stopping leave outcome fields unchanged.
- **Virtual arrival stall (dispatch-delay model).** A separate paired test feeds identical source scale samples and a fixed 250 ms machine schedule, with the delayed case delivering two queued notifications (reset at stop+1650 ms and the next low sample at stop+1800 ms) as a burst at stop+1810 ms. This models delayed notification dispatch, not a fake async-blocking timer: machine frames and the backstop timer remain unblocked. Delivered snapshots keep their source `WeightSnapshot.timestamp` values and chronological order; only delivery time moves. In normal delivery the reset at 3650 ms reaches the 3750 ms frame and the run ends via `finalize/stoppingBackstop` at 6250 ms. With the delayed burst the 3750 ms frame still sees the prior low sample and the burst's later sample supersedes the reset before the next frame, so the run settles normally at 4500 ms. Both runs stop at 2000 ms with one `stop/targetWeight` decision and one `MachineState.idle` command, yield 50.2 g, and identical source timestamps; only settle provenance and finish time differ. The model is conditional and kept separate from the real benchmark.
- **Stop commands versus final yield.** All target-weight scenarios issue exactly one stop decision and one idle command; only timeout adds a finalize decision, and no stop command is added during stopping or backstop. Machine-ended-before-target stops via `stop/machineEnded` with no idle command (36.0 g yield in that fixture). These fixtures show finalization/yield timing variation, not a demonstrated incorrect yield.

Whether the 10-frame criterion or the 4 s-from-first-stopping-frame bound is the intended product rule remains a maintainer decision; this investigation does not settle that question.

## 2. Shot-list polling benchmark

`test/webserver/shot_list_polling_benchmark_test.dart` uses the real `ShotsHandler` and `DriftStorageService` against a file-backed scratch SQLite database (`NativeDatabase.createInBackground`), a real loopback HTTP server, the production `toJsonWithoutMeasurements` + `jsonOkConditional` serializer, and the real `ScaleHandler` WebSocket over loopback with a real `ScaleController` and `TestScale`. The fixture seeds 240 deterministic synthetic shots with 120 measurement samples and realistic workflow/annotation metadata per shot (`13,225,984` bytes on disk in the representative recorded run); routes return 20/100 items newest-first with no `measurements` key, and the recorded ETag is honored with an empty 304 response.

### Measurement boundaries and limits

- Same-process, desktop Flutter test VM measurements over ephemeral `127.0.0.1`; no Android device, skin process, BLE transport, CI wall-clock gate, or field incidence. Loopback client and server share the main isolate.
- Isolated stage spans call the actual DAO, `ShotMapper.fromRows`, count, projection, `jsonEncode` and `jsonOkConditional` on matched limits. They are direct stage measurements, not instrumentation inside one live route request: the live handler performs query, mapping, count, projection and encoding synchronously/sequentially without exposing per-stage boundaries.
- Scale input is a synthetic `ScaleSnapshot` emitted into `TestScale.currentSnapshot` (post-device/transport; not a BLE capture), driven by a separate producer isolate. Producer source timestamps use the producer isolate's `DateTime.now().toUtc()`; main input, `ScaleController.weightSnapshot` listener, WebSocket client arrival and the 5 ms event-loop probe use main-isolate wall-clock timestamps. All timestamps share the same process system clock, not a device clock or BLE timestamp.
- WebSocket payloads serialize display `weightFlow` only; `controlWeightFlow` is present on the controller notification but is not serialized (`flowSample` shows display `1.2014` vs control `1.2236` g/s for `no_request` run 0, and `wsPayloadHasControlWeightFlow: false`). The replay in section 1 evaluates control flow at the controller boundary, so display-flow WebSocket observations must not be treated as the control-flow input the sequencer evaluates.
- Ends are grouped by whether a poll request interval overlapped the source-to-observation interval. Groups are not quantile subtractions, and all raw samples remain in the benchmark output. This overlap subgroup is post-hoc and subject to selection bias: an observation with a longer source-to-observation latency has more opportunity to overlap a poll interval, so overlap and no-overlap groups are not randomized assignments. The primary comparison is therefore each case's full rotated/assigned run distribution together with the direct isolated stage/HTTP spans and deliberate stall controls; overlap groups are descriptive only.
- Every polling case asserts at least one successful (HTTP 200) poll request and zero poll errors, failing with marker `SHOT_LIST_POLLING_BENCHMARK_CONTROL` otherwise; the deliberate stall runs are labelled `deliberate_stall_positive_control` in both the run case names (`stall_*`) and the recorded stall start/end window. The deliberate stall is a 250 ms synchronous main-isolate busy block used as a positive control, not product behavior; the harness verifies that the event-loop probe observes it.

### Isolated stages and real HTTP route delivery

The numbers in this and the following tables are from a representative macOS desktop run recorded during the investigation (raw log kept private in `.lane`), not from a candidate final run and not a wall-clock gate. Nine recorded samples per case after warmup (ms: median / p90 / max):

| Case | Query | Map/decode | Count | Projection | `jsonEncode` | `jsonOkConditional` |
|---|---|---|---|---|---|---|
| limit 20 (2,400 decoded measurements; 34,873-byte payload) | 2.168 / 2.575 / 2.575 | 8.866 / 9.892 / 9.892 | 0.459 / 0.537 / 0.537 | 0.391 / 0.516 / 0.516 | 0.213 / 0.251 / 0.251 | 0.821 / 0.950 / 0.950 |
| limit 100 (12,000 decoded measurements; 174,182-byte payload) | 5.435 / 11.031 / 11.031 | 47.334 / 58.161 / 58.161 | 0.488 / 0.721 / 0.721 | 1.837 / 2.982 / 2.982 | 0.883 / 0.950 / 0.950 | 3.242 / 3.998 / 3.998 |

| Route | median / p90 / max (ms) |
|---|---|
| `GET /api/v1/shots/latest` (cheap control) | 1.580 / 2.004 / 2.004 |
| `GET /api/v1/shots?limit=20` | 12.784 / 13.655 / 13.655 |
| `GET /api/v1/shots?limit=100` | 63.639 / 80.553 / 80.553 |
| `GET /api/v1/shots?limit=100` with `If-None-Match` (304, 0-byte body) | 57.347 / 71.937 / 71.937 |

In this synthetic dataset, decoding/materialization dominates the matched stages (`47.334` ms median for limit 100 versus `5.435` ms query and `3.242` ms conditional serialization), and the 304 path still pays nearly full cost because `jsonOkConditional` encodes and hashes before comparing the header. This is an observation about the measured synthetic sizes, not a field frequency or a predetermined bottleneck claim.

### Interplay with synthetic scale delivery and polling

Three alternating/interleaved runs per case, 60 producer samples per run at 25 ms intervals, one in-flight poll attempt per 150 ms (ms: median / p90 / max; end-to-end is producer source to WebSocket observation):

| Case | End-to-end | Overlapping-poll end-to-end | No-poll-overlap end-to-end | Poll request | Per-run event-loop max interval |
|---|---|---|---|---|---|
| `no_request` | 0.326 / 0.567 / 1.557 (n=180) | n=0 | 0.326 / 0.567 / 1.557 (n=180) | n=0 | 7.809 / 8.137 / 8.137 (n=3) |
| `cheap_latest` | 0.352 / 0.541 / 1.946 (n=180) | 0.723 / 1.025 / 1.025 (n=3) | 0.350 / 0.504 / 1.946 (n=177) | 1.849 / 2.679 / 3.948 (n=27) | 7.714 / 7.718 / 7.718 |
| `limit20` | 0.334 / 0.552 / 5.257 (n=180) | 1.102 / 1.326 / 1.326 (n=9) | 0.331 / 0.493 / 5.257 (n=171) | 13.681 / 17.584 / 21.358 (n=27) | 14.297 / 14.636 / 14.636 |
| `limit100` | 0.414 / 34.747 / 68.095 (n=180) | 17.720 / 42.226 / 68.095 (n=71) | 0.320 / 0.498 / 0.766 (n=109) | 61.379 / 78.105 / 99.863 (n=27) | 59.433 / 82.135 / 82.135 |
| `stall_no_request` (deliberate 250 ms) | 0.335 / 77.822 / 228.356 (n=180) | n=0 | 0.335 / 77.822 / 228.356 (n=180) | n=0 | 252.207 / 254.357 / 254.357 |
| `stall_limit100` (deliberate 250 ms) | 0.388 / 101.552 / 251.339 (n=180) | 34.982 / 201.083 / 251.339 (n=79) | 0.309 / 0.388 / 0.680 (n=101) | 61.342 / 69.324 / 85.050 (n=21) | 252.290 / 252.524 / 252.524 |

The `limit100` run shows the largest no-request/control difference: when polling overlaps an event, source-to-WebSocket observation has median 17.720 ms and p90 42.226 ms versus median 0.320 ms and p90 0.498 ms for events with no poll overlap; dispatch tail (producer send to main receive) and per-run event-loop interval both rise to tens of milliseconds while controller-notification latency remains mostly sub-ms. The cheap control and limit 20 remain close to the no-request baseline in this desktop fixture; their small overlap samples should not be read as a field distribution, and the overlap subgroup is selection-biased as noted above. The deliberate stall positive control confirms the harness observes a known main-isolate block: 9-10 producer samples sent during the 250 ms stall per run were queued and delivered after it, with per-run event-loop max intervals around 252 ms; in `stall_limit100`, 79 events overlapped a poll and had a 34.982 ms median / 201.083 ms p90 tail. The timing evidence is consistent with synchronous list-route materialization/serialization work delaying main-isolate scale dispatch and WebSocket observation in this harness; it does not establish an Android main-isolate, BLE, or field-settle causal chain, and it does not show that settling outcome changes in production replays.

## Reproduction

Deterministic default focused tests (no wall-clock performance assertions):

```bash
flutter test --no-pub --reporter expanded test/controllers/yield_settling_replay_test.dart
flutter test --no-pub --reporter expanded test/webserver/shot_list_polling_benchmark_test.dart
```

Opt-in wall-clock benchmark (prints raw per-sample JSON; default settings are 240 shots x 120 measurements, 9 stage/HTTP samples, 3 alternating runs per case):

```bash
flutter test --no-pub --reporter expanded \
  --dart-define=SHOT_LIST_POLLING_BENCHMARK=1 \
  test/webserver/shot_list_polling_benchmark_test.dart
```

Optional tuning defines: `SHOT_LIST_POLLING_SEED_SHOTS`, `SHOT_LIST_POLLING_MEASUREMENTS`, `SHOT_LIST_POLLING_STAGE_SAMPLES`, `SHOT_LIST_POLLING_INTERPLAY_RUNS`, `SHOT_LIST_POLLING_STREAM_MS`, `SHOT_LIST_POLLING_PRODUCER_INTERVAL_MS`, `SHOT_LIST_POLLING_POLL_INTERVAL_MS`, `SHOT_LIST_POLLING_STALL_MS`.

Replay counterexample and adjacent control (expected non-zero with marker `YIELD_SETTLING_REPLAY_COUNTEREXAMPLE` for the slow-cadence target, while the adjacent fast-cadence control passes under the same define):

```bash
flutter test --no-pub --reporter expanded \
  --dart-define=YIELD_SETTLING_REPLAY_FAULT=fast_machine_cadence \
  test/controllers/yield_settling_replay_test.dart \
  --plain-name "slow machine cadence ends via bounded stoppingBackstop after six qualifying frames"
flutter test --no-pub --reporter expanded \
  --dart-define=YIELD_SETTLING_REPLAY_FAULT=fast_machine_cadence \
  test/controllers/yield_settling_replay_test.dart \
  --plain-name "adjacent valid control: fast machine cadence settles normally under the counterexample setting"
```

Measurement-harness fault positive control (non-flaky pairing check; expected to exit non-zero with marker `SHOT_LIST_POLLING_BENCHMARK_FAULT`, while the adjacent default run passes):

```bash
flutter test --no-pub --reporter expanded \
  --dart-define=SHOT_LIST_POLLING_BENCHMARK=1 \
  --dart-define=SHOT_LIST_POLLING_BENCHMARK_FAULT=drop_ws_observation \
  test/webserver/shot_list_polling_benchmark_test.dart
```

## Conditional follow-up

Before any production change, the only follow-up supported by this synthetic evidence is an on-device/Android measurement of the same route timing during a shot window, with timestamps at raw scale input and route handling, to test whether the synthetic list-route main-loop overlap occurs on the target platform. No change to stop decisions, settle thresholds, safety or adaptive contracts is indicated; stop command behavior remains separate from final yield.
