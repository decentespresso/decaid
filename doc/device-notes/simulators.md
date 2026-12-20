# Simulated Device Notes

## Modes

Simulated devices are selected with `--dart-define=simulate=<value>` or from
the settings UI:

| Value | Devices |
|-------|---------|
| `1` | `MockDe1`, `MockScale`, `MockBengle`, `MockSensor` |
| `machine` | `MockDe1` |
| `scale` | `MockScale` |
| `bengle` | `MockBengle` |
| `sensor` | `MockSensor` |
| `replay` | `MockReplayDe1` |

Values can be comma-separated. Prefer explicit values in tests and CI because
`simulate=1` exposes both `MockDe1` and `MockBengle`, leaving selection to
`ConnectionManager` policy.

## Opt-in piston purge fixture (simulation only)

`MockBengle` exposes the piston purge public contract only when the existing
Dart define `simulatePistonPurge=true` is supplied at compile time (for example
alongside the normal `simulate=bengle` selection). There is no separate script
or entrypoint, and the define never enables real hardware or changes a real
Bengle session. Without the define, `MockBengle` keeps its existing behavior and
capabilities; `MockDe1` and the replay simulator always reject typed
`pistonPurge` without mutation.

The fixture simulates status and enum transitions, not physical efficacy. It
starts held (`idle` / `pumpPurgeNeeded`, `pumpPurgeRequired: true`, cause 1
transport, lastResult 0), reports the running stages in order from
`purgeCheck` through `purgeDone`, holds the requirement through Done/pending
park, then clears to idle with `lastResult` Done. A voluntary start after a
clear is allowed; `PUT /api/v1/machine/state/idle` cancels a run, leaves the
previous requirement unchanged and reports `lastResult` Stopped (3). A
simulate-disconnect while held preserves the hold and a same-object reconnect
reuses the fixture without automatic start, replay or stacked listeners;
real Decaid controllers and handlers still govern all API behavior.

## Replay simulator

`MockReplayDe1` replays recorded shots at 10 Hz. It selects a bundled recording
by normalized profile title, falling back to a generic shot. It implements
`BengleInterface`, so the connection manager exposes its integrated weight
through `BengleVirtualScale`; there is no separate scale device.

Replay is opt-in and is not included by `simulate=1`. Debug routes list, force,
and clear a recording:

- `GET /api/v1/debug/replay/shots`
- `POST /api/v1/debug/replay/shot/{id}`
- `DELETE /api/v1/debug/replay/shot`

`skipStep` seeks to the next recorded frame. Without a positive target, the
shot ends at the recording's original endpoint.

## Profile matching and corpus generation

`SimulatedShotLibrary.forProfileTitle` matches the complete normalized title,
then an unambiguous final path segment. Full-title matches always win.

`test/tools/generate_simulation_assets_test.dart`, run with
`REGEN_SIM_ASSETS=1`, converts `tool/simulation_sources/**/*.shot` into
`assets/simulations/`:

- Resample to 10 Hz.
- Rebuild `profileFrame` from `espresso_state_change`.
- Extend recordings with a steady-state tail for stop-at-weight.
- Add a placeholder profile step so `ShotRecord.fromJson` round-trips.

Rebuild with:

```sh
REGEN_SIM_ASSETS=1 flutter test test/tools/generate_simulation_assets_test.dart
```

## Test behavior

Use `TestScale` instead of `MockScale` in widget tests because `MockScale` owns
a periodic timer that conflicts with `pumpAndSettle()`.

Hardware settle delays belong at the device implementation boundary as
injectable immutable durations. Production keeps hardware-safe defaults;
tests that only need initialization inject zero durations.

Mock machines advance a fixed 100 ms of model time per tick. For tests of
tick-based machine flow/pressure trajectories, shorten the injectable
`simulationTickInterval` and scale wall waits by the same factor. Do not change
the model time-step or scale waits alone. Tests of real elapsed-time behavior
(for example, a timeout measured with a Stopwatch) keep real durations.

Weight synthesis (`SimulatedShotWeightModel.ingest`) and Bengle probe heating
integrate snapshot timestamp deltas, not tick counts. Keep production durations
and tick cadence for these tests and virtualize time with
[`FakeTime`](../../test/helpers/fake_time.dart). Create and connect timer-owning
devices inside `time.run(...)`, then advance with `await time.elapse(...)`.
Disconnect and dispose normally, cancel subscriptions, and assert
`time.pendingTimers` is empty in teardown. See the
[Bengle probe tests](../../test/models/device/impl/bengle/mock_bengle_steam_probe_test.dart).

`FakeTime` virtualizes timers and `clock.now`; its 10 ms steps let root-zone async
work settle between advances. Use it for coarse simulation/timeout tests, not
sub-10 ms ordering assertions, and keep advancing time while awaiting a virtual
timeout.

## Simulated shot execution

`MockDe1` and `MockBengle` follow profile targets with simplified response
dynamics. Pressure steps model flow limiters, flow steps model pressure
limiters, and each shot samples bounded puck resistance. This is an
approximation, not firmware control-loop emulation. See
[`mock-shot-fidelity.md`](../plans/archive/mock-shot-simulator/mock-shot-fidelity.md).
