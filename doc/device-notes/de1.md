# DE1 Device Notes

Device-specific guidance for the DE1 machine family. Cross-device transport
and connection behavior remains in [`AI_BLE_NOTES.md`](../AI_BLE_NOTES.md).

## Protocol source of truth

The original DE1 app at
[`decentespresso/de1app`](https://github.com/decentespresso/de1app) is the
authoritative source for DE1 protocol behavior, BLE characteristics, machine
state logic, and MMR definitions. Profiles use Profile JSON v2; see
[`Profiles.md`](../Profiles.md).

### Calibration reset evidence

Related issue [#706](https://github.com/decentespresso/decaid/issues/706) records
measured DE1Pro firmware 1358 behavior: factory-read command 3 reported the
same values as current calibration for flow, pressure, and temperature; a
`+0.5°C` correction moved both temperature readings. The temperature reset
command 2 (`CAFEF00D02020000000000000000`) was acknowledged twice without an
observed calibration or other-setting change. A similar firmware 1357 report is
unmeasured. Flow-target reset behavior, and reset behavior on older firmware,
remain unverified; an acknowledgement is not evidence of factory restoration.

Decaid's generic machine-settings reset sends no calibration packet at all:
it leaves the machine multiplier untouched. A legacy per-machine flow
multiplier stored in the machine settings store is never replayed, so reset
does not restore a calibration override. No calibration-reset API is exposed.

`tools/ingest_profiles.py` rejects de1app TCL profiles whose type is
`settings_2a` or `settings_2b`, even when `advanced_shot` is populated. That
stored field is not authoritative for simple-profile types. Generate final
advanced-profile JSON externally instead of duplicating de1app's frame
generators in Decaid.

## Flow estimation multiplier ownership

The flow estimation multiplier (`calFlowEst`, MMR `0x0080383C`) belongs to the
machine. Decaid reads it on every successful connection and reconnection, and
uses the raw result as the session value; nothing else writes it.

- No implicit write exists. Connection handshakes, startup defaults, deferred
  startup defaults, device adoption, resume, settings reset and Settings plugin
  page loads never write `calFlowEst`. Only an explicit
  `POST /api/v1/machine/calibration` does.
- The stored per-machine `flowCalibration` field of the machine settings store is
  inert: Decaid no longer writes it and never replays it. Existing entries are
  left in place for compatibility, with no migration and no destructive cleanup.
  Fan, refill-kit and refill-level entries keep their restore-on-connect behavior.
- The session value is the value read on connect or the effective value of a
  successful explicit write, quantized and clamped to the MMR range (raw
  `130`-`2000`, multiplier `0.13`-`2.0`). A failed write leaves the session value
  unchanged and queues nothing for a later connection.
- The value is marked unknown when a read fails, when the machine disconnects
  (explicitly or through an unsolicited BLE/serial disconnect), and before a new
  session starts; a read or write that completes after its session ended cannot
  repopulate it. A failed calibration read does not block core readiness.
- Shot provenance records the session value and stays unknown when no value was
  read or written.

This is the opposite ownership policy from DE1app, which writes its tablet
multiplier on connection unless the tablet value is the untouched default
`"1.000"`; Decaid never imports or replays a tablet value. Whether the DE1
firmware retains `calFlowEst` across a power cycle is unverified (hardware
verification pending): if a power loss resets the MMR, the multiplier has to be
re-applied explicitly rather than being restored by Decaid. This MMR is separate
from the A012 flow/pressure/temperature sensor calibration served by
`/api/v1/machine/calibration/{target}`.

## MMR model mapping

`v13Model` (MMR `0x0080000C`) is read on connect:

| Value | Model |
|-------|-------|
| 0 | Unknown |
| 1 | DE1 |
| 2 | DE1+ |
| 3 | DE1PRO |
| 4 | DE1XL |
| 5 | DE1CAFE |
| 6 | DE1XXL |
| 7 | DE1XXXL |
| >=128 | Bengle |

`DecentMachineModel.fromInt` and API SKU parsing must use this mapping.
Bengle values are outside legacy DE1 identity resolution.

## Multi-word MMR reads

The MMR request frame is 20 bytes: request byte 0 holds `length`, the
additional words after the first (0-3), followed by the big-endian start
address. Response payload words are little-endian signed int32 values at
byte offsets `4 + 4 * wordIndex`. On DE1Pro firmware v1358, transport logs
show response byte 0 as `0x04`, `0x08`, `0x0C`, and `0x0A` for one, two,
three, and four words respectively. This byte is not a reliable word count;
Decaid does not parse it and must not depend on it.

**Not every register survives multi-word framing.** Some registers are
served by a table-driven read path that only answers single-word requests;
in a multi-word frame their words come back zeroed. `0x00803850` and
`0x00803854` (steamPurgeMode/allowUSBCharging) behave this way on firmware
v1358: a single-word read returns the true value, a two-word read returns
the first word correctly and zero for the second, with machine state
otherwise identical (verified over BLE by installing both framings against
the same live machine; the single-word build reported `usb = true`, the
two-word build `usb = false`, with every other setting equal). Those two
registers stay on single-word reads — see `getCoalescedMachineSettings`.

So coalescing a group is only valid once that specific group has been
checked on hardware; a group that reads correctly says nothing about the
next one. The groups coalesced today (fan/tank, flush/hot-water,
heater phases) are verified this way. Single-word MMR reads were also
exercised over USB serial against a Bengle and decoded correctly, so the
sequential settings path is not BLE-only on hardware. The audit
candidates still open —
LED hydration `0x00803898`-`0x008038A4`, cup-warmer preheat
`0x008038D0`-`0x008038D8`, on-connect identity reads — are **not**
verified and must be checked before being coalesced.

## USB charger deduplication

DE1 firmware re-enables the charger on its own. `BatteryController` must use
`shouldWriteChargerMode()` from `charging_logic.dart`: write on change,
reassert off every five minutes while discharging, reassert on every ten
minutes while charging, skip otherwise, and reset the last-applied value on
disconnect. The on reassertion recovers from a lost or ignored command, which
otherwise leaves the tablet draining until the machine is power-cycled.
`releaseCharger()` sends on when the app exits, because nothing manages the
charger afterwards. Sending the app to the background is not an exit.

## Sleep from refill state

DE1 firmware build 1357+ honors a sleep request in `needsWater` when no refill
kit is present. `PresenceController` sends that request only for DE1 on firmware
1357 or newer; `idle` and `schedIdle` remain eligible on all supported builds.

Older firmware ignores the request while refilling but keeps it latched, then
sleeps immediately after refill. The firmware itself suppresses sleep while a
refill kit is active.

## Refill threshold is volatile

The `WaterLevels` (`A011`) refill threshold is not kept by the firmware across a
power cycle; the machine comes back with its built-in default. de1app resends
its saved `water_refill_point` on every connection. Decaid saves the value
written through `POST /api/v1/machine/waterLevels` in the per-machine
`MachineSettingsStore` bucket and rewrites it in the connect-time defaults,
after flow calibration. Without a saved value nothing is written.

## Refill stopped substate

The DE1 main state value `0x11` is `Refill`, while substate value `0x11` is
`Have we given up on a refill?`. These are independent firmware values. Decaid
maps the pair to `needsWater`/`refillStopped`; `Refill` with `NoState` or
`UserNotPresent` remains `needsWater`/`idle`.

This mapping is not evidence that any historical incident had the stopped
substate, and no hardware evidence was gathered for this change. Decaid does
not infer the condition from tank levels or timers, retry automatically, or
document the needs-water request as a verified refill-kit retry.

## Group-head controller start restriction

When `MachineInfo.groupHeadControllerPresent` is true, DE1 firmware requires
espresso and other dangerous operations to start at the group head for UL
compliance. A remote BLE start request does not begin the operation; it only
arms the ready state, shown as a white group-head indication. Remote stop
requests remain supported.

Do not bypass this restriction or present remote controls as capable of
starting an active-GHC machine. Callers such as scale-button handlers must
check the machine property before requesting a start, while still allowing
them to request `idle` to stop an active operation.

## Serial behavior

Exact USB product name `DE1` creates `UnifiedDe1`. Devices admitted through
generic serial-name rules are identified with the normal `v13Model` MMR read.

On desktop, each enumerated port gets one canonical identity:
`usb-{vid}-{pid}-{serial}` (with `-ifNN` for non-zero USB interfaces) when
descriptors are available, otherwise `serial-<basename>`. Candidates are
deduplicated before probing, and the identity is reused for scan dedup,
`Device.deviceId`, remembered devices, and API inventory. The legacy
`serial-<basename>` alias remains accepted for quick connect and migrates to
the canonical id after a successful connection. On Android, a readable USB
descriptor serial is canonical. If it is unavailable, the session uses
`usb-{vid}-{pid}-unknown-{physicalId}` so distinct same-VID/PID attachments do
not collide. This fallback is not remembered, preferred, or used for the
`device:` machine-settings fallback; a later serial is adopted only after safe
disconnect and redetection. Physical ownership also prevents descriptor timing
from creating duplicate machines or Bengle tap transports during one
attachment. Learned descriptor identity resolves remembered inventory and preferred
selection without relabeling a live transport. If neither a physical attachment ID
nor a descriptor serial is available, detection waits rather than aliasing
independent devices by VID/PID. Android keeps the descriptor serial canonical
after it is readable.

- `<F>` MMR write frames are exactly 20 bytes. Short payloads are zero-padded
  without changing their length byte; oversized payloads fail.
- One-shot A/J/R reads use temporary `<+X>` subscriptions correlated by
  representation and always attempt `<-X>` cleanup.
- Persistent reads return observed wire data or explicit local state recorded
  after a successful write, never seeded zero buffers.
- Missing observed data is temporarily unavailable; endpoints without a serial
  representation are unsupported.
- Notification liveness uses the normal snapshot watchdog and
  `ConnectionManager` reconnect lifecycle.
- Stock DE1 firmware does not push a `K` shot-settings frame on connect,
  re-arm, or write. `UnifiedDe1Transport` therefore maintains a local
  nine-byte mirror, refreshed by live frames and successful writes, and seeds
  the shot-settings subject after `<B>02`.

## Profile upload safety

### Firmware latch

The firmware sets `ProfileDownloadInProgress` on header write and clears it on
tail write plus flash commit. If upload stops mid-sequence, the machine ignores
start requests and pulses the group-head LED magenta. A complete profile upload
is the recovery.

### Cache layers

| Cache | Location | Cleared on |
|-------|----------|------------|
| `_lastPushedProfile` | `WorkflowDeviceSync` | Disconnect and upload failure |
| `_currentProfile` | `UnifiedDe1` | Every connect and upload start |

Both caches must clear on connection edges. The on-connect profile push starts
from `De1Controller.initSettled`, after readiness and startup defaults.
Generation tokens in `De1Controller` and `WorkflowDeviceSync` reject stale
completion from a prior connection.

### Missing shot settings

`UnifiedDe1Transport._shotSettingsSubject` is unseeded until the connect-time
read succeeds. Every steam and hot-water write reads current shot settings, so
an unbounded missing frame wedges the device-write queue.

`De1Controller._readShotSettings` bounds the read with
`ConnectionTimings.initialShotSettingsTimeout` and maps a closed subject to
`DeviceNotConnectedException`. A connect-time timeout re-arms startup defaults
when the first frame arrives. Do not put a generic `Future.timeout()` around
the write queue: it does not cancel the underlying write and could allow a
stale operation to overwrite a newer one.

### Failure diagnosis

Symptoms are a magenta pulsing group-head LED, ignored start requests, and a
connected app that still shows the selected profile. Check `setProfile`
failure/retry logs, `/ws/v1/devices` for `profileUploadFailed`, and
`WorkflowDeviceSync` logs. Re-uploading a complete profile clears the latch.
See [`profile-upload-recovery`](../plans/archive/profile-upload-recovery/design.md)
for design rationale.

## Post-initialization profile synchronization

`WorkflowDeviceSync` subscribes to `De1Controller.initSettled`, not the raw
machine stream. Startup-default failures are logged but do not suppress
`initSettled`.

Initialization captures both the device and connection generation. Every async
boundary checks that both are still current before continuing or emitting
`initSettled`. `adoptDevice()` uses the same ready, initialize, and
`initSettled` sequence.

## Unexpected auto-connect

`ConnectionManager` auto-connects when only one machine is found or when a
preferred machine ID is configured. Clear the preferred machine in Device
Management or inspect `ConnectionManager` policy logs when this is unexpected.

## Legacy identity resolution

Early DE1-family machines can report zero for `SerialN` or `v13Model`.
`De1StateManager` resolves an effective identity from the linked Decent account
before serial-ownership checks.

Resolution prefers an exact nonzero serial match, then a persisted
account/transport/device mapping, then a single compatible legacy candidate.
Remaining ambiguity is resolved through a native picker. The result is an
in-memory `MachineInfo` override; raw MMR identity is never rewritten and stays
available through `rawMachineInfo`.

Bengle and unknown-SKU records are excluded. A rejected account session is not
identity authority; logout or successful account replacement clears cached
machine records and mappings.

## Managed firmware model eligibility

The bundled DE1 images use the same upstream image-routing policy as de1app. In
[`de1_comms.tcl` at the 1352 artifact provenance commit](https://github.com/decentespresso/de1app/blob/74cacdcd2106f968c89c3a94c0fbcb615234913a/de1plus/de1_comms.tcl#L808-L925)
and the 1358 artifact provenance commit
([`de1_comms.tcl`](https://github.com/decentespresso/de1app/blob/7e94ef3c7c68a9b9ae7d188e08e3ee3776780489/de1plus/de1_comms.tcl#L837-L954)),
`fwfile` returns `bootfwupdate.dat` for a DE1-family machine. The historical
second-image branch is after that return and is explicitly marked obsolete as
of 2020-06-06; its comments describe a temporary v1.0/v1.1 calibration
migration restriction, not the current routing policy.

The current upstream routing in commit
[`d83a7f4`](https://github.com/decentespresso/de1app/blob/d83a7f46341c98c1367bb828b36d282e9214308c/de1plus/de1_comms.tcl#L963-L1000)
splits out `benglefw.dat` only for Bengle and continues to select
`bootfwupdate.dat` for every other DE1. The corresponding upstream firmware
header definition identifies board marker `0xDE100001`, image version, body
size, CPU byte count, reserved field, checksums, and IV
([`binary.tcl`](https://github.com/decentespresso/de1app/blob/d83a7f46341c98c1367bb828b36d282e9214308c/de1plus/binary.tcl#L367-L390));
its parser is at
[`parse_firmware_file_header`](https://github.com/decentespresso/de1app/blob/d83a7f46341c98c1367bb828b36d282e9214308c/de1plus/binary.tcl#L1547-L1560).

This is bounded upstream-policy evidence for treating canonical `DE1`,
`DE1Plus`, and `DE1Cafe` as DE1-image models alongside the existing models. It
is not a flash-safety proof: physical legacy-board flashing, bootloader
behavior, reboot, post-update build, and machine operability remain unvalidated
in this change. Managed eligibility therefore continues to require the
canonical model name, manifest integrity and header checks, and never permits
Bengle, `Unknown`, or unrecognized models.

## Hot water stop-at-weight

`HotWaterSequencer` reacts to entry into `MachineState.hotWater`. When enabled,
with a connected scale, positive target, and non-`full` gateway mode, it tares
and waits until a near-zero reading proves the tare landed.

After the settle window it projects weight with
`weight + weightFlow * hotWaterFlowMultiplier` and requests idle once the
target is reached. Native volume/time stopping remains the backstop. The
sequencer disarms when hot water ends, the machine disconnects, or the scale
drops.
