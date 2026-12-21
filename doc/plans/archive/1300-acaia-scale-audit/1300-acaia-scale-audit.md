# Issue 1300 — Acaia scale audit and plan

Status: plan only. No code has changed. Written 2026-12-06 against `main` at `68147977`.
Recommended decisions are in section 7 and await maintainer confirmation. Filed as #1334–#1337
on 2026-12-06.

Scope: why a preferred Acaia scale does not reconnect after the machine wakes (#1300), and a
review of `AcaiaScale` (`lib/src/models/device/impl/acaia/acaia_scale.dart`) against de1app and
other open-source Acaia implementations.

## 1. Summary

- **#1300 is most likely not an Acaia protocol bug.** The evidence points at Android BLE scanning
  while Decaid is not the foreground app. The Android filtered-scan path added for #107 was deleted
  with the flutter_blue_plus discovery service in `fa1c0c96` (2026-06-16). Both the universal_ble
  burst scan and the background scale watch now run unfiltered, which Android throttles for
  background apps. The same mechanism is described in open issue #1006 (Android 10, Bookoo,
  external browser). The root cause is not proven: the log is truncated before the sleep, and
  the foreground state before the restart is not recorded.
- **Decaid's reconnect strategy also differs from de1app.** de1app keeps an Acaia connected through
  machine sleep, and on wake it connects directly to the saved address without a scan sighting.
  Decaid disconnects on sleep by default and depends entirely on a scan sighting to reconnect.
- **The protocol review found several smaller correctness gaps** that are independent of #1300:
  ounce mode is read as grams, inbound checksums are not checked, scale error weights are treated
  as real weights, legacy scales have no stall watchdog, the heartbeat cadence drifts, timer
  commands are no-ops, and the Cinco, Umbra and Pyxis Black (2025) are not recognised.

## 2. Sources reviewed

These were used as protocol documentation only. Do not copy code from the GPL or AGPL sources
into Decaid without a licence-compatibility decision.

| Source | Revision | Licence | Notes |
|---|---|---|---|
| Decaid `AcaiaScale` and connection stack | `68147977` | project | Subject of the audit |
| de1app `de1plus/bluetooth.tcl`, `device_scale.tcl`, `binary.tcl` | `21cd6ae8` | GPL | Production reference for Decent tablets |
| Artisan `src/artisanlib/acaia.py` | `40f8f28` (2026-12-03) | AGPL-3 | Most complete open implementation: scale classes, units, error weights, CRC, Umbra, Pyxis Black 2025 |
| zweckj/aioacaia (Home Assistant) | `0d54217` (2026-11-10) | MIT | Checksum validation, record-chain parsing, 15 s reconnect delay, 1 s keep-alive on new-style scales |
| graphefruit/Beanconqueror `src/classes/devices/acaia` | `bbe43f4` (2026-12-02) | GPL-3 | Re-identifies on stalls instead of disconnecting; MTU 247 on Android |
| beat843796/acaia-lunar-ble | `eea7e7c` (2026-04-04) | MIT | Lunar 2021 (AL008) only; 2.75 s heartbeat; write without response |
| tatemazer/AcaiaArduinoBLE | `9c6c344` (2026-08-27) | MIT | 2.75 s heartbeat, 5 s stall timeout, packet lengths per firmware |
| kstam/esp-arduino-ble-scales | `574151e` | MIT | Skimmed only |
| lucapinello/pyacaia, bpowers/btscale | `ffe76bd`, `69d4ae6` | AGPL-3, ISC | Cloned but not reviewed in depth; superseded by Artisan and aioacaia |
| tadelv/universal_ble (pinned fork) | `7c8b6f8` | BSD | Android GATT close-on-disconnect behaviour |
| acaia/acaia_sdk_android, acaia/acaia_sdk_ios | 2022 | proprietary | Public README and headers only. Binaries not inspected: the licence forbids reverse engineering. |

Public facts from the official SDKs: they support the Pearl, Lunar, Pearl S, Cinco and Pyxis;
they stream weight at about 5 Hz; they offer tare and timer start, stop and pause; and
`AcaiaManager` has an `enableBackgroundRecovery` flag.

## 3. Issue 1300 analysis

### Evidence

The report is from Decaid 0.9.3 on Android 10 (custom GSI ROM) with a Pearl 2021
(`PEARL-37B72C`). Writes to the `49535343-…` service confirm it uses the modern protocol. Log gist:
`eb5d2da3d9eb6b8d668b360509ebfc18`. The log is cut to its last 488 KB, starting at 12:10, so the
sleep-time disconnect is not in it.

| Time | Event |
|---|---|
| 13:48:57.19 | The skin wakes the machine (`PUT /machine/state/idle`). A post-wake preferred-scale lease is taken. |
| 13:48:57.39 | A fresh background watch scan starts (`prefix: null`) and arms. There are no scan errors. |
| 13:48:57–13:49:10 | No scale sighting for 13 s. |
| 13:49:10 | Decaid restarts (the user killed it). |
| 13:49:18.86 | The DE1 quick-connects. |
| 13:49:19.34 → 13:49:20.06 | The watch arms and sights the Pearl within 0.7 s. It connects at 13:49:23. |
| 13:50:48 | `App foreground state changed: false`. The skin client keeps polling and posting wakelocks, so the skin is not running inside Decaid. |
| 13:53:03.80 | The Pearl disconnects "unexpectedly" while the machine is idle. A pending write fails 0.6 s later with `deviceDisconnected`. The watch re-arms and sights nothing up to the end of the log (13:56:39). Decaid is not in the foreground. |

### What the code does

- On sleep with the default `ScalePowerMode.disconnect`, `De1StateManager` disconnects the scale
  (`lib/src/controllers/de1_state_manager.dart:585-589`).
- On wake, reconnection goes `ConnectionManager._ensureScaleReacquisition` → `ScaleWatch.arm`. The
  watch connects only when `deviceStream` emits the preferred scale
  (`lib/src/controllers/connection/scale_watch.dart:218-226`).
- The watch scan is fully unfiltered: no name prefix and `withServices: []`
  (`lib/src/services/universal_ble_discovery_service.dart:522-534`). The burst scan is too
  (`scanForDevices` ignores its `filter` argument and uses `ScanFilter(withServices: [])`).
- `DeviceMatcher.serviceUuidsFor` and `AcaiaScale.advertisedServiceUuids` have no callers.
  `52151707` (#107) added them for a filtered Android background scan in
  `BluePlusDiscoveryService`. `fa1c0c96` deleted that service.
- universal_ble closes the GATT client on a remote disconnect and on an explicit disconnect
  (`UniversalBlePlugin.kt` `cleanConnection` and `onConnectionStateChange`). A leaked Android GATT
  client is therefore unlikely, though a `GATT_CLOSE_FAILED` path exists.
- The watch already recycles its scan every 4 min (the opportunistic-downgrade guard) and restarts
  after 30 s of silence. A stale OS scan is unlikely.
- de1app, for comparison: on sleep it calls `scale_disable_lcd` and leaves an Acaia connected. On
  wake it calls `ble_connect_to_scale`, which issues `ble connect <saved address>` directly with no
  scan sighting (`binary.tcl:2096-2103`, `bluetooth.tcl:2280-2345`). It also reconnects when an
  espresso shot starts.

### Hypotheses, most to least likely

1. **Background scan suppression on Android (shared with #1006).** Streamline runs outside Decaid,
   so Decaid is in the background and its unfiltered scan receives no advertisements. Restarting
   brings Decaid to the foreground, which would explain why a restart always fixes it. Check:
   reproduce with the skin in an external browser, Android 10–11, and the default power mode; read
   the watch advertisement counter while Decaid is in the background.
2. **A stale cached `AcaiaScale` suppresses re-sightings.** `_processBleObservation` ignores an
   existing device whose state is `connecting`, `disconnecting` or `null`, or `connected` while the
   native link is still up (`universal_ble_discovery_service.dart:1219-1229`). If an Acaia
   instance stays in one of those states, the watch can never fire. Check: log the cached device
   state when the watch arms and on each ignored observation.
3. **Android scan-start throttling** (more than 5 `startScan` calls in 30 s fails silently and shows
   only in logcat), caused by watch pause, resume and refresh churn around wake. Check: count
   `startScan` calls in a window and capture logcat for `scanning too frequently`.
4. **Scale-side behaviour after a disconnect.** aioacaia waits 15 s after a disconnect before it
   reconnects, with no rationale recorded. Check: a Bluetooth capture on the reporter's scale
   (section 6).

## 4. Protocol review findings

The baseline is `acaia_scale.dart` at `68147977`. Severity ratings are mine.

| # | Finding | Decaid | References | Impact | Severity |
|---|---|---|---|---|---|
| P1 | The weight unit is ignored. | `_decodeWeight` (`:693`) | Artisan converts oz and kg to grams using status byte 2 (`UNIT.OZ = 5`). aioacaia, Beanconqueror and acaia-lunar-ble record the unit. | A scale set to ounces reports values about 28x too small. Stop-at-weight never fires and shot weights are wrong. | High |
| P2 | Inbound checksums are not validated. | `_parseNotification` | Artisan and aioacaia check the even and odd sums. | Corrupt frames can produce weight spikes. The resync heuristics stand in for a cheap integrity check. | Medium |
| P3 | Error weight types are treated as real weights. | `_decodeWeight` checks only `0x02` | Artisan: bits 2–7 of byte 5 carry the type (overweight sentinel 10300, ER303, underload). | Error sentinels feed stop-at-weight and flow. | Medium |
| P4 | Legacy (`1820`/`2a80`) scales have no stall watchdog. | `:305` (modern protocol only) | AcaiaArduinoBLE has a 5 s timeout on every type. Beanconqueror revives a stall by re-identifying. | A silent legacy link stays "connected" with frozen weight. | Medium |
| P5 | The heartbeat cadence drifts. It is scheduled 3 s after the previous write completes. | `:308-320` | de1app: 2 s. acaia-lunar-ble and AcaiaArduinoBLE: 2.75 s ("must be ~3 s"). aioacaia: 1 s on new-style scales. Artisan: 5 s. | The effective period is above 3 s, on the edge of the timeout some libraries document. This is a possible cause of the 13:53:03 drop. | Medium |
| P6 | The modern-protocol watchdog disconnects instead of reviving. | `_runWatchdog` (`:340-352`) | Beanconqueror and aioacaia re-send identify and the notification request first. | A short stall becomes a full reconnect, and reconnecting is the weak path in #1300. | Medium |
| P7 | Timer commands are no-ops. | `:392-399` | Every reference sends message `0x0D` with `00 00` (start), `00 02` (stop) and `00 01` (reset). The official SDKs expose start, stop and pause. | The scale's on-display timer never follows the shot. | Low (feature) |
| P8 | Models are missed or misrouted. | `device_matcher.dart:71-76` (name only) | Artisan: `CINCO` (modern), `UMBRA` and `ACAIAS-P` (Pyxis Black 2025) on the relay service `0000fe40-…`. | The Cinco is never offered. `ACAIAS-P` contains "acaia", so it is matched and then fails with "No supported Acaia service found". The Umbra is not offered. | Low to medium |
| P9 | `advertisedServiceUuids` contains two characteristic UUIDs, which never appear in advertisements, and omits the legacy service `1820`. | `acaia_scale.dart:51-55` | Artisan registers `1820` as the advertised legacy service. | Matters once filtered scanning returns (R1). | Low (now); blocks R1 |
| P10 | The weight magnitude is read as 24 bits. | `:694` | Artisan reads 32-bit little-endian. | Harmless in practice. Align it for completeness. | Low |
| P11 | Tare is sent three times, 100 ms apart, with no acknowledgement. | `tare()` (`:375`) | Every reference sends it once. #1260 tracks a shared tare acknowledgement. | A late repeat can zero away weight already on the scale. | Low; defer to #1260 |
| P12 | In `displayOff` power mode, `sleepDisplay()` disconnects but `AcaiaScale` is not a `DisconnectToSleepScale`. | `:386`, `de1_state_manager.dart:577-584` | — | Sleep produces an "unexpected" disconnect and reconnects while the machine sleeps. | Low |
| P13 | Write type and identify payload differ between libraries. | Modern protocol: with response, identify `"0123…"` | Artisan and Beanconqueror use `"-"` x15 for modern. acaia-lunar-ble writes without response. de1app matches Decaid. | No evidence of a problem. Confirm with a capture (section 6). | Info |

Things that already match the references and need no change: frame layout, outbound checksum,
the heartbeat payload `00 02 00` + checksum, the notification-request payload (matches pyacaia,
aioacaia and AcaiaArduinoBLE; de1app uses timer interval 1 instead of 5), the battery from status
byte 4, the record widths `{5:6, 6:1, 7:3, 8:1, 11:2}`, MTU negotiation on Android, and choosing
the protocol from discovered services.

## 5. Proposed work

Each item is a separate PR with tests written first, per `AGENTS.md`. Items R1–R3 are not
Acaia-specific: they touch the connection stack and need the coupling checks in
`doc/AI_REPO_MAP.md`.

### Phase 0 — confirm the #1300 root cause (no behaviour change)

- **R0 Diagnostics.** Log the cached device state for the preferred scale when the watch arms, the
  watch advertisement count per interval, the app foreground state on each watch start, and each
  observation ignored for the preferred ID with its reason. Keep the levels at `fine` and `info` so
  they survive in feedback gists.
- **R0b Reproduce.** On an Android 10 or 11 tablet with a Pearl 2021 or Lunar 2021, the default
  power mode, and Streamline in an external browser: sleep, wake from the skin, and record whether
  the watch hears any advertisements. Repeat with Decaid in the foreground. Link the result to
  #1006.

### Phase 1 — reconnect reliability (#1300, #1006)

Order: R2 first, then R1. R2 needs no library change and matches de1app's long-proven behaviour.
R1 then makes the watch itself reliable in the background.

- **R2 Direct-connect fallback, as de1app does.** While the preferred scale is missing and the
  machine is awake, attempt a direct connect by remembered ID with backoff. This must not need a
  scan sighting: Android can connect to a known address it has not just scanned. Keep exactly one
  connect attempt in flight, and coordinate it with `ScaleWatch` so a watch sighting and a direct
  attempt never race. On iOS, use the existing quick-connect `getSystemDevices` path. This needs a
  short design note covering its interaction with `ScaleWatch`, quick-connect, connect timeouts and
  the power-mode block.
- **R1 Device-address filter for the Android preferred-scale watch.** Add a device-address filter
  to the pinned universal_ble fork (Android `ScanFilter.Builder().setDeviceAddress`). Use it for the
  preferred-scale watch only. This works whatever the scale advertises, covers every brand, and
  avoids the plugin-driver UUID problem. Scans the user starts by hand stay unfiltered, because
  they run with Decaid in the foreground. iOS keeps its current behaviour: a service-UUID filter is
  the only background option there and is out of scope here. Tests: discovery-service unit tests
  asserting the filter passed to `UniversalBle.startScan` for the preferred-scale watch, for no
  preferred scale, and for a preferred scale owned by a plugin driver.
- **R3 Stale-device guard.** If hypothesis 2 is confirmed, evict a cached scale whose state is
  stuck in `connecting` or `connected` with no native link when the watch arms.

### Phase 2 — Acaia driver correctness

- **A1 (P1) Units.** Parse the unit from the status message (`0x08`, byte 2). Convert ounces and
  kilograms to grams. Until a status message has arrived, treat weight as grams and log the unit
  once.
- **A2 (P2) Checksum validation.** Validate the even and odd sums. Drop and log mismatched frames.
  Re-run the existing fragmentation and resync tests to confirm none rely on bad checksums.
- **A3 (P3) Error weights.** Decode bits 2–7. Do not emit overweight, ER303 or underload as
  weight. Surface them as a scale error.
- **A4 (P4, P6) Stall handling for both protocols.** On a stall of about 3 s, re-send identify and
  the notification request. Disconnect only if frames have not resumed after a further 3–5 s.
- **A5 (P5) Heartbeat.** Use a fixed-rate 2 s heartbeat (de1app) rather than 3 s after completion.
  Decide from capture data whether modern scales should also re-identify periodically
  (aioacaia, Beanconqueror).
- **A6 (P12) Sleep in `displayOff` mode.** Make `sleepDisplay` and `wakeDisplay` no-ops for Acaia,
  so the scale stays connected through machine sleep as in de1app. Acaia exposes no display
  control, so staying connected is the honest meaning of "display off" for it. `disconnect` mode
  is unchanged. Before recommending `displayOff` to Acaia users, measure on owned hardware whether
  a held connection stops the scale's own auto-off and drains its battery.
- **A7 (P10)** Read the weight magnitude as 32 bits.

### Phase 3 — model coverage and features

- **A8 (P8, P9)** Add `CINCO` to the name matcher. Stop routing `ACAIAS-P` (Pyxis Black 2025) to
  `AcaiaScale`. When a scale advertising the relay service `0000fe40-…` is seen, report it as an
  unsupported model instead of failing to connect without explanation. Correct
  `advertisedServiceUuids`.
- **A9 (P7) Timer commands** `0x0D` start, stop and reset, if the shot flow wants the scale timer
  to follow the shot.
- **A10 Relay protocol** (Umbra, Pyxis Black 2025): service `0000fe40-…`, notify `fe42`, write
  `fe41` without response, no heartbeat. Deferred: revisit only when a user asks for it and test
  hardware is available.

### Tests and documentation for every item

- Unit tests in `test/unit/models/acaia_scale_test.dart`. Use real frames captured from hardware
  as fixtures, as aioacaia does.
- Update `doc/device-notes/scales.md` (Acaia section) with the unit, checksum, error-type and
  heartbeat rules, and `doc/AI_BLE_NOTES.md` with the filtered-scan regression and its fix.
- Each PR needs a hardware verification hand-off naming the scale model, its firmware and the
  tablet used.

## 6. Hardware capture procedure (replaces SDK inspection)

Use this to settle P13, R1's advertising question and A5's cadence with owned hardware.

1. On an Android tablet: Developer options → enable Bluetooth HCI snoop log → toggle Bluetooth off
   and on.
2. Run Acaia's own app (or the sample app built from `acaia_sdk_android`) against each owned scale
   (Lunar, Pearl). Connect, tare, start and stop the timer, idle for 5 minutes, put the scale to
   sleep and wake it, then disconnect and reconnect.
3. Collect the log with `adb bugreport` and open `btsnoop_hci.log` in Wireshark. Record: the
   advertisement contents (name, service UUIDs, manufacturer data), the write type and payload of
   identify, the notification request and the heartbeat, the heartbeat interval, the behaviour
   after a disconnect, and the scale firmware version from the `0x07` info message.
4. Repeat the same steps with Decaid and compare. Store the relevant frames as test fixtures.

## 7. Recommended decisions (pending maintainer confirmation)

1. **Scale power on machine sleep.** Keep `disconnect` as the default and fix reconnection
   (Phase 1). Staying connected only hides the problem for short naps: overnight the scale
   switches itself off, and the morning reconnect is the path that fails. In `displayOff` mode,
   Acaia stays connected (A6). This gives users who want de1app's behaviour a way to get it.
2. **Background scanning.** Direct connect by remembered ID first (R2), then a device-address
   filter in the universal_ble fork for the Android preferred-scale watch (R1). Do not pursue a
   service-UUID filter on Android: it depends on what each scale advertises (unconfirmed for
   Acaia) and must enumerate plugin-driver UUIDs, which is what removed filtering in the first
   place.
3. **Relay protocol (Umbra, Pyxis Black 2025).** Deferred. There is no test hardware and no user
   demand. Do only the cheap part: report these as unsupported models (A8).
4. **Issue tracking.** Split into four issues (section 8). Keep #1300 open as the user-facing
   report and close it after the reconnect fix is verified on a physical Android 10 or 11 tablet.

## 8. Issue breakdown

Filed 2026-12-06 without labels (the filer has no triage access). Each body states its proposed
label.

| Issue | Covers | Proposed label | Proposed risk |
|---|---|---|---|
| #1334 Scale reconnect diagnostics | R0, R0b | `ready-for-agent` | L1 |
| #1335 Background-safe preferred-scale reconnect on Android | R2, R1, R3 | `needs-refinement` until section 7 items 1 and 2 are confirmed | L3 |
| #1336 Acaia weight in ounces reported as grams | A1 | `ready-for-agent` | L2 |
| #1337 Acaia driver hardening | A2–A8 | `ready-for-agent` once section 7 item 1 is confirmed | L3 |

A9 (timer commands) and A10 (relay protocol) get no issue for now.
