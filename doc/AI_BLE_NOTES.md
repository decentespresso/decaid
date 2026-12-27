# AI BLE Notes

## Concurrent scale ownership

ScaleController remains the primary scale owner. Auxiliary scales are held by a
runtime registry keyed by device ID, with one physical device claim at a time.
Claims reserve IDs before asynchronous connect work, retain closing reservations
until subscriptions and transport cleanup settle, and release only the owning
session. Auxiliary sessions forward device snapshots independently and do not
feed shot or primary-scale state.

The primary policy filters auxiliary reservations from automatic and picker
selection. Explicit auxiliary connection is a separate intent and remains
available while automatic Bengle primary selection skips external scales.

Read this when changing BLE transport, scanning, connection lifecycle, GATT error handling, or transport abstractions. Skip it for pure REST/WS, UI, profile, or plugin changes.

## Source Of Truth

- Transport interfaces: `lib/src/models/device/data_transport.dart`, `lib/src/models/device/ble_transport.dart`.
- BLE transport: `lib/src/services/ble/universal_ble_transport.dart` (cross-platform via `universal_ble` package).
- Connection orchestration: `lib/src/controllers/connection/connection_manager.dart`.
- Device discovery + matching: `lib/src/services/device_matcher.dart`, `lib/src/services/device_discovery/`.
- Error filtering: `lib/src/services/crashlytics_error_filter.dart`.

## Hard Rules

- Never import 3rd-party BLE libraries (e.g. `universal_ble`) outside `lib/src/services/ble/`. Wrap library-specific types (errors, events) in domain types at the transport boundary.
- All BLE operations use 128-bit UUID format for maximum platform compatibility.
- Throttle rapid characteristic reads to avoid overwhelming the Bluetooth stack.
- Always cancel stream subscriptions in `dispose()` methods.
- Scale write paths must catch `DeviceNotConnectedException` at their lowest-level write helper so the exception doesn't escape from fire-and-forget Timer callbacks.

## Transport Architecture

The single BLE transport is `UniversalBleTransport` in `lib/src/services/ble/universal_ble_transport.dart`, wrapping the `universal_ble` package. It implements the `DataTransport` interface: `connect()`, `disconnect()`, `dispose()`, `read(uuid)`, `write(uuid, data)`, `writeWithResponse(uuid, data)`, `subscribe(uuid)`, `connectionState` stream.

`UnifiedDe1Transport` wraps `UniversalBleTransport` and adds MMR read/write on top of raw characteristic I/O. It provides `rawData` stream, `readMmr()`, `writeMmr()`, and typed connection guards (`DeviceNotConnectedException.machine()` on read/write when disconnected).

Automatic BLE timeout recovery retires notification callbacks before awaiting
link teardown. It clears replay caches with internal null values, filtered from
the public streams, without closing active typed subscriptions. New snapshot
getters therefore wait for current-session samples while existing subscribers
resume after recovery. Firmware-map callbacks use the same generation fence but
remain typed-only; they never enter the raw notification mirror.

## MMR read architecture

Consecutive MMR settings words can share one request, reducing transport round
trips without caching live settings. Address contiguity alone is insufficient:
validate every proposed group against single-word reads on real hardware before
coalescing it. Verified groups and firmware-specific exceptions live in
[`device-notes/de1.md`](device-notes/de1.md#multi-word-mmr-reads).

`UnifiedDe1MMR._mmrReadWords` uses the existing raw read path, with one to four
words per request. Each response word is decoded as signed little-endian int32
at `4 + 4 * wordIndex`, then given its field's `MMRItem.readScale` or boolean
conversion. Missing words throw rather than becoming zero/default values;
trailing frame bytes are ignored. Settings groups assert register contiguity.
Single-word getters and writes retain their existing decoding and framing.

`_firmwareMmrGate` serialises MMR operations across reads and writes: only one
operation owns the gate, including its response wait, retries and retry-settle
delay. Address-only response correlation cannot distinguish simultaneous
single-word and multi-word reads at the same start address; a padded single-word
reply could silently supply zero for another caller's second word. Response
header byte 0 is not a reliable word count (see the device notes), so length
matching is not a substitute for serialisation. Acquire the gate only at the raw
read/write boundary; permitted bodies must not nest MMR operations.

Firmware updates require exclusive ownership of the same gate. An active MMR
operation finishes before waiting firmware starts; waiting firmware takes
priority even over already queued MMR work. Once firmware owners finish or fail,
queued MMR work resumes one operation at a time in FIFO order. This preserves
firmware exclusivity without discarding settings requests.

Managed firmware diagnostics log elapsed stage boundaries from queue admission
through controller initialization, `onStart`, sleep, preflight and gate
acquisition. The governor attributes a firmware-only initialization timeout at
its readiness wait (`stage: initialization`) and pre-start resolution or
connection-generation failure at the controller boundary (`stage: controller`);
causes and original stacks are retained. Sleep, preflight, erase, upload and
verification failures retain their original causes and messages and are not
labelled as gate-acquisition failures. Typed cancellation is a single terminal
error without failure-stage logging. HTTP 200 admits the stream;
clients must consume its terminal `done` or `error` event. Transport-level hex
payload logging is suppressed for MMR writes because firmware image chunks share
that endpoint; the MMR layer still logs its own payloads at fine level.

Managed firmware map commands and image chunks explicitly disable transparent
BLE timeout recovery on their dispatches: an accepted write with an uncertain
acknowledgement must fail rather than be replayed. Both transport write APIs
otherwise permit at most one reconnect-and-retry per call. Ordinary settings
writes to the shared MMR endpoint retain that bounded recovery; the endpoint
alone does not identify firmware traffic. Serial dispatch is unchanged.

Raw writes in `unified_de1.raw.dart` use the default retry policy, including raw
firmware-map requests and image writes. They may reconnect and replay once after
a BLE timeout; the managed firmware no-replay guarantee does not cover them.
Raw firmware dispatch safety needs a separately scoped issue that preserves
ordinary settings recovery on the shared `writeToMMR` endpoint. See the
[policy rationale and validation limits](plans/archive/1103-firmware-write-replay/README.md).

### Firmware Update: Erase/Verify Poll Fallback

FWMapRequest erase and verification are separate requests. Erase uses
`FWToErase=1` with `FirstError=0`; verification uses `FWToErase=0` with
`FirstError=0xffffff`. The erase completion frame observed by the protocol is
`FWToErase=0`, `FWToMap=1`, and a zero first-error value. A verification
success is the terminal `0xfffffd` first-error value; a zero-offset verification
result (`0x000000`) is a terminal failure reported as `Firmware verification
failed at 0x000000`, not success. Because FWMap has no request identifier, a zero
erase acknowledgement observed after verify dispatch cannot be distinguished from
that failure; the uploader chooses the safe failure rather than allowing it to
succeed.

BLE notifications remain the primary completion signal. Some BLE connections do
not expose readable A009/FWMapRequest even though notifications work. After the
transport reports the characteristic unavailable, polling is disabled for that
connection rather than repeatedly issuing unsupported reads; the latch resets on
reconnect. Serial retains its fresh-read request path, and other transports
retain bounded polling fallback. Polling requires a post-dispatch,
stage-appropriate busy/pending observation before it accepts erase completion or
verification success. A poll-only device that completes before that brief frame
is observed may time out safely; terminal verification failures, including zero,
remain failures. The FWMap protocol has no request identifier, so a late frame
that is indistinguishable from a current frame cannot be perfectly correlated;
sequence fences only reject frames observed before dispatch and are not a
universal delayed-frame freshness guarantee.

The uploader validates size and, when the canonical DE1 marker is present,
header bounds before erase. Full-image safety caps are 512 KiB for the DE1/legacy
route and 960 KiB for the Bengle route, including every header, checksum, and
padding byte. Canonical DE1 headers additionally cap the declared body at 504 KiB
and retain the `image.length - 64` completeness lower bound. Unrecognized images
use the actual device route's full-image cap; header bytes never infer a family.
Manifest-backed managed artifacts receive the stricter validator in the firmware
service. The outer HTTP 16 MiB request-body limit remains unchanged. Header
readback after upload is not used:
the upstream [`de1_comms.tcl` firmware flow](https://github.com/decentespresso/de1app/blob/9f5eebb32db2b283a951887ffc4cda9c5edcdd81/de1plus/de1_comms.tcl#L993-L1150)
contains map requests and image writes but no established inactive-slot header
readback operation, and no destructive probe is introduced.

The HTTP handlers select DE1's verified coalesced groups and Bengle's individually
validated groups; the steam-purge/USB group stays sequential. Dart extension
dispatch is static, so the `De1SettingsSnapshots` extension remains the sequential
composition of individual getters for simulated, replay and interface-only
devices. Device-specific validation evidence lives in `doc/device-notes/`.
Serial DE1 devices use the same coalesced path and shared MMR framing; synthetic
serial transport coverage is not physical serial validation. Advanced snapshots
contain only the MMR fields; heater voltage and refill-kit setting retain their
existing local-state handling.

The decisions, measurements and verification limits for settings coalescing are
recorded in
[`plans/archive/1037-mmr-read-coalescing/README.md`](plans/archive/1037-mmr-read-coalescing/README.md).

## Terminal Lifecycle Teardown

`AppLifecycleObserver` treats `detached` and `didRequestAppExit()` as best-effort terminal events. It cancels its state subscriptions, awaits `ConnectionManager.shutdown()`, then disposes the plugin loader before the app-log upload service. Shutdown rejects new connection work, stops discovery and recovery sources, releases queued requests, waits for in-flight work, then disconnects the machine and scale in order while isolating cleanup failures. `paused` and `hidden` preserve active connections.

Android does not guarantee any Dart, activity, application, or Flutter-engine callback for Settings Force stop, SIGKILL, or other abrupt process death. Those paths can skip cleanup entirely and must not be described as supported. Decaid still pins `universal_ble` 2.2.6, whose Android `onDetachedFromEngine()` does not close active central GATT clients, so native engine-detach cleanup is not shipped with this lifecycle change.

During graceful shutdown, disabled scale power management uses the primary
scale's existing `TransportHandoffScale.disconnectForHandoff()` when available,
including retirement of an invalidated in-flight connection attempt and
deferred or quarantined retirement cleanup.
The normal Decent BLE `disconnect()` may send a power-off command, so it must
not serve as a transport-only shutdown in keep-on mode. Manual disconnects,
other power modes and auxiliary cleanup retain their existing behavior.

## Connection Flow

`ConnectionManager` supports four distinct connection policies, selected via
`ConnectionAttemptPolicy`:

### automatic `connect()`

Used by startup, machine recovery, and USB-attach recovery. Tries
remembered-machine quick-connect first. If that fails, scans for devices.
During the scan, preferred machines and scales are connected as they appear
(`connectPreferredDuringScan: true`). The scan stops early once all
preferences are satisfied (`stopScanAfterPreferredConnect: true`).
Preferred-scale watch and deferred scale scan handle the wake-after-connect
race. `ConnectionManager` also owns sleeping-to-awake recovery through its
machine snapshot listener and the same three-second deferred scale scan timer.
The callback revalidates the current primary slot, machine connection and power
mode before recovery. Wake-owned requests queued behind connection work recheck
those conditions and Bengle slot ownership when drained; stale requests complete
normally without a burst. Coalesced ordinary scale-only requests retain their
existing scan semantics. A supported preferred BLE watch re-arms on wake without
a competing burst; a failed watch retains the existing reconnect backoff. No preference,
serial/WiFi preference and unsupported watch platforms use settled scale-only
discovery. `De1StateManager` retains physical sleep/wake operations and expectation
marks, not recovery timing or transport policy. Bengle integrated-scale ownership
is unchanged. Rescheduling a pending preferred-scale timer on wake retains its
already-counted backoff tier; only a genuine recovery scan advances the following
fallback (5s -> 10s -> 20s, capped at 60s), not wake settling itself.

### explicit `scanAndConnect()`

Used by the launcher scan page, REST/WS scan commands (when `connect=true`),
and explicit retry buttons. Completes full discovery before policy runs
(`connectPreferredDuringScan: false`), never quick-connects, and never
stops early. Preserves occupied machine/scale slots. When discovery
produces ambiguity (multiple candidates for an unoccupied slot),
a `ConnectionSelectionSession` holds the immutable scan snapshot.
`selectMachine()` and `selectScale()` continue the session against the
session-owned canonical candidates — no new scan fires.

After a sleeping-to-awake transition, when the preferred scale is missing and
background ScaleWatch owns reacquisition, `ConnectionManager` protects the
watch for the existing three-second wake window. REST/WS explicit scans
(including discovery-only requests) coalesce into one deferred request rather
than pausing the watch. A successful scale reconnect or machine disconnect
drops that request; otherwise it runs after the window and any active
connection work. Machine recovery is never deferred by this scale lease. A
full `scanAndConnect()` from a native in-app scan control supersedes a
deferred discovery-only request, so lease deferral never downgrades it.

### opt-in explicit preferred primary scale reconnect

REST/WS `connectPreferredScaleEarly=true` with `connect=true` selects
`ConnectionAttemptPolicy.explicitPreferredScaleReconnect`; omitted/false retains
`explicitScan`. `quick` remains only a waiting control. Eligibility requires an
already-connected non-Bengle machine, resolved ownership with no pending
machine/selection work, an empty primary scale slot and a configured preferred
scale not reserved as auxiliary. Sleeping-scale restrictions apply. Automatic
startup, machine-first ordering and integrated-scale precedence do not change.

ScanOrchestrator latches one matching sighting and requests `stopScan()`, but
never connects in the sighting callback. It awaits `scanForDevices()` completion:
the BLE burst future settles after native stop and subscription/ownership
teardown. ScaleWatch is disarmed before acquisition, so successful teardown does
not resume a competing watch. DeviceController retains service failures in
ScanResult and tags BLE failures using the `BleDiscoveryService` ownership type,
not service-name strings. Once the shortcut requests stop, BLE service failures
or a still-active scanner abort that path without GATT; unrelated discovery
failures retain normal partial-failure semantics. If the early stop request
throws but the scan later finishes normally with BLE ownership released, the
existing full explicit-scan/post-scan policy runs and recovery is not latched.
Only a successful early stop retains the partial-scan eligibility recheck.
An unconfirmed shortcut teardown also blocks scale reacquisition, including
ScaleWatch's cached-device shortcut and automatic early scale sightings, until a
subsequent scan confirms teardown. This prevents the request's cleanup from
bypassing the safety gate; a confirmed retry restores normal reacquisition.
Eligibility, machine identity and request generation are rechecked before
connection. If ownership changes after stop, abort rather than connect from a
partial scan. Otherwise the existing scale phase connects without restarting
exhaustive discovery. Ineligible requests or no matching sighting keep full
explicit discovery and post-scan policy, including existing partial-service-failure
handling. Strict rejection applies only after shortcut activation or while a
previous shortcut teardown fault is latched. Queued/coalesced connect requests
preserve the opt-in.

Real-device beta validation remains required across Android stacks (especially
older devices) and BlueZ: capture Retry latency, native scan/GATT non-overlap,
GATT 133/timeouts and healthy subsequent scanner/ScaleWatch ownership. This
opt-in must not become the default without separate evidence and approval.

### `scaleOnly` / scale recovery

Triggered by the background scale watch, deferred scale scan, and queued
scale-only reconnect callers. Skips the machine phase entirely — a scale
can connect independently of the machine. If a selection session is active
with pending ambiguity, scale recovery is deferred to avoid racing with
the user's choice. Scales powered off while the machine is sleeping are
skipped to respect the radio-disconnect power mode. On Android, uses a
filtered scan to bypass background throttling.

With a preferred scale configured, scale-only recovery passes only the matching
candidate to scale policy, while preserving the full inventory and scan report.
Only the first matching candidate is passed; duplicate objects with the same
preferred ID must not become fallback picker alternatives after a failed connect.
An absent or failed preferred scale therefore retains the existing bounded
retries instead of opening a picker for an alternative. In the #1078 controlled
USB-loss test, that automatic picker cancelled retries and later blocked wake
recovery even after the USB HDS returned. This rule also covers adapter recovery's
scale-only path; explicit scans and no-preference selection are unchanged.

This is intentionally scoped to scale-only recovery. Full automatic startup and
machine-recovery scans retain their existing scale-picker policy, which can still
pause preferred-scale retries when only an alternative is discovered. Changing
that policy needs a separate decision and combined machine/scale recovery tests;
the #1078 controlled USB-loss fix does not establish that broader path as fixed.

### Phase lifecycle

`StatusPublisher` drives the `ConnectionStatus` stream with phases:
`idle` → `scanning` → `connectingMachine` → `connectingScale` → `ready`.

Errors transit through the status-publisher gatekeeper: transient errors
(most `ConnectionErrorKind` values) are stripped when the phase moves
into a clearing phase (`connectingMachine`, `connectingScale`, `ready`).
Sticky errors (`scanFailed`, `bluetoothPermissionDenied`) survive
transitions.

### Slot policy

Machine and scale are independently fillable. Occupied slots are never
replaced automatically by a scan. A missing slot auto-connects its
preferred device when found. Without a preferred ID, exactly one candidate
auto-connects; more than one produces ambiguity.

### Cancellation and superseding

`cancelActiveScan()` bumps the generation token, stops the scanner,
cancels any active selection session, discards any queued explicit
replacement, and clears pending ambiguity. An in-flight `_connectImpl`
detects the generation mismatch after `runScan` returns and skips policy.
`cancelSelectionSession()` finalises an already-completed scan as cancelled
without touching an in-flight scan.

Repeated explicit scan requests ("ReScan", stale-scan recovery, repeated
REST/UI calls) supersede the active scan and coalesce into a single
queued replacement. The superseded scan emits one cancelled report; the
replacement emits its normal report. If `cancelActiveScan()` fires while
a replacement is queued, the replacement is discarded and its waiting
callers complete cleanly.

Cancel (launcher) and route-back interception both route through
`cancelActiveScan()`. "View found devices" intentionally stops discovery
and proceeds with partial results — that is a different action, not
cancellation.

## Footgun #1: GATT-133 on Cold Boot

**Symptom:** `Unknown Error 133` on first connect after app restart. Second scan/connect succeeds normally.

**Root cause:** Android BLE stack (`BluetoothGatt.gattStatus = 133 = GATT_ERROR`) busy during connect init. Not a device problem — the `connect()` call itself fails before any characteristic I/O.

**Fix pattern:** `EarlyConnectWatcher` already retries; the 2nd attempt succeeds.

**Status:** The early-connect watcher handles this. Not a code bug — an Android BLE stack behavior.

## Footgun #2: Listener Stacking on Reconnect

**Symptom:** Duplicate WebSocket state messages, `currentSnapshot` emits duplicates.

**Root cause (fixed in PR #246):** `UnifiedDe1Transport.connect()` re-ran `_bleConnect()` → re-`subscribe()`d all characteristics without disconnecting first. `cancelWhenDisconnected` never fired, so listeners stacked → every notification delivered twice.

**Fix:** `CharSubscriptions` helper (cancel-before-replace per characteristic UUID). Unit-tested.

**Verification:** Cannot reproduce in unit/simulate. Rely on Crashlytics + `DuplicateBleSubscription` telemetry to confirm the path fires.

## Footgun #3: USB Charger Dedup

This behavior depends on DE1 firmware. See
[`device-notes/de1.md`](device-notes/de1.md#usb-charger-deduplication).

## Footgun #4: Watch Scan Silent Death (fork SafeScanner, Android scan timeout)

**Symptom:** background scale watch armed (`Background device watch started` in the log) but the preferred scale never auto-connects; a manual scan connects it immediately. No error anywhere.

**Root cause (three mechanisms; each leaves the watch armed while no scan results arrive):**
1. `SafeScanner`'s scan-frequency throttle (>5 starts/30s) silently swallows a start: the Dart call returns success while the real start is deferred via `handler.postDelayed`, and any `stopScan` in between cancels the deferral (`removeCallbacksAndMessages(null)`). Scan churn (bursts + watch pause/resume around machine reconnects) is the trigger.
2. Android fails a scan after a successful start (`onScanFailed`). At the pinned fork revision (`7c8b6f86`) `SafeScanner` clears its scanning flag, the plugin forwards the failure through Pigeon, and Dart exposes it as `UniversalBle.scanFailureStream`. Decaid does not consume that stream, so nothing reacts to the failure itself; the watch learns of it from its next `isScanning()` probe.
3. Android's scan timeout. `ScanManager.regularScanTimeout` moves an **unfiltered** scan that has run longer than `scan_timeout_millis` to `SCAN_MODE_OPPORTUNISTIC`: the scanner stays registered, the fork's `isScanning()` stays true, and results arrive only while some other app is scanning. A filtered scan is downgraded instead of silenced. The fork applies service-UUID, manufacturer-data and device-address filters at OS level, but not name filters (#1335). The watch therefore filters to the preferred scale's address when it has one, and otherwise scans unfiltered. The timeout counts from the app's scan start and a stop/start resets it. AOSP defaults are 30 minutes through Android 13 and 10 minutes from Android 14, and the value is a `DeviceConfig` flag (namespace `bluetooth`) that can differ per device.

**Field evidence for mechanism 3 (2026-12-02, Teclast M50 Mini on Android 14, Bookoo Mini Scale, DE1):** on the two wakes where the scale stayed off for longer than 5 minutes, the `advertisements[*].lastSeen` values in `GET /api/v1/diagnostics/ble` stopped about 5 minutes after `Background device watch started` (4m57s and 5m00s), with the watch still reported active and nothing logged; the scale stayed disconnected for another 6 and 9 minutes until a manual burst sighted it within 150ms. On the three wakes in the same log where the scale was powered on inside 5 minutes, the watch connected it within seconds. The timeout mechanism is read from AOSP source, and the tablet's own setting matches the observed value: `adb shell device_config get bluetooth scan_timeout_millis` returned `300000`. With the fix on the same tablet the same day: the watch restarted every 4 minutes (30-50ms between stop and start), a scale powered on 5m32s after the wake was sighted and connected 2.5s later, and a second watch heard advertisements for its whole 9m20s with no gap over 1s.

**Fix:** two guards in `UniversalBleDiscoveryService`. Both restart through `_restartWatchOrReportFailure`, so a failing restart reports on `deviceWatchFailures` and `ScaleWatch` activates the legacy backoff. The refresh and the silence restart stop the native scan first (`_recycleWatchScan`). If that stop fails, the watch reports one failure, drops its request and leaves scan ownership faulted: no scan starts while the previous one may still be registered, and the adapter off/on boundary is what resets ownership. The request is dropped so that boundary does not bring back a watch that `ScaleWatch` was already told is dead.
- `_armWatchRefresh` stops and restarts the watch scan every 4 minutes, inside the shortest scan timeout observed. The original 25-minute interval assumed the 30-minute default; against the 10-minute default it leaves the watch deaf from minute 10 to minute 25 of every cycle on Android 14 and later.
- `_armWatchLiveness` runs every 30s. It probes `UniversalBle.isScanning()`, which is false after a swallowed start and after `onScanFailed` (mechanisms 1 and 2), and it treats a scan that was hearing advertisements and then heard none for a whole probe interval as silenced (mechanism 3, wherever other BLE devices advertise in range). A scan that has heard nothing since it started is left alone: a quiet neighbourhood or a screen-off suspension is not evidence of death, and restarting on it would only churn the scanner. Probe errors fail open — an unprovable probe must not churn the session; ownership is re-checked after the await (a burst may have taken the session).

**Coverage limit:** `isScanning()` reflects SafeScanner's *host-side bookkeeping*, not adapter truth. The bookkeeping is false for mechanisms 1 and 2, so the probe catches both within one interval. Mechanism 3 leaves it true, because Android reports nothing when it demotes a scan: the silence check catches it within two probe intervals where there is ambient traffic, and it is otherwise bounded by the 4-minute refresh. A device with a shorter scan timeout and no BLE neighbours is still deaf for part of each cycle. Not done here: consuming `UniversalBle.scanFailureStream` to react to a failed scan at once.

**Field triage:** `ScaleWatch` logs sightings at INFO. `Background device watch started` with no `Preferred scale … sighted` → scan/screen problem (this footgun, or unfiltered-scan screen-off suspension). `sighted` with no connect → connect-path problem. To tell mechanism 3 apart, compare the `advertisements[*].lastSeen` values in `GET /api/v1/diagnostics/ble` with the watch start time: a cluster that ends a fixed interval after the start while `scan.nativeIsScanning` is true is the scan timeout, and `adb shell device_config get bluetooth scan_timeout_millis` reads that device's timeout directly. `Watch scan stopped hearing advertisements; restarting` (INFO) marks the silence guard firing; seeing it at a steady period means the device's scan timeout is shorter than the refresh interval.

**Watch diagnostics (#1334, INFO):** these lines separate the causes behind a watch that never sights the scale.
- `Watch scan filtered to preferred address <address>` or `Watch scan not address-filtered: <reason>` precedes each watch scan start (#1335). The address comes from the preferred scale ID: a Bluetooth address, or the address at the end of a plugin scale's `plugin:<plugin>:<driver>:<address>` ID. Any other ID (simulated, Wi-Fi, an Apple UUID) is not filtered and is never guessed at; the reason names it. An address filter replaces the watch's name prefix, because the fork moves a name-prefixed scan to its unfiltered software path. A sighting under the filter still goes through the normal plugin and native ownership arbitration. Changing the preferred scale while the watch is active restarts the scan on the new address. Burst scans are never address-filtered.
- `Scale watch started: app=<state>, preferred=<id>, cached=<state>` follows each watch scan start. `app` is the Flutter lifecycle state, so `paused` or `hidden` means Android may be suppressing an unfiltered background scan. `cached` is the connection state of the discovery cache's device for the preferred ID, or `none`. A plugin-backed preference (`plugin:<pluginId>:<driverId>:<physicalId>`) is matched against the physical BLE ID that advertisements and the cache use, so `preferredHeard` and the ignore lines below cover plugin scales too; the ignore lines name the physical ID.
- `Watch interval: advertisements=<n>, preferredHeard=<bool>` comes from the 30s liveness probe. It is logged for the first probe after each watch scan start and then only when whether anything was heard, or whether the preferred scale was heard, changes, so a long standby adds about one line per 4-minute refresh. Zero advertisements across intervals while backgrounded points at scan suppression; advertisements with `preferredHeard=false` mean the scan works but the scale is not advertising or not in range.
- `Ignoring preferred device <id>: <reason>` is logged once per reason per watch scan start, when discovery drops an observation of the preferred scale. A cached state other than `disconnected` here means the cache, not the scan, blocks reconnection.
- `OS scan start #<n> (owner: watch|burst)` and `OS scan stop (owner: ...)` wrap every native scan call. More than five starts in 30 seconds means `SafeScanner` throttling (mechanism 1) is likely.

## Decent Scale / HDS Profile Negotiation (#839)

**Symptom:** An original full-height Decent Scale connects and streams weight, then drops with Android GATT 133 during a periodic write; repeated disconnects shortly after the DE1 enters sleep.

**Root cause:** `DecentScale` mixed the shared Decent protocol with HDS-only behaviour — unconditional HDS SoftSleep (`0A 04`), a LED/status write every other 4s maintenance tick, and a trailing heartbeat byte of `01` on tare while heartbeat support is disabled.

**Design:** identity is evidence, capabilities control behaviour. `profile.dart` holds `DecentScaleIdentity`, `DecentScaleCapabilities`, and pure frame parsers; a connection starts conservative and only widens on positive protocol evidence.

- A `0x0A` status response or a 10-byte timestamped weight frame identifies an original Decent Scale (the timestamped variant adds power off and drops the unreliable command buffer).
- Only a valid `0x22` voltage response promotes to HDS, and that alone grants extended commands and power off, not SoftSleep. HDS firmware v2.5.8 introduced `0x22` but SoftSleep only arrived in v2.6.3, so a voltage probe is not evidence of SoftSleep.
- SoftSleep is gated separately on trustworthy modern firmware: HDS identity plus a decoded firmware version with major `>= 3`. HDS firmware before 3.0.1 does not report a version at all, so those scales use the shared display-off command while staying connected, rather than risk a `0A 04` they may not understand.
- Display off, HDS SoftSleep, power off and BLE disconnect are separate. `ScalePowerMode.displayOff` never disconnects a healthy Decent Scale: original, unknown and pre-modern HDS scales all use the shared `0A 00` display-off command and keep weighing.
- Unidentified scales stay conservative: shared weighing/tare/timer and shared display-off only, never `0A 04`, never power off.

**Rules that came out of this:**

- Maintenance is read-only. No periodic LED/status writes; notification age alone drives re-subscribe (12s) and disconnect (20s).
- No heartbeat subsystem at all; every heartbeat-control byte is `00`.
- Negotiation is unawaited so `connected` is still published promptly. Evidence is guarded by a profile-attempt token that is bound into the notification callback and re-armed on every connect and wake, so a late status/voltage frame after sleep, or a stale initialization attempt, cannot promote capabilities on a newer connection. Connection ownership uses a separate connection-attempt token: a superseded `onConnect()` returns before it can cancel the live transport listener or the maintenance loop.
- Nonessential writes (LED/status, SoftSleep, power off) tolerate transient failures while notifications are still arriving; tare/timer still fail loudly.
- Sleep never intentionally disconnects a healthy link. `displayOff` sends the shared `0A 00` command and retains the connection; proven HDS SoftSleep is attempted first and falls back to `0A 00` on failure. A failed display-off write is logged and the connection kept - only the transport watchdog tears down a genuinely dead link. Field report #874 showed the old disconnect-on-sleep policy churning a healthy original v1.1 scale after a 30-minute session.
- Wake restores the same physical connection: `0A 01` LED-on for display-off, `0A 04 00` plus `0A 01` for SoftSleep. Capabilities are re-established only on a genuinely new connection, never merely because the display was toggled.
- The 50ms duplicate write from the canonical de1app is applied only to profiles with the unreliable command buffer (7-byte weight frames).

**Firmware decode:** status byte 5 is decoded against `{0xFE: 1.0, 0x02: 1.1, 0x03: 1.2}` (the public `pydecentscale` client's table, consistent with the plan's `original-fw=0x02 -> fw=1.1` example). Only v1.0 needs the 50ms duplicate command; only v1.2 supports power off. A timestamped 10-byte weight frame independently proves v1.2+. An unrecognised marker stays conservative.

For modern HDS the same bytes 5-6 are a version: byte 5 is BCD (`majorTens << 4 | majorUnits`), byte 6 packs `minor << 4 | patch`. The low nibbles are raw 0-15, not decimal BCD digit pairs, so 3.1.14 legitimately arrives as `0x03 0x1E`. The 10-byte weight frame's `timestampMillis` is decisecond-resolution on the wire (`minute*600 + second*10 + decisecond`) and is scaled to milliseconds in the parser.

**Known gap:** the marker table comes from a third-party client, not from Decent firmware source. Sub-version labelling needs confirmation against the original full-height hardware before the duplicate/power-off gates are trusted in the field.

## Gone-Device Error Handling

`UniversalBleTransport._handleGattError()` catches `UniversalBleException` with gone-device codes:
`deviceNotFound`, `connectionTerminated`, `deviceDisconnected`, `unknownError`.

On hit: emits `disconnected`, drains the queue with typed `deviceDisconnected`, and throws `DeviceNotConnectedException`.

`characteristicNotFound` and `serviceNotFound` are ambiguous: a live peripheral
can omit an attribute, while a dead link can return the same error from a stale
cache. These codes throw `GattAttributeUnavailableException` and hand off to
`_probeAndDeclareIfDead()`, which asks the OS for the real link state.
`GattAttributeUnavailableException` extends `DeviceNotConnectedException`, so the lowest-level scale write
helpers that already catch `DeviceNotConnectedException` keep swallowing it: for a write, a stale-GATT
`characteristicNotFound` may still mean a dead link, and the asynchronous probe cannot retroactively change
the exception the caller already received.
Device implementations should still gate optional reads on `discoverServices()` rather than relying on the probe.
See [`device-notes/scales.md`](device-notes/scales.md#optional-gatt-attributes)
for the scale behavior that motivated this distinction.

The `isBenignFrameworkError()` filter in `crashlytics_error_filter.dart` suppresses these from `FlutterError.onError` — but scale-level catches at the write helper are defense-in-depth.

## Faulted Queue Recovery

Dart `Future.timeout()` does not cancel the native BLE Future. When a queued operation times out, universal_ble 2.2.1 faults that exact queue generation. The original caller receives `TimeoutException`; pending and newly submitted commands receive typed `operationCancelled` and are not dispatched.

`UniversalBleTransport._onOperationTimeout()` must never immediately clear this barrier. Recovery follows one of two safe paths:

1. Poll payload-free queue diagnostics. Once `activeOperations == 0`, clear the faulted generation with `clearQueueWithError(... operationCancelled)`; the next command creates a clean generation.
2. If the native operation is still unresolved after the 2-second grace period, request an unqueued `disconnect()`. Keep the queue faulted unless the native disconnect event confirms teardown; `UniversalBle.disconnect()` swallows timeout/failure, so its returned Future is not confirmation. The native event clears with `deviceDisconnected` and starts the normal reconnect cascade. If the queue is still unresolved afterwards, the disconnect is requested again after 4, 8, 16 and then every 32 seconds until the queue recovers or the transport is disposed. A single attempt is not enough: when the main isolate is blocked, the first attempt can time out without the link ever being released, and the device then stays listed as connected.

Device-independent queries do not follow either path. `UniversalBle.getConnectionState`, `isScanning`, `getSystemDevices` and `getBluetoothAvailabilityState` run on the shared `global` queue even with `QueueType.perDevice`, together with `startScan` and `stopScan`. One timed-out query used to fault that queue for the rest of the session, so every later scan failed. Call them through `BleNativeQuery`, which gives each query its own queue and clears it afterwards. `startScan` and `stopScan` have no queue timeout and stay ordered on `global`.

A queue can produce only one wrapper timeout per faulted generation; followers are cancelled rather than dispatched. Therefore the old "three consecutive operation timeouts" policy is invalid under 2.2.1. The bounded unresolved-operation grace period is now the dead-link policy. Recovery tasks and asynchronous OS probes carry the transport connection generation so late completion from an old connection cannot clear a replacement queue or emit stale state.

`operationCancelled` means local queue recovery, never physical disconnect. It is benign Crashlytics noise. `deviceDisconnected` remains reserved for a confirmed or forced physical disconnect. The legacy `Exception('Queue Cancelled')` string sentinel is not part of the 2.2.1 path.

## Stale Disconnect vs Queued GATT Work

`universal_ble` installs an automatic per-device queue drain (`UniversalBle._wireQueueDrain`) that disposes a device's queue on every raw `isConnected == false` connection update. Decaid runs `QueueType.perDevice` (`universal_ble_discovery_service.dart`), so that drain is keyed on the same id as every queued Decaid GATT call: `BleCommandQueue.clearQueue` removes the queue and `Queue.dispose` completes every pending caller with `deviceDisconnected`.

A platform can publish that update late for a link that a newer connection attempt already re-established. `UniversalBleTransport._confirmDisconnect()` already probes the OS link before publishing the domain disconnect, but that probe cannot run early enough to protect queued callers: the dependency drains them in the same stream dispatch, and the rejected caller then reaches `_handleGattError()`'s gone-device branch and reports `disconnected`. Suppressing that later state does not restore the cancelled callers, so the destructive action has to be fixed at its owner.

Decaid therefore pins `universal_ble` on the unreleased commit `9c50e12fcc33b061fe37e7037c69e44e30d96c79` (a merge of `tadelv/universal_ble` `main` into `tadelv/universal_ble` PR #24). It confirms the authoritative link state before draining and holds the device queue while that confirmation is in flight, so a genuine disconnect still cancels pending commands before the next one can dispatch. The hold is owned by the newest confirmation for that device: `connected` or `connecting` releases it, an inconclusive confirmation clears it, a queue created while the hold is live starts held, and a superseded confirmation can neither resume nor clear. Releasing a live-link hold resumes dispatch only once the active command has completed, so a confirmed stale disconnect cannot run two commands on the same device at once. Re-pin to a released tag once that change lands.

`test/universal_ble_transport_recovery_test.dart`, group `stale disconnect vs queued GATT work`, guards the Decaid side of that contract: a stale update must leave the in-flight and queued writes alive with the queue still `running`, confirming the stale update as connected must not dispatch the queued write while the in-flight write is still running, a genuine disconnect must still cancel exactly once and publish exactly one `disconnected`, and a genuine disconnect whose link probe is still pending must hold queued work instead of dispatching it.

## Stale Retirement Is Deferred Only For A Shared BLE Link

A stale connect attempt that a replacement connect superseded retires its own device instance once its source work settles. `ConnectionManager._retireMachine` / `_retireScale` defer that physical disconnect only when a same-link replacement exists: a different adopted instance, or a newer current attempt, with the same device ID and transport type. Deferral attaches retirement to the newer attempt, so the stale attempt does not disconnect a link the replacement is using. When the replacement settles, adoption discards the deferred retirement; failure or invalidation retires the link or transfers retirement to the next current replacement.

The current-attempt clause is limited to `TransportType.ble`. `UniversalBleTransport.disconnect()` runs `UniversalBle.disconnect(deviceId)` inside `BleLifecycleGate` keyed on the normalized device ID, so a stale instance's disconnect tears down any newer instance's link for that device. Serial closes only its own port handle and WiFi only its own socket, so deferring on those transports would strand the stale handle whenever the same-ID replacement fails before adopting; a stale serial or WiFi instance is therefore still retired while a same-ID replacement is mid-connect. The guard compares raw device IDs while the gate keys on `normalizeBleDeviceId`, so only a case-differing pair for one physical device could miss what the gate treats as one link; both instances carry the same platform string in practice.

`test/controllers/connection_manager_test.dart` guards both directions: a stale BLE attempt settling while a same-ID BLE replacement is still connecting must not issue the physical disconnect and the replacement must still succeed (fakes model one link per device ID), a failed same-link replacement must retire the deferred physical link, and a stale serial same-ID attempt must still retire its own link while the serial replacement succeeds.

## Plugin Connection Deadlines

A host-bound BLE plugin device connects in two phases. `PluginProtocolDevice.prepareConnection` establishes the physical BLE session and `PluginBleBinding` owns admission, claim reservation and `session.connect()` there; only then does the plugin's own `connect` handler run, and only then does `invocationTimeout` bound protocol startup and readiness.

The split exists because platform acquisition and recovery are transport policy: a slow Android connect, a BlueZ cache-refresh retry, or an MTU negotiation can legitimately outlive any budget a plugin timeout would pick, and killing them there reports a healthy recovery as a plugin failure. Raising the plugin timeout instead would only move the same ownership error and weaken the bound on a stalled plugin, so the phases stay separate. Cancellation or disposal in either phase must settle without publishing `connected` and must retire the physical session the attempt prepared, even when the logical session was already cleared.

A plugin that creates a first-packet readiness promise must attach its own rejection handler when it creates it. Startup can fail before that promise is awaited, and a later disconnect or silence watchdog would otherwise reject an unobserved promise. The Bookoo reference plugin and `scripts/test_bookoo_readiness_rejection.mjs` show the pattern and its regression.

## Plugin Peer Verification (#1407)

Shared `ffff` is not positive machine evidence, despite also being the DE1
advertisement identifier. `PluginBleRegistry` keeps recognised machine names
(DE1, Bengle, nRF5x) and normalized `a000` native, but when an advertisement
carries `ffff` only drivers with a matching name predicate are eligible; a
service-only `ffff` matcher must not claim it. Normal conflict handling still
applies among eligible drivers.

`PluginBleSession.connect()` verifies the connected peer before granting GATT
authority: the session stays `connecting` while the host calls
`transport.discoverServices()` under its own bounded deadline, independent of
`invocationTimeout`. Any normalized `a000`, malformed UUID, empty list, GAP/GATT
(1800/1801)-only inventory, discovery error, timeout, link loss or revocation
rejects the session. The verified list is stored per session and returned by
the plugin's existing `discoverServices` call rather than calling the transport
again, so plugin code cannot trigger a BlueZ maintenance reconnect after
authority is granted. There is no cross-connection verdict cache.

Rejected sessions retire without plugin connect or cleanup authority. Protocol
cleanup authority is granted only when the exact session was handed off to the
plugin connect handler; an abandoned verified session gets none. Direct
adapter disposal aborts its exact prepared domain session through an internal
binding callback instead of waiting for blocked native preparation, so disposal
returns promptly while the physical claim stays held until confirmed teardown
and queue drain. Pre-handoff sessions have no JavaScript session record or
cleanup authority, so they emit no plugin terminal callback that could postpone
the generation fence; an already-started native verification operation may
settle, but stale verification cannot start further BlueZ recovery or grant
authority. The physical
claim keeps using the existing confirmed-teardown release, so a timeout alone
never allows overlapping native and plugin access. Confirmed teardown
invalidates the current connection generation before waiting for the lifecycle
gate, so a pending Linux BlueZ service recovery cancels before its reconnect
while the teardown still waits for the native disconnected confirmation and
drained queue. `PluginBleSession` also independently rejects normalized `a000`
at the GATT operation boundary for reads, writes, subscriptions and cleanup,
without restricting the native transport.

## BLE Scanning

- Device discovery uses unfiltered scans with name-based matching (`DeviceMatcher`).
- Service verification during `onConnect()` via `BleServiceIdentifier`.
- `ScanStateGuardian` guards against overlapping scans and tracks adapter state.
- `ScanOrchestrator` manages single-scan lifecycle.
- Discovery owns cache state, not native connection teardown. Duplicate advertisements preserve unknown, discovered, connecting, and disconnecting devices. A connected cache entry is replaced only after identity-fenced Dart and native rechecks confirm it is stale; the final identity/Dart recheck runs after the last native probe with no await before cache removal. Replacement never calls native disconnect.
- Cache disconnect listeners are device-instance-fenced so an older generation cannot evict its replacement.

## Sleep From NeedsWater (Refill State)

This behavior is firmware-specific. See
[`device-notes/de1.md`](device-notes/de1.md#sleep-from-refill-state).

## Comms-Layer Patterns

An awake Decent Scale connection requires a recognised FFF4 status or weight frame after subscription and a status request. Two seconds of silence triggers one immediate re-subscribe and status request; a second silent window tears down the transport without sending the physical power-off command so ConnectionManager owns the next reconnect. A deliberately sleeping reconnect only restores the subscription while remaining dark and defers the same readiness probe until wake.

Acaia parsing is frame-bounded. Payload lengths above 64 bytes and impossible lengths for known settings or weight events trigger header resynchronization; complete unsupported frames are consumed whole so embedded `EF DD` bytes cannot become top-level frames. Only accepted settings, weight, or timer frames refresh liveness. Event 11 selector 5 carries weight, while selector 7 is timer data. Connection readiness requires a decoded valid weight rather than an arbitrary notification.

AtomHeart Eclair uses service `B905EAEA-2E63-0E04-7582-7913F10D8F81`, data/status characteristic `AD736C5F-BBC9-1F96-D304-CB5D5F41E160`, and command characteristic `4F9A45BA-8E1B-4E07-E157-0814D393B968`. Its connection remains `connecting` until a valid checksummed `0x57` weight frame arrives. Silence for 800 ms resets the notification subscription at most twice; a third silent window tears down the transport so ConnectionManager owns recovery. Timer reset/start/stop commands are `520101`, `530101`, and `450101`; tare remains `540101`.

Eclair battery notifications use the command characteristic. Current firmware sends the 3-byte frame `42 <level> <xor>`, while legacy firmware may send the 5-byte frame `42 <level> <reserved> <reserved> <xor>`. In both forms, the XOR covers every payload byte between the header and checksum, and the first payload byte is the battery percentage from 0 through 100.

A readiness gate that only reports "timed out" cannot be diagnosed from a user log. The Eclair connect timeout names how many notifications arrived and the last frame that failed validation, which separates a dead subscription (zero notifications, a CCCD or GATT problem) from a frame format the parser rejects (notifications arriving, none accepted). Issue #629 was closed without a root cause for want of exactly that distinction.

A characteristic advertises write-with-response, write-without-response, or both, and the requested type must match. CoreBluetooth rejects a mismatch locally, before any radio traffic: universal_ble surfaces `characteristicDoesNotSupportWrite` or `characteristicDoesNotSupportWriteWithoutResponse` in single-digit milliseconds. The Eclair command characteristic is write-with-response only on current firmware, so every `540101` tare issued as write-without-response failed instantly (issue #780). `AtomheartScale` therefore issues its commands with response; the device contract belongs at the caller.

The two ATT write procedures are not equivalent, so the transport never substitutes one for the other freely. A write request is acknowledged and has a server error path; a write command is not and does not. `UniversalBleTransport.write` retries in one direction only: a write the caller asked to send unacknowledged that the platform rejects for its property is retried once with response, which adds an acknowledgement the caller did not ask for but never removes one it did. A rejected write-with-response is surfaced as-is, never downgraded.

The retry cannot duplicate a command. Darwin, Android, and Windows all validate the requested property against the GATT database and return the error before dispatching anything to the radio, so a rejected write never reached the device. BlueZ does not report these codes at all and never enters the retry path. A write that the platform accepts is issued exactly once, with the property the caller asked for.

`_handleGattError` must log before it rethrows. An unmapped `UniversalBleException` used to escape silently, which is why #780 reached the tracker as a bare HTTP 500 with no cause anywhere in the log. REST handlers that turn an exception into a 500 body must log it too; a response body the user never sees is not evidence.

The Eclair weight frame is fixed at exactly 10 bytes: `0x57` header, four little-endian weight bytes in milligrams, four timer bytes, and one XOR checksum over bytes 1 to 8. Accept only that exact width. A shorter frame makes the last payload byte double as the checksum, so `57 00 00 00 00 00 00 00 00` would otherwise XOR-validate as a zero-weight snapshot and satisfy the readiness gate.

Scale maintenance uses self-scheduling one-shot timers and owns each asynchronous operation before scheduling another cycle. Do not perform asynchronous BLE writes directly from `Timer.periodic`; that permits overlap and leaves failures unowned. Decent notification recovery remains single-flight across connection generations, so reconnect waits for an unresolved prior subscription operation.

Three reusable idioms from the comms-harden effort:

1. **Tracked-latest over `Rx.combineLatest`** — for single-writer derived state, capture each stream's latest value into a field and route everything through one `_computeStatus()` method. Avoids hidden reentrancy.

2. **Queue-with-coalesce** for concurrent ops of the same kind — one shared `Completer`, drain in the `finally` of the in-flight op (see `scaleOnly` reconnect in `ConnectionManager`). Cleaner than mutex + retry.

3. **Generation token + cancellable Timer/Completer** for debounce-across-disconnect races — bump the generation in the disconnect path, capture it in the debounce closure, bail if it changed when the timer fires (see `De1Controller._shotSettingsDebounce`).

## Troubleshooting

| Symptom | First place to look |
|---------|---------------------|
| GATT-133 on first connect, works on retry | `EarlyConnectWatcher` — 2nd attempt should succeed. |
| Duplicate state messages | Listener stacking. Check `CharSubscriptions` is cancel-before-replace. |
| Scale write exceptions escaping to framework | Scale write path missing `DeviceNotConnectedException` catch. Add at `_writeCommand` / `_safeWrite`. |
| BLE scan overlaps | `ScanStateGuardian` — check adapter state tracking. |
| `TimeoutException` in `universal_ble/queue.dart` | Queue generation must stay faulted until the native Future settles or a native event confirms disconnect; a disconnect request timing out is not confirmation. May relate to zombie-link (#431) or concurrent BLE write contention (#423). |
| `PlatformException: Location services required` | Android location permissions not granted. Onboarding check or troubleshooting wizard (#125/#126). |

## Android USB Attach Recovery

`SerialServiceAndroid` implements the optional `DeviceAttachNotifier`
capability. Attach events are non-replaying hints and may carry incomplete
metadata; serial scanning and detection remain the support filter. Android can
broadcast attach before the CDC interface is usable, so
`AttachReconnectCoordinator` coalesces bursts and waits a configurable 500 ms
before acting.

A second optional capability, `UsbAttachProbe`, lets the originating serial
service positively identify and connect the specifically attached USB device.
`SerialServiceAndroid.connectAttachedMachine` correlates the event with a
newly listed USB device (stable-ID match when Android supplied one, otherwise
only devices not already connected), runs the existing serial admission and
`_detectDevice` logic, and connects only supported `De1Interface` machines.
Scales, sensors, debug ports, and arbitrary USB devices are rejected with
full transport cleanup. The typed result distinguishes connected / nothing
supported / detected-but-failed, plus "probe unavailable" when the
originating service lacks the capability — which falls back to the legacy
preferred-machine connect policy.

The central distinction: preferred-machine policy controls passive automatic
discovery; physically attaching a supported USB machine is explicit connection
intent. On a probe-capable scanner, `ConnectionManager` runs the probe ahead of
any preferred-machine scan — no preference, a stale BLE preference, another
USB preference, or a simulated preference are all overridden by the attached
machine, and the machine's USB ID becomes the preferred machine only after a
successful connection and adoption. Unsupported attachments change nothing;
failed attachments preserve the previous preference and return control to the
existing preferred-machine recovery policy (or surface the normal connection
failure). A connected machine is never replaced.

USB intent is latched on the attach event, before the 500 ms settle delay, and
automatic preferred-machine selection is paused while latched:
`AttachReconnectCoordinator.onLatched` cancels the machine reconnect timer and
supersedes an in-flight automatic/adapter-recovery attempt (generation bump +
`stopScan`). Automatic connects are refused at `connectMachine` and deferred at
`_executeConnect` while latched; explicit direct connects, explicit scans, and
scale-only work are untouched. The `_activeAutomaticMachineAttempt` gate
requires an active `_isConnecting` operation with automatic/adapter-recovery
intent, so the sticky default status intent cannot misclassify a direct REST or
picker connect. A machine connected by the superseded attempt inside the
settle window is released through the intentional `disconnectMachine()` path
(both the tracked-connect and remembered quick-connect routes) before the
queued probe runs, so a BLE connect that finishes mid-window cannot win.
`_shouldAttemptAttachReconnect` treats that transient machine as
not-established so settle expiry queues the attach instead of skipping it. A
single completion helper clears the latch, consumes the supersession marker,
and resumes whatever the latch interrupted — replaying a deferred automatic
connect or re-arming recovery.

Startup ordering matters: `ConnectionManager` (and the coordinator
subscription) is constructed before onboarding initializes `DeviceController`,
and `DeviceController` subscribes to each service's attach stream before
awaiting its `initialize()`. `SerialServiceAndroid.initialize()` therefore
emits one metadata-free startup hint for a non-empty enumeration, and the hint
flows through the existing latch → settle → probe → adopt path before the
onboarding scan step calls `connect()`.

Attach attempts never run in parallel with another connect. An attach arriving
while an automatic/recovery connect is in flight supersedes that scan via the
existing generation mechanism and runs one coalesced probe as soon as the
ownership releases; explicit user scans and scale-only connects are waited
out. No BLE, Wi-Fi, simulated-device, or scale-only behavior exposes attach
events.

## Quick Connect

`tryQuickConnect` on `UniversalBleDiscoveryService` connects to a known
device by ID without scanning. GATT-133 (cold-boot Android, Teclast) is
handled by a single retry with a 1s delay inside `_connectWithRetry`:

```
await device.onConnect().timeout(10s)
  catch BleConnectException:
    wait 1s
    disconnect
    await device.onConnect().timeout(10s)  // one retry only
```

If both attempts fail, `tryQuickConnect` returns null and the scan fallback
runs. The `EarlyConnectWatcher` does its own retry during the scan.

On Apple (iOS/macOS), `getSystemDevices` is used to find the peripheral in
the system cache. If not cached, returns null immediately (no timeout waste).
A system-connected Apple peripheral must still go through `connect()` so
`universal_ble` attaches its native callbacks and CoreBluetooth delegate.
This call is idempotent for an existing link and does not start a second
physical connection. On Android/Linux/Windows, direct
`UniversalBle.connect(deviceId)` works.

The identity check happens during `onConnect()` — for machines, `v13Model`
is read and compared against the expected `DeviceImplementation`.

### Cross-listener ordering after adopt (PR #746)

`De1Controller.adoptDevice()` emits exactly one event on the `de1` stream
when replacing an already-connected device — no interim null — so
`DisconnectSupervisor` has nothing to misread as a disconnect. Do not
"flush" the supervisor with a fresh `de1.firstWhere(...)` subscription
instead: the `de1` stream is a default-async `BehaviorSubject` (async
broadcast), and Dart gives no delivery-ordering guarantee across
independently scheduled listeners, so the fresh subscription can see the
new device while the supervisor's own listener still has the earlier
value queued. When a caller must know the supervisor has caught up
(e.g. `_tryQuickConnectMachine` reading `_machineConnected` right after
adopt), use `DisconnectSupervisor.waitForMachine(deviceId)` — it resolves
from inside the supervisor's own pre-existing listener, so ordering is
correct by construction.

## DE1 MMR model mapping (`DecentMachineModel`)

See [`device-notes/de1.md`](device-notes/de1.md#mmr-model-mapping).

## Focused Tests

```sh
flutter test test/services/ble/
flutter test test/controllers/connection/
```

## Profile Upload Safety

See [`device-notes/de1.md`](device-notes/de1.md#profile-upload-safety).

## Plugin BLE Binding (#809 Checkpoint)

Bookoo's opt-in JS reference lives under `examples/plugins/bookoo-mini.reaplugin`.
Shared native/plugin byte fixtures are in `test/helpers/bookoo_packets.dart`.
The driver's valid-packet silence deadline is two seconds, a provisional protocol
health policy pending hardware cadence measurements, not a native GATT timeout.

Notification provenance is captured before JS dispatch. An optional opaque token
round-trips through the callback and publication; host validation supplies the
Scale timestamp. Four-event/100 ms trace tests reproduced collapsed timestamps
without it. Keep the two-second expiry aligned with shot freshness, retain bounded
session ownership, and measure arrival delay separately from timestamp quality.

`PluginBleBinding` reserves the physical ID before transport creation and owns a
fresh `PluginBleSession` per connect. Factory metadata has no mutable publication
target: all publication and GATT closures capture a session capability. Do not
move those closures onto a persistent factory object when adding Scale protocols.

Expose the domain session only after `PluginBleSession.connect()` succeeds. Android
GATT-133 can emit a disconnect event before the native connect Future reports its
error; exposing the domain session earlier lets terminal cleanup cancel the domain
connect and masks the actionable BLE error as `stale_session`. The Scale debug view
owns connect failures and lets the user retry the same binding without rescanning.

Retirement and native teardown are different boundaries. The session fences normal
operations immediately, permits only bounded cleanup reads/writes, then awaits
`disconnectConfirmed`. If confirmation times out, retain the physical claim. A
caller-facing timeout must never imply that the native link has closed.
`BleAdmissionTransport` applies the same physical exclusion to native candidates;
discarding a candidate which never reserved ownership must not disconnect another
owner's link.

Plugin arbitration uses the native cache's identity-fenced eviction and adoption
helpers. Cache eviction never disconnects a native candidate. Plugin candidate
retirement rechecks binding occupancy and physical claims after asynchronous
listener cancellation; active or unconfirmed-teardown bindings remain owned.

Discovery records whole observations before its native empty-name gate. System
metadata is incomplete; it cannot erase complete advertisements. Observations
arriving during async candidate creation are replayed and admission rechecks the
current registry/evidence. Watch filter changes use the existing scan owner rather
than a second scanner. Initial loader settlement gates native fallback.

Every scan-generation advance also resets evidence, observations, ownership
decisions, and queued observation work. Watch stop and adapter recovery are
generation boundaries too; otherwise fresh Apple quick-connect system evidence
is rejected by the previous cache generation.

A preferred plugin scale sighted by `ScaleWatch` uses a single-use handover claim.
The claim retains only that physical identity, plugin registry revision, driver
runtime generation, adapter generation and advertisement evidence across the
watch stop; plugin admission still checks current registry and runtime ownership
before consuming it. Foreground scans, plugin changes, adapter shutdown,
cancellation and disposal invalidate the claim. Failed watch connects use bounded
retry delays so sightings cannot churn Android scan ownership. Native candidates
and auxiliary scale reservations do not use this seam.

Real-JS integration fixtures are in `test/plugins/plugin_manager_ble_test.dart`,
`plugin_ble_native_bridge_test.dart`, and `plugin_ble_sensor_api_test.dart`. The
last drives actual HTTP/WebSocket clients through DeviceController, SensorController,
the JS bridge, and a fake GATT edge. Native bridge coverage uses
UniversalBleTransport to prove CCCD reset and write-property error behavior.
These checks do not replace hardware or Scale timing acceptance.
## Skale firmware metadata

Skale exposes its revision through the standard Device Information Service
Firmware Revision String (`0x180A` / `0x2A26`). Treat it as opaque,
connected-session metadata such as `R029`: discover the optional service before
reading, decode strict UTF-8, ignore empty/malformed values and read failures,
and fence the result by connection generation so a late read cannot repopulate
metadata after disconnect or reconnect.

Atomax does not publish a firmware update contract, so Decaid displays the
revision only and does not infer update availability or implement Skale DFU.

Skale battery metadata uses the standard Battery Service (`0x180F`) and Battery
Level characteristic (`0x2A19`). The value is optional device-reported metadata:
only one-byte values from 0 through 100 are accepted. Failed, empty, malformed,
or out-of-range reads clear the current value and do not fail the connection.
Reads run on connect and on an injected 30-minute timer, with a single in-flight
read and connection-generation fencing to prevent stale values after disconnect
or reconnect. Historical de1app evidence reports fixed `100%` values on some
Atomax firmware generations, while the observed R029 unit reports changing
values, so the app must preserve the device value rather than manufacture a
fallback percentage.

## Keeping Notes Fresh

Add lessons that would have saved debugging time: new footguns, thread-safety constraints, connection-lifecycle changes, non-obvious symptoms, and cross-transport dependencies. Prune stale claims. Prefer fewer, sharper notes over long background.


## Desktop serial worker ownership

Desktop serial uses one reader and one FIFO writer isolate per open port.
`SerialWriter` copies admitted commands and bounds pending work to 32 requests /
64 KiB; the worker owns native writes, drain polling and platform pacing. A write
future covers the complete sequence. Shutdown rejects new writes and joins both
workers before closing the shared native handle; only dispose frees it.

The libserialport reader must provide an awaited `close()` that finishes after
worker exit. Its constructor accepts only `1..0xfffffffe` milliseconds: zero
disables native timeouts, `0xffffffff` is reserved on Windows, and larger Dart
integers can wrap during FFI conversion. Killing an isolate or merely calling
subscription cancellation is not a native-I/O lifetime barrier. Reader
pause/resume must join the old worker before starting another. Desktop
connect/disconnect/dispose serialize through the transport's lifecycle future;
reader callbacks are checked against the currently owned reader.

Linux physical testing found that closing a serial endpoint after a failed write
can block while the driver drains unsent bytes. Shutdown flushes remaining output
and performs close off the UI isolate, after the workers have exited. The normal
write path keeps the existing bounded drain and Linux/macOS pacing. Native
loopback regression commands are in `tool/serial_test/README.md`; PTYs do not
reproduce all USB driver behavior.
