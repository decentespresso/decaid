# Scale Device Notes

Named scale protocols, readiness gates, and hardware-specific troubleshooting.
Generic scale lifecycle and connection policy remain in
[`DeviceManagement.md`](../DeviceManagement.md).

## Optional GATT attributes

`characteristicNotFound` and `serviceNotFound` do not prove that a device is
gone. Solo Barista (`LSJ-001`) is routed to `EurekaScale` but has no `0x180F`
battery service. Optional reads must be gated on discovered services.
`UniversalBleTransport` probes OS link state before declaring a stale GATT
cache disconnected.

## Decent Scale and Half Decent Scale

An awake BLE Decent Scale requires a recognized FFF4 status or weight frame
after subscription and a status request. Two seconds of silence triggers one
resubscribe and status request; a second silent window tears down the transport
without sending physical power-off. A sleeping reconnect restores the
subscription and defers readiness verification until wake.

USB `HDSSerial` enables the 10 Hz OpenScale binary stream and remains
`connecting` until a checksum-valid weight frame arrives. Its decoder accepts
fragmented or coalesced frames mixed with firmware text.

WiFi HDS uses JSON over WebSocket:

- Discovery browses `_decentscale._tcp`; manual endpoints are persisted as a
  fallback.
- Device identity is `wifi:<host>`, distinct from BLE and USB identities.
- Connect sends `rate 10k`, `events on`, then `status`.
- A `grams` or `status` frame must prove the endpoint is an HDS before it is
  reported connected.
- A silent socket emits `disconnected`; `ConnectionManager` owns reconnects.
- Reconnect tries the cached IPv4 address before resolving again.
- iOS/macOS require the Bonjour service and local-network declarations; Linux
  discovery requires Avahi or a manual endpoint.

## Acaia

Parsing is frame-bounded. A declared length over 64 bytes or an impossible
length for a known settings or weight event triggers `EF DD` header
resynchronization. The count includes the length byte and, for events,
the event type. Complete unsupported frames are consumed whole. Only
accepted frames refresh liveness.

The driver retains the [existing compatibility policy](../plans/archive/scale-protocol-integrity/design.md):
it does not reject received frames on checksum mismatch. This is not a
guarantee of data integrity or evidence of behavior on older firmware.

Event 11 selector 5 carries weight; selector 7 carries timer data. Readiness
requires a valid decoded weight frame, not an arbitrary notification.

The native driver publishes weights in grams. On each connection it checks
`BLETransport.rawName` by prefix (ASCII case-insensitive, no trimming).
The BLE service alone does not identify a model. `rawName` preserves the
name before the BLE library sanitises it for display. It is not proof of a
fresh advertisement: the OS can supply a cached name, and quick-connect can
use a remembered name. A missing name is logged and selects the legacy path.

**Frame-scaled models.** The first valid weight is published without
requesting status. Each item's decimal places indicate grams (0–2) or
ounces (3–5); higher values are invalid. Decaid rejects values outside
its 24-bit magnitude range instead of discarding the high byte. The table lists status
payload offsets for diagnostics only, not for conversion.

| Prefix | Model | Status unit | Physical service verification for #1442 |
| --- | --- | --- | --- |
| `ACAIAL`, `LUNAR-`, `ACAIAP`, `PEARL` (including `PEARLS`), `INFOS`, `PROCHBT` | Lunar, Pearl, Pearl S | 2 | Not tested |
| `ACAIAS-P` | Pyxis2 / Pyxis Black | 4 | Not tested |
| `ACAIAS` (other), `UMBRA` | Umbra family / Umbra Duo | 4 | Not tested |
| `COSMO` | Cosmo | 4 | Not tested |
| `ACAIAM-O` | Onyx | None | Not tested |

`PROCHBT` and `INFOS` can mean Pearl or Lunar. The two `ACAIAS` prefixes
share the same weight policy. Status updates battery on all these routes.
The driver compares subsequent weights with the latest status unit when
present (bits 0–6: `01` or `05` means ounces, otherwise grams). Onyx
has no comparison. Accepted statuses ending before offset 4 clear that
comparison. A battery-only status (length 2) is ignored, so a previous
battery level and comparison unit can remain stale. The first mismatch per connection
logs a warning with both values. Status can lag a unit switch; a warning
never changes weight. See [Acaia protocol §§2.1, 3.1–3.2, 6.2, 6.5, 6.7–6.8 and 7](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/protocol/acaia-open-protocol.md).

The [truncation replays](../plans/archive/acaia-frame-units/design.md)
cover specific notification boundaries, not all possible corrupt streams.

**Legacy compatibility, not protocol compliance.** For other or unidentified
models the driver still accepts only 1–4 decimal places and reads frame byte 5
of message `0x08`, masked with `0x7F`. Decaid treats code `1` as kilograms,
`2` as grams and `5` as ounces. This differs from §6.5. Original Pyxis and
Cinco still use the frame exponent here, whereas §6.7 specifies two decimal
places for grams and four for ounces from status, defaulting to grams before
status. These models need separate validation before changing conversion.

On the legacy path, weight can stay silent indefinitely if no recognised
unit arrives. Readiness still needs only a valid weight frame, so the scale
connects, stays connected and accepts tare while weight is withheld.
Battery level is published with weight, so it is withheld too. If no recognised unit has arrived by the end of
initialization, the driver requests one with message `0x06` and 16 zero bytes,
and repeats the request on every heartbeat (3 s) until one arrives; a failed
write is retried on the next heartbeat. If none has arrived 10 s into the
connection, `Acaia weight withheld: unit unknown` is logged once at WARNING
with the cause: no reply, or the unrecognised code. An unknown unit code never
replaces a recognised one. Every connection starts with the unit unknown.

Changing the unit on the scale during a shot is not supported. On the legacy
path, frames in the new unit are converted with the old factor
until a status message reports the change, and the corrected weight then
reaches the flow estimator as a step. Once a unit is known the driver stops
requesting status, so how long that takes depends on when the scale next
sends one unprompted, which has not been measured. Set the unit before
starting a shot.

**Reachability.** Decoder coverage does not add BLE discovery or service
support. The native driver uses the existing `1820` and `49535343-…` service
families, not `FE40`. During discovery, `DeviceMatcher` does not select
the native Acaia driver from the bare names `COSMO`, `UMBRA`, `INFOS` or
`CINCO`. Once instantiated, `AcaiaScale` selects frame scaling for the first
three prefixes and legacy conversion for `CINCO`. Record the advertised
name prefix, discovered service, firmware, host and build SHA on hardware
before claiming connectivity.

**Observed before #1442.** A Lunar and a Pearl on Android 12, firmware not
recorded, with the status-gated driver that shipped in 0.9.5. These notes
describe the scales, not the frame-scaled path, and do not verify #1442:

- Both offer only grams and ounces in their unit menu. The unit is set in the
  power-on menu (hold power until `SEt`), so it cannot change while the scale
  is connected.
- In both units, each sent a status with its unit before its first weight,
  0.5 to 0.8 s before the connection completed, so that driver withheld no
  weight on these two scales.
- The Pearl reports ounces in 0.005 oz steps (0.14 g), so its ounce weights
  carry three decimal places.
- The Pearl keeps advertising while in its settings menu but does not answer
  initialization there. The watch connects and initialization fails, with
  growing backoff, until the menu is closed. The Lunar stops advertising in
  its menu.
- The Lunar's `Sleep` menu setting (5 minutes on the test unit) switches it off
  after that long without a weight change, even while connected. Android
  reports the link loss at once.

## AtomHeart Eclair

- Service: `B905EAEA-2E63-0E04-7582-7913F10D8F81`
- Data/status: `AD736C5F-BBC9-1F96-D304-CB5D5F41E160`
- Command: `4F9A45BA-8E1B-4E07-E157-0814D393B968`
- Commands: timer reset `520101`, start `530101`, stop `450101`, tare `540101`

The device remains `connecting` until a valid checksummed `0x57` weight frame
arrives. The frame is exactly ten bytes: header, four little-endian weight bytes
in milligrams, four timer bytes, and an XOR checksum over bytes 1 through 8.
A shorter frame must not be accepted: otherwise the last payload byte can be
mistaken for the checksum and a zero-weight snapshot can satisfy readiness.

Silence for 800 ms resets the notification subscription at most twice. A third
silent window tears down the transport for `ConnectionManager` recovery.

The Eclair connect timeout records how many notifications arrived and the last
frame that failed validation. This distinguishes a dead subscription from a
frame format the parser rejects.

The command characteristic advertises write-with-response only on current
firmware. `AtomheartScale` therefore issues timer and tare commands with a
response. `UniversalBleTransport.write` retries a write-without-response once
with response only when the platform rejects the requested property; a rejected
write-with-response is surfaced as-is and never downgraded. Darwin, Android,
and Windows validate the property before radio dispatch, so the retry cannot
duplicate a command; BlueZ does not report these property errors.

`_handleGattError` logs an unmapped `UniversalBleException` before rethrowing.
REST handlers that turn an exception into a 500 body log it too.

## Eureka Precisa

- Commands (write without response): tare `AA 02 31 31`, timer start
  `AA 02 33 33`, stop `AA 02 34 34`, reset `AA 02 35 35`.

A tare takes about a second to show in the weight stream. On one unit (Decent
DE1XXL setup, November 2026), 20 REST-issued tares with a 152 g cup reached
zero in 794 to 1230 ms, median about 950 ms, with none dropped. A timer reset
sent immediately after the tare made no difference: medians were 947 ms for a
tare alone and 956 ms for a tare followed by a reset. One tare followed by a
reset took 4554 ms. That run cannot tell a 4.5 s delay apart from a dropped tare
masked by the cup being moved, so treat multi-second delays as possible.

Because that latency is close to the default espresso tare retry interval
(1 s), `EurekaScale` implements `TareRetryIntervalScale` with 1.5 s, so a retry
is normally sent only when the first tare is slow or dropped. The same driver
serves the Solo Barista (`LSJ-001`), so it uses 1.5 s too; its latency has not
been measured. There is no
acknowledgement and no established upper bound on the delay, so a tare can still
land late. See "Espresso tare confirmation" in
[`DeviceManagement.md`](../DeviceManagement.md).

## Bookoo Mini

- Service: `0x0FFE`; data notify `0xFF11`; command write (with response)
  `0xFF12`. Commands are six bytes: `03 0A <opcode> 00 00 <checksum>` —
  tare `01`, timer start `04`, stop `05`, reset `06`.
- Firmware v1.4.2 (reported by shipping hardware) adds power off `0x15`
  (`03 0A 15 00 00 1C`) and sleep-timer reset `0x25` (`03 0A 25 00 00 2C`).
  The reset restarts the scale's 15-minute auto-shutdown countdown; every
  accepted command write restarts it too. The
  [BooKooCode protocol doc](https://github.com/BooKooCode/OpenSource/blob/main/bookoo_mini_scale/protocols.md)
  dates the pair to public V1.4.3 (V1.4.2 used opcodes 11/12), and community
  research (russo.nyc) confirms `0x15` on Ultra firmware 4.0.x with `0x25`
  from 4.0.1. v1.4.2 fixed the 420b write error that made BLE power-off
  unreliable on older firmware, so the opt-in
  [Bookoo Mini plugin](../../examples/plugins/bookoo-mini.reaplugin/) writes
  `0x15` with a response. `0x15` is a hard shutdown — the radio goes with it,
  and the scale wakes only on its own power button. The native `BookooScale`
  does not send the v1.4.2 commands.
- The plugin declares `disconnectToSleep` — the honest description of `0x15`
  here, since the firmware has no display-only sleep and the shutdown takes
  the radio with it. The host's display-off mode therefore maps to a
  disconnect, and the plugin's disconnect handler writes `0x15` through the
  cleanup GATT the host hands over; the disconnect power mode takes the same
  path, so the scale ends powered off instead of draining its battery to the
  15-minute auto-shutdown. `do nothing` sends no `0x15`. The host suppresses
  scale reconnects while the machine sleeps for `disconnectToSleep` scales,
  which suits a shutdown that drops the radio — the scale wakes on its own
  power button.
- The plugin scales keep-awake writes to the machine's awake state
  (`events.machine`/`stateUpdate`), not to wall time: machine state is
  unknown until the first `stateUpdate`, and an unknown machine receives no
  cadence. The scale's own 15-minute timer then governs, which is the
  pre-plugin behavior. On the Themis Ultra the auto-off window is
  user-configurable 5-30 minutes, so the keep-awake interval must sit below
  the configured setting.

## Scale maintenance

Use self-scheduling one-shot timers and own each asynchronous operation before
scheduling the next cycle. Do not issue asynchronous BLE writes directly from
`Timer.periodic`. Decent Scale notification recovery remains single-flight
across connection generations.

## Troubleshooting

If a scale is found but does not connect, check the preferred scale ID, existing
scale occupancy, `DeviceMatcher`, BLE permissions, stale discovery entries, and
`connectionStatus.pendingAmbiguity` on `/ws/v1/devices`.

For Acaia weight errors, inspect frame length, event type, and event-11 selector.
Timer frames and information frames must not establish readiness.

## API metadata boundary

Device inventory remains discovery-oriented, including connected, available, and remembered-absent scales. Connection-scoped metadata such as firmware revision and battery level is exposed through the generic connected-scale role-info endpoint, `GET /api/v1/scale/info`, rather than inventory entries or the device-inventory WebSocket.

## External Skale plugin

The opt-in [Skale plugin](https://github.com/MaxRink/decaid-skale-plugin) is the
concrete external consumer of the Scale plugin API. It targets the current
Decaid `main` baseline; machine-action behavior remains subject to the held
#845/#853 review and is not implied by this device note.
