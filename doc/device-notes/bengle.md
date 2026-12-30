# Bengle Device Notes

## External auxiliary scale

BengleVirtualScale remains the primary ScaleController scale. When Bengle is
connected, automatic external primary-scale discovery is skipped as before.
An explicit auxiliary request may still select an externally discovered scale;
the request uses the generic device connection operation with
connectionRole=auxiliary. The auxiliary registry owns that session and its
snapshot/tare stream, while shot sequencing and stop-at-weight continue to read
only the integrated primary scale.

Domain knowledge for the Bengle machine implementation
(`lib/src/models/device/impl/bengle/`,
`lib/src/models/device/impl/de1/unified_de1/*_capability.dart`,
`lib/src/models/device/{bengle_interface,scale_calibration,cup_warmer}.dart`,
`lib/src/models/firmware_wake_window.dart`,
`lib/src/controllers/presence_controller.dart` Bengle sync,
`lib/src/services/webserver/de1handler.dart` Bengle endpoints).

## Settings MMR coalescing

Bengle settings use the individually validated fan/tank, flush, and heater groups
across transports; steam-purge/USB stays sequential. Build 472 is the measured
reference, not a runtime version check. Revalidate grouped reads against
individual values when the device protocol changes: incorrect settings can
look like a successful response.
BLE was not separately physically measured, and no BLE hardware run is claimed.
The model-level `purgeUsb` parameter exists for protocol testing; the handler
ignores that selector token and cannot enable the failed pair. Measurements and
the accepted selector names are recorded in
[settings coalescing validation](bengle-settings-coalescing.md).

## Supported firmware surface

Use `GET /api/v1/machine/capabilities` to decide which controls to show.
Bengle provides `cupWarmer`, `integratedScale`, `stopAtWeight`, `ledStrip`,
`scaleCalibration`, `preheat` and `wakeSchedule`. Additional capabilities such
as [piston purge](#piston-purge-and-recovery) depend on the current connection.
Plain DE1 returns an empty list. Unsupported Bengle endpoints return 404.

For the protocol addresses, types and units used by Decaid, see
[`BengleMmr`](../../lib/src/models/device/impl/bengle/bengle_mmr.dart).

## Scale calibration

- With the platform removed, place a known mass directly on either load cell
  and run `latch`. Repeat on the other cell. Order does not matter; calibration
  is saved after both cells have been detected.
- A calibration command can be refused while another step or a shot is
  in progress. Check for a change of step before continuing. `abort`
  returns to idle. For a simple tare, use the integrated scale instead.
- `weightGrams` is required for latch. Decaid clamps it to 1..10000 g and
  preserves fractional grams.
- Client submissions are serialized so concurrent submissions cannot
  interleave their acceptance reads.

## LED palette

- Saving the palette changes the colours for the current phase immediately.
  The other colours appear on the next sleep or wake transition.
- `frontSwitch` follows the front strip and cannot be set independently.
  Black selects the switch defaults (awake `0xFFF0C8`, asleep `0x555043`).
- `previewLedStrip` changes the displayed colours without saving the palette.
  It can show a sleep colour while the machine is awake.
- `setLedStrip` always saves the entire palette. A different client may
  have changed it since Decaid last read it. Preview skips repeated colours
  until sleep, wake, reconnect or a save, including a partially failed save.
- Colours have 8-bit precision per channel. Decaid keeps the high byte of
  each 16-bit channel (`& 0xFF00`) and derives the switch colour from that
  result. A front colour with only low bytes set therefore uses the defaults.
  The real device and simulators share `LedStripState.canonical()` in
  `lib/src/models/device/led_strip.dart`.
- Decaid reads the palette on connection. A failed read or partial save
  leaves the palette unknown, not black. Commit is a compatibility no-op.
  Reset reloads the saved palette rather than undoing a save, and returns
  null on failure even when an older cached value exists.

### Preview restoration

On current machines the displayed colours revert to the saved palette on
boot, sleep or wake. Older firmware may persist changes to the live colours;
avoid continuous preview updates on those machines. Always clear preview
when leaving the picker rather than waiting for a phase change.

Clear reloads the saved palette and restores both strips for the current
phase. If the machine wakes or sleeps during restoration, Decaid tries again.
After five attempts it reports failure rather than blocking other writes.

## Cup warmer

- Manual heating requires an idle machine, manual mode enabled and a
  positive setpoint. It starts disabled after every power cycle. Decaid
  never re-enables it on reconnect.
- A missing temperature reading is reported as null, not zero.
- Backwards-compatible PUT contract: a temperature-only cupWarmer request
  also enables manual heating (the original endpoint behavior); an explicit
  `enabled` field never passes through an intermediate enable write
  (explicit false disables without destroying the persisted setpoint, which
  scheduled pre-warm needs).
- Scheduled preheat starts `leadMinutes` before a wake window and ends
  when it closes. It does not wake the machine. It requires a valid clock,
  an enabled schedule and a positive setpoint. The machine retains the
  preheat settings. `active` refers only to scheduled heating, not manual
  mode. Decaid sets the lead time before enabling preheat. When disabling
  preheat, it turns heating off before updating the lead time.

## Wake schedule + presence sync

- The tablet controls sleep while connected. For unattended sleep, Decaid
  sends `sleepTimeoutMinutes` on connect and on changes. Zero disables it.
- Decaid sends local time in seconds since Sunday at midnight, using calendar
  fields to avoid a daylight-saving offset. It refreshes the clock and schedule
  at each connection. A time zone or daylight-saving change during a long
  session takes effect on the next settings change or reconnect. Until then,
  unattended wake and preheat times can be offset.
- Windows use local minutes, inclusive start (0..1439) and exclusive
  end (1..1440). Split overnight windows at midnight. The machine accepts
  up to 32 entries.
- Decaid disables the previous schedule before updating the clock, then
  sends the new windows and enables the schedule if it has entries.
  Resending a schedule should not wake a machine put to sleep manually
  in the same window.
- Translation rules (app WakeSchedule -> firmware windows):
  - disabled schedules are dropped;
  - `keepAwakeFor=N` -> window [start, start+N);
  - no `keepAwakeFor` -> [start, start+240) (the longest unattended awake
    stretch the firmware can represent; product decision 2026-02-14);
  - an empty `daysOfWeek` means every day (matches WakeSchedule.matchesTime);
  - Dart weekday (Mon=1..Sun=7) -> firmware dow (`weekday % 7`);
  - windows crossing midnight split into [start, 1440) on day D and
    [0, end) on day D+1; durations beyond a day keep splitting;
  - result truncated to 32 entries.
- Presence sync (`presence_controller.dart`): pushes are serialized and
  coalescing — every trigger bumps a generation, a single drain applies the
  newest desired state, and the pushed cache commits only after a complete
  successful transaction. A failed push is retried automatically up to 3
  attempts with 2 s backoff, and each desired generation receives its own
  retry budget (the attempt counter resets when the generation changes); a
  newer generation arriving during the backoff supersedes the failed
  attempt (the stale state is never pushed on its own); after the bound
  the state stays dirty until the next trigger (settings change or
  reconnect). A mid-flight machine replacement must not
  mark the new machine synchronized, so the cache commits only when the
  device is still the one pushed to.
- Master toggle (userPresenceEnabled): when off, firmware must not own any
  timeout or wake table, so it receives timeout 0 and a cleared, disabled
  table (the wake table runs without the tablet).

## ProfileModeCaps read

The app reads `ProfileModeCaps` on connect only when the machine is a Bengle; a stock DE1
gets caps 0 with no read. The read is one MMR request with no retries. Its 4 s timeout
starts before the write, and an outer 4.5 s bound covers the whole read. A firmware without
the register, an error or a timeout gives caps 0, so the connect flow does not wait for the
full MMR retry budget. The read ends only after the write returns. If the write is slow, the
outer bound fires first: caps settle to 0, but the MMR gate stays held until the write
returns, and the next MMR read waits.

## Integrated scale

When Bengle is connected, `BengleVirtualScale` is attached automatically and
automatic external primary-scale selection is skipped. Explicit discovery and
connection of external auxiliary scales remain supported; see
[scale connection ownership](../DeviceManagement.md#scale-connection-ownership).
The virtual scale appears in REST and
WebSocket inventory, but connect and disconnect commands reject its ID because
its lifecycle follows the machine.

Machine telemetry supplies signed weight and flow to `BengleVirtualScale`
and temperature to the milk-probe sensor. The machine supports tare,
stop-at-weight and stop-at-temperature.

`GET /api/v1/machine/capabilities` includes `integratedScale` for Bengle and is
empty for plain DE1 machines.

## Piston purge and recovery

A Bengle may require a piston purge after transport or service before it will
make drinks, rinse or clean. The same action is available for voluntary
maintenance. It is separate from steam purge and `airPurge`.

### What a client should do

1. **Check support on each connection.** Look for `pistonPurge` in
   `GET /api/v1/machine/capabilities`. If absent, hide the action. Do not
   infer support from the model, build number or a previous connection.
2. **Check whether recovery is required.** Read `pumpPurgeRequired` on
   `GET /api/v1/machine/state` or `/ws/v1/machine/snapshot`. This is a
   top-level snapshot field, not part of `/api/v1/machine/info`. Plugin
   `stateUpdate` events omit it when unknown.
3. **Offer Start only while idle.** If required, explain why drinks and
   cleaning are unavailable. If confirmed clear, offer optional maintenance.
   Only on explicit user action, send `PUT /api/v1/machine/state/pistonPurge`.
   A 200 means the request was sent, not that the machine started or finished.
4. **Follow progress.** If the state is already `pistonPurge`, show the
   current substate and offer Stop (`PUT /api/v1/machine/state/idle`).
   Stages may repeat. Do not start a second run or display a percentage.
5. **Confirm clearance.** Read `GET /api/v1/machine/pistonPurge` on connection
   or reconnection, when prompted by `pumpPurgeNeeded`, or on return to idle.
   Neither idle nor `purgeDone` proves recovery. The requirement can remain
   while the machine parks. Recheck status before dismissing the prompt.

| Snapshot value | Meaning |
| --- | --- |
| `true` | Recovery required, even if another idle substate hides the prompt. |
| `false` | The machine confirmed that no purge is required. |
| `null` or absent | Unsupported or unknown. Do not treat this as clearance. |

### Status and failures

The status endpoint is read-only. Use `required` for the current requirement.
To report whether a particular attempt succeeded, observe that run and check
its outcome: a refused start can leave the previous result unchanged.

| Field | Meaning |
| --- | --- |
| `required` | Boolean. Only a fresh `false` clears an existing recovery prompt. |
| `cause` | Last reason: 0 none, 1 transport, 4 service, 5 read failure. |
| `stage` | 0 inactive; otherwise the current stage, starting at 1. |
| `lastResult` | 0 none/reset, 1 done, 2 time limit, 3 stopped, 4 interrupted, 5 setup needed, 6 not ready, 7 old firmware, 8 step failed, 9 overpressure, 10 outlet blocked, 11 sensor fault, 12 low water, 13 pump fault. |

Treat unrecognized codes and `purgeUnknown` as unknown, not success. Use the
status endpoint rather than raw reads: Decaid rejects raw requests that
interfere with its status reads.

A 404 means unsupported, 409 means the start conflicted with the current
operation or was cancelled, and 503 means the machine is busy or its queue
is full. A 500 or 504 means the request could not be confirmed. Status may
remain unavailable until a late response arrives or the machine reconnects.

Stopping or disconnecting cancels a queued start. Disconnect is **not** a
stop command for a run already sent. Decaid never starts or resumes a purge
automatically. After a timeout, stop or disconnect, check state and status
before offering another explicit start. Never replay a refused drink.

### Idle evidence after opt-in

A start needs an idle StateInfo observed after the app opts in to purge. An idle
seen earlier is discarded, and a machine that stays idle sends no new
notification. Decaid therefore requests StateInfo again after every opt-in: a
characteristic read on BLE, a repeated `<+N>` subscription on serial. A newer
notification outranks the reply. If the request fails, a start is refused with
409 and triggers another request, so a later start can succeed.

The serial reply to a repeated `<+N>` has not been confirmed on a physical Bengle.

### Simulate a required purge

Use `--dart-define=simulate=bengle --dart-define=simulatePistonPurge=true`.
The simulated Bengle starts with recovery required. A completed run keeps
the requirement through `purgeDone`, then clears it. Stop leaves the prior
requirement unchanged; reconnecting does not restart the run. Without the
second flag the simulator does not advertise this capability. Simulation
checks the client workflow, not physical motion or parking.

## Pump and front switch substates

A Bengle can report these substates with `idle` or `busy`. Do not show the
machine as ready while an `error*` substate or `pumpZeroing` is present. The
launcher status chip follows this rule: orange for `pumpZeroing`, red for the
errors.

| Raw value | Substate | Meaning |
| --- | --- | --- |
| 21 | `pumpZeroing` | The pump boards are zeroing. Wait. |
| 217 | `errorNoAC` | No AC power. Also reported during a front switch test on firmware 1186. |
| 218 | `errorPumpZero` | Pump zeroing failed. |
| 219 | `errorPumpNeedsCalibration` | The pump needs calibration. |
| 220 | `errorFrontSwitchOff` | The front switch is off. |
| 221 | `errorPumpFault` | A pump board reported a fault. |
| 222 | `errorPumpSilent` | A pump board does not respond. |

The values follow the decoding in the Decaid-Lab fork (`7a2e9bbc`). Decaid reports
any other unknown value as `idle`.

Values 21 and 220 were captured on a Bengle with firmware 1186 over USB. With the
front switch off, a wake from the app gave `0x02`/220 (`idle`,
`errorFrontSwitchOff`). Afterwards the machine sent `0x03`/21 (`busy`,
`pumpZeroing`) for 16 seconds, then `0x02`/0 (`idle`, `idle`). Values 218, 219, 221
and 222 have not been captured from a physical machine.

Only a Bengle decodes 21 and 218 to 222. Decaid has no evidence that a DE1 uses
these values, so a DE1 keeps reporting `idle` for them. Both machines report 217
as `errorNoAC`. The launcher chip ignores 217 on a DE1, because DE1 firmware
before 1337 can report it when the front switch is on (de1app,
`front_switch_is_pressed`).

`ShotSequencer` ends a pour on `pumpZeroing` and on the errors 218 to 222, as it
does on `idle`. It ends a pour on `errorNoAC` only after the machine leaves
`espresso`. It sends no command to the machine in these cases. A top-level `error`
state stays a terminal error.

### Shot and steam history

Live state (`GET /api/v1/machine/state` and the snapshot WebSocket) reports the
substates above. Shot and steam records store and export 21 and 218 to 222 as
`idle`, the value they had before these substates existed. The log keeps the
substate that ended a shot.

This is necessary because Decaid up to v0.9.6-beta.2 rejects a record with an
unknown substate, and one such steam record breaks its complete
`GET /api/v1/steams` list. With `idle` in the record, a rollback or a backup
import on those versions needs no extra step. Decaid now reads an unknown
recorded substate as `idle`, so a record from a later version cannot break a
list or an import. Saving that record again stores `idle`.

Development builds of this change before the compatibility fix could store the
new names. Before you downgrade from such a build, install a build that has the
fix, export a backup, and import the backup with overwrite. This rewrites the
records in the old format.

## EBus tap

Bengle composite devices with VID `0x2e8a`, PID `0x000a`, product name
`Bengle`, and logical USB interface 2 expose the EBus tap sensor. Interface 0
retains the machine identity; Android opens paired bulk-data interface 3 while
preserving logical interface-2 identity.

Each serial read chunk is emitted as base64 bytes without framing,
compression, capture, or upload behavior. Writes send decoded bytes unchanged.
The transport asserts DTR, permits one reader, and reports errors as
disconnection rather than owning reconnects.

Hardware checks must confirm concurrent machine and tap discovery, independent
detach/replug behavior, duplicate-descriptor disambiguation on Android, and
byte-exact raw snapshots without discovery writes.
