# Bookoo Mini v1.4.2 power-off and sleep-timer reset (issue #1015)

Status: implementation. Issue: <https://github.com/decentespresso/decaid/issues/1015>.

## Goal

Bookoo Mini hardware reports Themis Mini firmware v1.4.2, which adds two
commands on the existing command characteristic `0xFF12` (service `0x0FFE`):

- `0x15` immediate power off: frame `03 0A 15 00 00 1C`.
- `0x25` sleep-timer reset: frame `03 0A 25 00 00 2C`. It resets the scale's
  15-minute auto-shutdown timer; intended for third-party BLE integrations
  (the BOOKOO N app does not use it).

Desired behavior:

1. When the DE1 goes to sleep, write `0x15` to `0xFF12` **before** the GATT
   connection is torn down, so the Mini powers down immediately instead of
   staying lit until its battery drains.
2. While the DE1 is awake, send `0x25` periodically so the Mini does not
   auto-shutdown in the middle of a session (idle, heating, waiting).

## Constraints from the issue thread

The maintainer comment on #1015 (2026-10-21) is binding:

- Implement in the Bookoo Mini plugin driver (`examples/plugins/bookoo-mini.reaplugin`),
  not in core. The native `BookooScale` is not extended.
- If the driver API does not expose enough lifecycle information, improve the
  generic driver API/runtime — no Bookoo-specific path back into core.

## Design

The existing generic driver API turns out to be sufficient; no host change is
required:

- The disconnect cleanup handler of a BLE-backed driver is invoked with a
  context carrying `gatt` bound to a temporary cleanup authority
  (`plugin_ble_bridge.dart`). Writes through it run **before** the host tears
  the transport down, and are skipped by the host when the link is already
  lost (`plugin_ble_session.dart` `_retire`/`_checkAuthority`: cleanup allows
  `discoverServices`/`read`/`write` while retiring and not `_linkLost`). This
  is exactly the "write before disconnect" hook #1015 asks for; the Felicita
  Arc reference plugin uses the same mechanism for its power-off byte.
- Machine lifecycle reaches plugins through `stateUpdate`
  (`events.machine` permission). The payload's `state.state` carries
  `MachineState` names; `sleeping` is the sleep marker.

### Plugin changes (`plugin.js`, `manifest.json`)

1. `manifest.json`: add permission `events.machine`. Capabilities stay
   `battery`, `tare`, `timerControl`, `disconnectToSleep` — displayControl is
   mutually exclusive with disconnectToSleep, and "display off" for this
   device is now a real power-off plus the host's sleep-disconnect policy.
2. `disconnect(context)`: best-effort `0x15` power-off. Write
   `03 0A 15 00 00 1C` through `context.gatt` with a response (firmware
   1.4.2 fixed the 420b error for BLE power-off), bounded by ~2s, all errors
   swallowed, then `stop(active)`. On a dead/cached link the write throws (or
   the host skips cleanup), so this is a no-op.
3. `onEvent`: track `event.payload.state.state`. Non-`sleeping` marks the
   machine awake; `sleeping` stops the keep-awake chain. A change from awake
   to sleeping schedules a one-shot delayed power-off sweep (2s by default):
   every live connection writes `0x15` to its own scale and stays connected;
   when the host then disconnects, the cleanup write becomes a harmless
   repeat. If the DE1 never honors a sleep request, the scale stays awake and
   publishing (matches the state-manager contract that an unhonored sleep
   leaves scale power unchanged).
4. Keep-awake (`0x25`): a chained `setTimeout` (the plugin runtime bridges
   one-shot timers only) sends `0x25` on the active session while the machine
   is awake, a full interval after the last accepted command write (the
   scale's 15-minute countdown restarts on each command). Chained from
   readiness, then self-rearming.
5. Setting `keepAwakeIntervalSeconds` (number, default 300, min 30, `0`
   disables): 300s is one third of the scale's 15-minute timer, so a dropped
   reset still leaves two retries before auto-shutdown.

Known boundary: the DE1's 30-minute idle auto-sleep is machine policy. A
purely idle app with keep-awake enabled keeps both machines awake until the
DE1 auto-sleeps; a user-initiated sleep (host disconnects the scale) is
covered by the cleanup write. The plugin keeps the scale alive exactly as long
as the app keeps the machine awake.

### Tests

- `test/helpers/bookoo_packets.dart`: `bookooPowerOffFrame`,
  `bookooSleepTimerResetFrame` constants.
- `test/helpers/bookoo_plugin_fixture.dart`: `loadBookooPlugin` accepts
  settings (passed verbatim to `onLoad`; the plugin applies its own default).
- `test/plugins/bookoo_plugin_test.dart`:
  - teardown sleep-disconnect writes `0x15` before teardown and retires the
    binding; a link lost first records no write;
  - machine-sleep flow: `stateUpdate sleeping` → 2 s sweep writes `0x15` to the
    live session, keeps it connected (watchdog kept fed by link pulses through
    the grace window); wake (`idle`) re-arms the cadence at the floored
    interval; `sleepDisplay()` sends the acknowledged cleanup `0x15`;
  - connect during machine sleep: the sweep applies at readiness;
  - keep-awake: `0` disables all sleep-timer traffic; `5` clamps to the 30 s
    floor (17 quiet pulses, then the first cadence write, capped at two writes
    through the post-window); `60` (above floor) stays silent across 9 s of
    pulses; the cadence writes are acknowledged;
  - the publish test keeps `activeTimerCount == 1`: an unknown machine state
    arms only the silence watchdog.
  - the discovery suite is unchanged: a REST-command session with no machine
    event emits exactly the recorded native write sequence.
- `scripts/test_bookoo_readiness_rejection.mjs`: stub `host.events` so the
  plugin can bind; the readiness-rejection lifecycle passes with the new
  module structure.

### Docs

- `examples/plugins/bookoo-mini.reaplugin/README.md`: v1.4.2 commands,
  keep-awake setting, boundary notes.
- `doc/Plugins.md` Bookoo references: display sleep is a v1.4.2 `0x15`
  power-off at teardown plus a machine-sleep sweep.
- `doc/device-notes/scales.md`: Bookoo Mini section — 1.4.2 frames, 420b fix,
  15-minute auto-shutdown.

## Checks

1. New tests fail before implementation (test-first), pass after.
2. `powerOffWrites == [[3,10,0x15,0,0,0x1c]]`, `keepAwakeWrites == [[3,10,0x25,0,0,0x2c]]`
   byte-exact from the issue.
3. After sleep-disconnect: binding retired, no reconnect, no writes during
   `wakeDisplay()`.
4. Link-lost paths record no write (no throw through host cleanup).
5. No host-side timers left armed after disconnect (`activeTimerCount` 0).
6. `dart format` (pinned SDK), `flutter analyze`, full `flutter test`.

## Implementation notes (what differed from the plan)

- The generic driver API needed no change, as predicted: `disconnect(context)`
  with `context.gatt` is the write-before-teardown hook, and `events.machine`
  delivers `stateUpdate`. `machineState` is the only driver-side addition.
- Machine state starts **unknown** (`null`) until the plugin's first
  `stateUpdate`: an unknown machine gets neither the keep-awake cadence nor the
  sleep sweep, so the plugin's discovery/REST behavior is byte-identical to
  pre-plugin Bookoo behavior. A connect after the state is known applies it to
  the new session. A pre-`null` "assume asleep" default powered scales off on
  every test disconnect and contradicted the discovery suite's exact-write
  assertion; "assume awake" sent cadence traffic that test; unknown wins.
- The plugin's `onEvent` must be a property of the object returned by
  `load()` — `__dispatchToPlugin` calls `plugin.onEvent`; a handler captured in
  the `onLoad` closure is invisible to dispatch, and dispatch swallows handler
  throws (console-only), so a permission-gated event (events.machine) surfaces
  as a silent no-op.
- Host event dispatch is asynchronous: `broadcastEvent` → realm pump on a ~10 ms
  host `Timer.periodic`. Tests asserting a plugin reaction to a broadcast need
  ~100 ms of wall time, not just `pumpEventQueue()`.
- Plugin realm timers are real-time (one-shot `setTimeout` fires on wall-clock
  deadlines, same as the 2 s silence watchdog). Keep-awake tests therefore pace
  the link with real 600 ms pulses; the 30 s-floor test spans ~36 s wall time
  (17 quiet pulses + cadence window + post-window pulses capped at two writes)
  with a 90 s test timeout.
- The scale's sleep-timer countdown restarts on every accepted command write,
  so the cadence chains from readiness and re-arms after each write; the
  machine-sleep sweep replaces any armed cadence timer (one timer per session).

## Revision after first hardware test (Dec 21 2026)

Deployed on a Themis Ultra (`BOOKOO_SC_U`) at the reporter's request, the v1
behaviour — power off on `disconnectToSleep` teardown plus a machine-sleep
sweep — ignored the user's scale power mode: the plugin sees only machine
state, not `scalePowerMode`, so "Do nothing" (sweep), "Display Off" (host
maps `sleepDisplay` to `disconnect` for `disconnectToSleep` scales) and
"Disconnect" all ended in a hard `0x15`. The skin also drops the
display-sleep choice for `disconnectToSleep` scales, so the mode the user
wanted was unselectable once the plugin's scale connected.

The v2 mapping, per the maintainer's direction ("let's map sleepDisplay to
shutdown"): the driver declares `displayControl` instead of
`disconnectToSleep`; `sleepDisplay` writes acknowledged `0x15` and retires
the session (the firmware has no display-only sleep, and `0x15` drops the
radio — wake is the scale's power button, so `wakeDisplay` is a no-op);
`disconnect` is plain, with no `0x15`; and the machine-sleep sweep is gone —
powering off is now the host's display-sleep call, driven by the user's
power mode. The keep-awake cadence is unchanged. The modes then map:
"Do nothing" → scale's own timer governs; "Display Off" → `0x15` at machine
sleep; "Disconnect" → link closed, scale stays powered and BLE-wakeable.

Post-deploy note: the skin's "displayOff" picker option is gated by a
hardcoded device-name allowlist in streamline-js
(`src/settings/scale-device-details.js`: `scaleSupportsDisplayOff`), not by
scale capabilities — so it disappears for any scale named "BOOKOO…"
regardless of what the driver declares, and `displayedScalePowerMode` then
coerces a saved `displayOff` to `disconnect` on the next save. The
capability swap above is still what makes the host call `sleepDisplay` for
scales that can select the mode; exposing scale capabilities in
`/api/v1/devices` (host) and gating on them (skin) is the upstream fix.

Because the skin's coercion makes `disconnect` the mode a Bookoo user
actually gets, the mapping was widened: `disconnect` now writes `0x15`
through the host's cleanup GATT, so the disconnect power mode ends in a
power-off (as v1 did) rather than a 15-minute battery drain to the same
place. `sleepDisplay` keeps its direct `0x15`; `do nothing` stays silent.
The mode matrix is now: do nothing → scale's own timer; display off →
`0x15` via `sleepDisplay`; disconnect → `0x15` at teardown.

Final revision: the driver declares `disconnectToSleep` after all. Once
`disconnect` writes `0x15`, display-off and disconnect take the same
teardown path, so `displayControl`'s `sleepDisplay`/`wakeDisplay` handlers
describe a display-only sleep the firmware cannot do — `disconnectToSleep`
("deliberate sleep before disconnecting") is the honest capability, and it
adds host-side reconnect suppression while the machine sleeps
(`connection_manager.dart:461`), which suits a shutdown that drops the
radio. Picker visibility is a non-factor: the skin gates on a hardcoded
name list under either capability. Matrix: do nothing → scale's own
timer, no plugin frames; display off → host maps `sleepDisplay` to
disconnect → `0x15`; disconnect → `0x15` at teardown.
