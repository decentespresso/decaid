# Shared tare lifecycle and stop-at-weight recovery (#1260)

Status: draft. No production code has changed yet.

#1260 holds the accepted scope, defaults and acceptance checks. This plan covers
how to deliver them, what the recorded shots show, and what is still undecided.

## What the #1478 capture shows

The published capture (DE1, Acaia Lunar over BLE) was replayed through the real
`ScaleController` and `ShotSequencer`. It reproduces the recorded outcome.

1. **The #1478 re-tare crossed the flow boundary.** The scale read -0.6 g at
   about 720 ms into a 1,078 ms preheat. The 1 s retry holdoff placed the second tare
   about 70 ms before flow. `AcaiaScale.tare()` writes three times, 100 ms
   apart, so its later writes were due after flow began. The raw weight went
   from -1.5 g to 0 g at 95 ms into flow.
2. **The accepted defaults do not restore stop-at-weight for #1478.** The last
   stable pre-flow window reads -0.3 g, but the final pre-flow reading is
   -1.5 g. That is a 1.2 g displacement, so the baseline is no longer valid.
   The correct result under the spec is the non-strict fallback plus the new
   immediate fallback event.
3. **The 200 ms, two-sample stability rule can accept a moving scale.** The
   Lunar reports about every 224 ms, so two samples satisfy it. In #1478 it
   accepts a window falling at 1.3 g/s. The displacement check catches that case
   only because another sample arrived before flow.

## Design

`ScaleController` gains one primary-scale `TareLifecycle`. Drivers keep
`Scale.tare()` and report timing and evidence through optional interfaces.
Sequencers decide policy.

- `TareBaselineTracker` (pure): takes timestamped samples and a connection
  generation, and reports stable, displaced or unknown with the baseline value.
- `TareOperation`: one identified request with its submissions, deadline,
  retries and outcome. Closing it at the flow boundary stops further writes.
- Outcomes stay distinct: submitted, acknowledged, physically applied, observed
  zero, software baseline, failed. An observed zero never implies the command
  was applied.
- `ShotSequencer` receives corrected yield (`raw - baseline`). The raw scale API
  and diagnostics are unchanged.

### Stopping driver-internal repeats

`AcaiaScale` needs a way to stop its remaining writes. Proposed: an optional
`CancellableTareScale` interface with `cancelPendingTare()`, checked between
writes. Drivers that write once need no change.

## Stages

| Stage | Scope | Tests that must start passing |
|---|---|---|
| 1 | Tracker, operation, driver capabilities, Acaia repeat cancellation, plugin contract | No tare write crosses the flow boundary; unit tests for the tracker and evidence handling |
| 2 | Espresso preparation and software baseline | Stable zero is not tared; short bump sends no extra tare; dropped tares use the cup baseline, strict and non-strict |
| 3 | Late-tare recovery, `stopAtWeightActive`, fallback event, diagnostic readings | Preinfusion wobbles keep stop-at-weight; late tare keeps the full yield; #1478, #1421 and #1422 checks |
| 4 | Hot water | Existing hot-water suites plus shared-lifecycle coverage |

Stage 1 must not change shot behavior, except that Acaia repeats stop at the
flow boundary. Stage 3 changes the WebSocket contract and saved shots, so it
updates `websocket_v1.yml`, `Api.md` and `DeviceManagement.md` in the same PR.

## Acaia plugin

`decaid-acaia-plugin` 0.2.2 sends the same three writes, 100 ms apart
(`plugin.js`, `tare()`), so finding 1 applies to it too.

- **Host change first.** `PluginScale` has no way to tell a driver to stop a tare
  in progress, and plugins cannot declare a tare retry interval. Stage 1 should
  add both as optional contract members, so existing plugins keep working.
- **Plugin change second.** The plugin then stops its remaining writes when the
  host cancels, with a test beside `tare sends the command three times`.
- **Do not cut the plugin to one write now.** Hot water and the REST tare do not
  retry, so on current Decaid releases a dropped write would no longer be
  covered.
- **No plugin change** for baselines, software tare, recovery or the shot-state
  fields. The host owns those, and the plugin already publishes raw weight.

## Recommendations awaiting a maintainer decision

Asked in [#1260](https://github.com/decentespresso/decaid/issues/1260#issuecomment-8098978634).
The numbers come from one Lunar and need checking on other scales.

1. **Stability.** Require at least three samples over 400 ms, a slope of at most
   0.3 g/s and at most 0.5 g peak-to-peak. This changes the accepted 200 ms,
   two-sample default. It rejects every window during the #1478 preheat. With
   two samples 224 ms apart, a single 0.1 g flicker already looks like 0.45 g/s.
   Apply it only when accepting a software baseline or skipping a tare.
   Confirming a hardware zero keeps the +/-0.5 g check, because a short preheat
   may not leave 400 ms after the tare lands.
2. **#1478.** Keep the fallback and send the new event immediately. The scale was
   still moving when flow began, so the true zero is unknown. Do not widen the
   tolerance for large targets in 0.9.6.
3. **Cancellation.** Add the optional `cancelPendingTare()` and an equivalent
   optional plugin member. It stops only unsent writes. Sent writes stay
   outstanding for late-tare detection. If a driver does not support it, assume
   its repeats may still arrive after flow starts.

## Test harness

- `test/helpers/tare_replay.dart` replays captures, and simulates a load cell
  whose tares can be delayed, dropped or repeated.
- `test/controllers/tare_lifecycle_replay_test.dart` holds the current behavior,
  the safeguards every stage must keep, and the required behavior.
- Required-behavior tests are skipped with their stage number. Run them with
  `TARE_LIFECYCLE_PENDING=1`. Each stage removes its own skips.
- `TARE_REPLAY_DIR` adds local captures converted with
  `test/fixtures/tare_lifecycle/convert_capture.py`.

A replayed capture has fixed weights, so it cannot show how the scale would have
responded to different tares. Those cases use the simulated load cell, and
stages 1 to 4 still need the physical checks listed in #1260.

## Risk

L3: machine control and yield. Rollback is per stage. Physical tests send tare
commands and need operator authorization.
