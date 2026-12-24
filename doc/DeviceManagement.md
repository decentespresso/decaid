# Device Management in Decaid

## Scale connection ownership

ScaleController owns the single primary scale used by brewing and shot logic.
Additional scales are runtime-only auxiliary sessions in the auxiliary scale
registry. Auxiliary sessions have no persisted preference or Decaid role; an
explicit API client selects a discovered device and supplies the auxiliary
connection role. Primary automatic selection excludes reserved auxiliary IDs.
Disconnect releases only that auxiliary reservation after transport cleanup.

A preferred plugin-driver scale found by the background watch receives a bounded,
single-use handover claim while its watch advertisement is stopped for GATT. The
claim remains bound to the physical BLE identity, plugin registry/runtime and
adapter generations; foreground scan ownership changes, cancellation, plugin
replacement or adapter shutdown invalidate it. Failed watch connections back off
before re-arming, while native-driver reconnection and auxiliary reservations
retain their existing paths.

On Android the background watch scans with an OS-level filter for the preferred
scale's Bluetooth address, taken from a native scale's ID or from the end of a
plugin scale's `plugin:<plugin>:<driver>:<address>` ID, so Android does not
suppress or demote it in the background. Without a usable address the watch
keeps its unfiltered scan and logs why. A sighting still passes plugin and
native ownership arbitration before any connection (#1335).

Changing the preferred scale in Settings or through the settings API stops the
old watch before reacquiring the new preference. Changes received while the
scan is stopping use the latest preference. Clearing the preference stops the
watch; restarting still follows the existing machine, power and ownership rules.

When a Bengle is primary, automatic external primary-scale selection remains
disabled and the integrated Bengle scale remains the ScaleController scale.
Explicit auxiliary discovery and connection still use the normal device scanner
and may connect an external scale concurrently. Auxiliary snapshots and tare
commands never enter ShotSequencer or stop-at-weight logic.

This document explains how devices (DE1 machines, scales, grinders, sensors) are discovered, connected, and managed throughout the Decaid application lifecycle.
Open the management page from Settings > Devices or from the dashboard.

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Discovery Services](#discovery-services)
3. [Device Controller](#device-controller)
4. [Connection Manager](#connection-manager)
5. [Device-Specific Controllers](#device-specific-controllers)
6. [Connection Flow](#connection-flow)
7. [State Management](#state-management)
8. [Adding New Devices](#adding-new-devices)

---

## Architecture Overview

Decaid uses a layered architecture for device management:

`AppStartupCoordinator` owns app-lifetime core readiness before scanning. The onboarding controller invokes its permission-safe boundary when the resolved setup stages enter the initialization stage (or directly before a flow with no initialization stage); the loading widget only observes that shared future. The coordinator initializes the device controller and local WebUI, starts the Android foreground watcher once, and exposes degraded or failed reasons without owning scans. Plugin initialization and remote skin refresh are optional background tasks and do not gate discovery. The coordinator is retained by `AppRoot` while its keyed `MyApp` subtree is recreated.

Startup sequence and recovery limits:

1. OS permission UI resolves before the boundary can start the device controller. Omitted welcome, account, consent, or initialization stages do not move this boundary into `shouldShow` evaluation.
2. Core device/WebUI work completes before the scan step is allowed to proceed. A missing or unreadable configured skin can fall back to the default skin; core failures remain observable and the initialization view offers explicit retry.
3. Device discovery startup is classified from actual service outcomes and platform applicability, not from the configured service list. `DeviceController.startupOutcome` reports the failures of startup-relevant services and whether scanning is blocked. `main.dart` supplies the pure applicability predicate `isStartupRelevantDiscoveryService`: no-op serial placeholders, simulation with no enabled devices, and plugin device services with no registered adapters are not startup-relevant, while real serial/BLE, initialized Wi-Fi capability (even without current endpoints), enabled simulation, registered plugin adapters, and unknown/custom services are. A platform serial placeholder that initialized successfully therefore cannot rescue a failed real scanner. Only actual relevant failures with no relevant successful service block startup; a platform with zero relevant configured services is not a failure by itself.
4. Blocking discovery failure keeps the pre-scan loading/error/Retry presentation and does not mount the scan step. Partial discovery failure advances with useful scanning available and keeps a persistent device recovery notice, with Retry, above the guarded import/scan presentation and above the native Launcher route. Both placements use the shared `StartupDiscoveryRecovery` presentation, so normal auto-completion through the scan stage into the launcher cannot drop the recovery action; the notice is presented beside the launcher content instead of gating it, and no notice is repeated inside the skin or Settings screens. The notice observes coordinator state and disables recovery while an attempt is pending, so a pending retry is shared rather than duplicated. Recovery re-initializes only failed services; successfully initialized services keep their single initialization, device stream, and attach subscriptions, and recovery never starts a scan or remounts the guarded step. Recovery clears only the device reason and retains optional plugin/remote-skin diagnostics.
5. Android foreground start/watch belongs only to the coordinator. Desktop has no foreground-task branch. A foreground start or watch failure is a non-blocking degraded condition: the same shared recovery presentation shows a separate foreground notice whose action (`Retry foreground service`) re-attempts only foreground start and the one-time machine-connection watcher. It never re-runs successful device or WebUI initialization, starts a scan, or clears unrelated diagnostics, it coalesces with any other pending attempt through one shared in-flight future, and it reuses the existing grace-timer and token ownership. The watcher is registered once, and only after a foreground start succeeds. Optional plugin and remote-skin work starts after core readiness and may remain pending or fail without delaying scans.
6. `AppRoot` owns the coordinator across keyed `MyApp` recreation. Disposal fences new side effects and removes only that coordinator's foreground watcher; native operations already dispatched cannot be cancelled. Retry re-attempts only failed core subsystems, not successful storage initialization or skin serving. Successful fallback remains degraded with its diagnostic reason, but is not replayed. Optional failures cannot mask a failed core or disable explicit recovery. Post-onboarding navigation also rechecks its owner, navigator and a route lease captured after the launcher push, so a Settings screen opened while serving was pending (including a notification View into the updater) is never replaced by the automatic skin. `StartupNavigationGuard` increments a navigation generation only on a genuine top-route change, so removing the onboarding route below the launcher during the launcher transition does not invalidate the lease, while an unchanged launcher still opens the skin once.

```
┌─────────────────────────────────────────────────────────┐
│                    Application Layer                     │
│        (UI, API Handlers, De1StateManager)              │
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│              Connection Manager                          │
│   Orchestrates scan → connect policy (preferred devices)│
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│              Controller Layer                            │
│   De1Controller  │  ScaleController  │  SensorController│
│                  GrinderController                     │
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│              Device Controller                           │
│   Coordinates discovery services and device stream      │
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│           Discovery Services Layer                       │
│   UniversalBle (BLE)  │  Serial  │  Simulated           │
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│              Transport Layer                             │
│        BLE Transport  │  Serial Transport               │
└─────────────────┬───────────────────────────────────────┘
                  │
┌─────────────────▼───────────────────────────────────────┐
│               Device Layer                               │
│        De1  │  Scales  │  Sensors  │  Mock Devices     │
└─────────────────────────────────────────────────────────┘
```

**Key Principles:**
- **Transport Abstraction:** Devices depend on injected transport interfaces, not concrete implementations
- **Constructor Dependency Injection:** All dependencies passed through constructors
- **Single Responsibility:** Each layer has a clear, focused purpose
- **Reactive Streams:** RxDart BehaviorSubjects for state broadcasting

---

## Discovery Services

Discovery services are responsible for scanning and creating device instances. Each service handles a specific transport type.

### Available Services

#### 1. UniversalBleDiscoveryService
- **Platform:** All (Android, iOS, macOS, Windows, Linux)
- **Package:** `universal_ble` (native backends on mobile/Windows/macOS; pure-Dart BlueZ backend on Linux)
- **File:** `lib/src/services/universal_ble_discovery_service.dart`
- **Discovery:** Unfiltered BLE scan + name-based matching (`DeviceMatcher`); also queries system/bonded devices (`getSystemDevices`) for CoreBluetooth/BlueZ. Apple devices returned as system-connected must still go through `connect()` so `universal_ble` attaches native callbacks and its CoreBluetooth delegate; this is idempotent and does not start a second physical connection. Single BLE stack on every platform since the flutter_blue_plus → universal_ble consolidation (see `doc/plans/archive/ble-universal-ble-migration/`).
- **Linux/BlueZ note:** `UniversalBleTransport` applies BlueZ-specific connect handling on `Platform.isLinux` (stop scan + settle before connect to avoid `le-connection-abort-by-local`, post-connect settle, `discoverServices` retry) — without it the DE1 cold connect fails with "Failed to resolve services".

#### 2. SerialService
- **Platform:** Desktop (macOS, Linux, Windows), Android (USB OTG)
- **Files:**
  - `lib/src/services/serial/serial_service_desktop.dart` (desktop)
  - `lib/src/services/serial/serial_service_android.dart` (Android)
  - `lib/src/services/serial/serial_service.dart` (factory)
- **Discovery:** Enumerates serial ports, probes for device identification
- **Desktop serial identity:** One canonical id is resolved once per enumerated port: `usb-{vid}-{pid}-{serial}` (plus `-ifNN` for interfaces above 0) when USB descriptors are available, otherwise `serial-<basename>`. Candidates are deduplicated before probing, so a macOS adapter exposed as both `/dev/cu.X` and `/dev/tty.X` appears once and `/dev/cu.X` is the endpoint probed. The resolved id is injected into the transport and is the value used for scan dedup, `Device.deviceId`, remembered devices and API inventory. `serial-<basename>` stays accepted as a legacy quick-connect alias; after a successful alias connect the remembered record and `preferredMachineId` migrate to the canonical id. Conflicting Bengle cu/tty aliases retain their independently classified physical owners and log the conflict; within those groups a remembered cu/tty alias is used only for its own path, so a Microprint alias cannot fall through to the primary endpoint. Non-conflicting aliases retain normal cu preference and cross-alias compatibility. Android keeps its existing `UsbDevice.deviceId`-suffixed identities.
- **Desktop serial lifetime:** Native reads and ordered writes run in separate workers. Disconnect rejects new writes, finishes accepted work and joins both workers before closing the port. Dispose then frees the native handle. Discovery replacement disposes an idle tracked transport before creating the replacement; active or connecting transports are deferred to a later reconciliation scan. Closing a failed serial endpoint also runs off the UI isolate. If later USB metadata positively changes a tracked Bengle role, an idle owner is retired before reclassification; active or connecting ownership is retained internally but omitted from new machine inventory/admission until ordinary cleanup completes.
- **HDS USB readiness:** `HDSSerial` enables the 10 Hz OpenScale binary stream and remains `connecting` until a checksum-valid weight frame arrives. Its buffered decoder accepts fragmented/coalesced frames mixed with firmware text; only valid weight frames refresh the watchdog.
- **Serial text decoding:** Android and desktop use one incremental UTF-8 conversion per reader connection. Split Unicode characters retain their bytes until complete; malformed text uses replacement characters without discarding surrounding valid text. Disconnect or reader replacement discards an incomplete prior-session character and invalidates that session before cleanup, so late callbacks cannot contaminate the next decoder. Discovery also decodes its ordered capture set as one conversion. Raw byte streams and raw-only configurations bypass text decoding unchanged; text stream chunks still do not imply protocol record boundaries.

  DE1-family detection uses product names and the normal protocol probe:
  1. Exact `productName == "DE1"` creates `UnifiedDe1`; exact
     `productName == "Bengle"` creates `Bengle`.
  2. Devices admitted by the existing generic serial-name rules are opened and
     identified through the normal `v13Model` MMR read. Bengle model values
     create `Bengle`; stock-DE1 values create `UnifiedDe1`.

  USB VID/PID values do not participate in Bengle machine recognition. For a
  Bengle product descriptor, interface 0 is the machine; interface 2 is exposed
  as the existing EBus Tap only when its strict Bengle VID/PID/interface/product
  predicate matches; interface 4 (Microprint) and every other known nonzero
  interface are ignored before a transport is allocated. Missing, negative, or
  unreadable interface metadata retains the legacy exact-product machine
  fallback and logs the ambiguity. Devices whose
  descriptors match neither a known product name nor the generic serial-name
  rules are outside the current discovery policy.

  Serial protocol parity rules:
  - `<F>` (`writeToMMR`) frames are exactly 20 bytes. Short payloads are
    zero-padded without changing their length byte; oversized payloads fail.
  - One-shot A/J/R reads use temporary `<+X>` subscriptions correlated by
    representation and always attempt `<-X>` cleanup.
  - Persistent reads return only observed wire data or explicit local state
    recorded after a successful write. They never return seeded zero buffers.
  - After Bengle identity is confirmed, serial enables the `S` (`0xA013`)
    telemetry stream and disables the redundant `M` (`0xA00D`) stream. Plain
    DE1 machines remain on `M`.
  - Missing observed data is temporarily unavailable; endpoints without a
    serial representation are unsupported. These are distinct errors.
  - Notification liveness uses the existing snapshot watchdog and normal
    `ConnectionManager` reconnect lifecycle. Serial has no separate keepalive
    or reconnect loop.
  - SensorBasket serial discovery accepts finite and non-finite values in all
    four telemetry slots and firmware whitespace variants. Invalid channel
    readings remain present as `null` in sensor snapshots; valid values and
    channel keys are unchanged.
  - Serial read chunks are not protocol records. `SensorBasket` and `DebugPort`
    frame newline-terminated records before parsing, publish every complete
    record once in arrival order, keep only the incomplete tail and drop it on
    disconnect, transport error or stream completion. A record longer than
    `serialLineLengthLimit` (4096 code units) is discarded through its next
    newline so per-consumer buffering stays bounded. Each connection owns its
    framing and subscriptions: a transport that reports `disconnected` while the
    read stream stays open (desktop reader exit, Android USB pipe failure)
    invalidates the session, publishes `disconnected` and discards the incomplete
    record so the next connect starts fresh. A session that already ended cannot
    reset or disconnect its replacement, and transport cleanup is never repeated:
    a transport that reported the loss is not disconnected again, and overlapping
    disconnects, read errors and completions share one close. Overlapping connect
    requests share one session; a connect waits for a pending transport close
    initiated by that consumer before opening. This consumer-owned waiting
    guarantee does not extend to transport-initiated native closes. A connect
    fails with `StateError` instead of reporting `connected` when it is cancelled
    or the transport is lost while connecting. HDS fallback
    discovery searches the existing six-byte binary marker across capture boundaries and
    offsets within one probe, with no state shared between probes. See
    [`device-notes/sensors.md`](device-notes/sensors.md#serial-record-framing).
  - A DE1 pushes `K` (shot settings) only when the settings change, and
    hardware verification on a stock DE1 over USB showed it never pushes a
    `[K]` on connect, re-arm or write. The app therefore owns the frame on
    serial: `UnifiedDe1Transport` keeps a local mirror of the 9-byte shot
    settings (stock firmware defaults initially, refreshed by live `[K]`
    frames and by every `updateShotSettings` write) and seeds the
    shot-settings subject from it right after `<B>02`. `De1Controller`'s
    initial read therefore succeeds and startup defaults (including
    configured steam duration) are applied without any machine cooperation.

### Bengle firmware-synced state (post-connect)

See [`device-notes/bengle.md`](device-notes/bengle.md).

#### 3. SimulatedDeviceService
- **Platform:** All
- **File:** `lib/src/services/simulated_device_service.dart`
- **Purpose:** Testing without physical hardware
- **Activation:** Set `simulate=1` compile-time variable or enable in settings

#### 4. WifiScaleDiscoveryService
- **Platform:** All (Android, iOS, macOS, Windows, Linux)
- **Purpose:** Discovers WiFi Half Decent Scales.
- **Protocol and platform details:** See
  [`device-notes/scales.md`](device-notes/scales.md#decent-scale-and-half-decent-scale).

### Device Matching

Discovery services use name-based matching via `DeviceMatcher` to create appropriate device instances from BLE advertisement names:

**File:** `lib/src/services/device_matcher.dart`

**Key Points:**
- Unfiltered BLE scans — no service UUID filtering
- `DeviceMatcher.match()` takes a transport and advertised name, returns a `Device?`
- Name rules map advertisement names to device factories
- Service verification happens during `onConnect()` using `BleServiceIdentifier`
- Named sensor matching details live in
  [`device-notes/sensors.md`](device-notes/sensors.md).

### Service Lifecycle

1. **Initialization:** `service.initialize()`
   - Set up platform-specific scanning
   - Initialize internal state
   - Start listening to platform events

2. **Scanning:** `service.scanForDevices()`
   - Start platform-specific scan
   - Match discovered devices to mappings
   - Create device instances via factories
   - Emit devices via stream

3. **Device Stream:** `service.devices`
   - Broadcast stream of discovered devices
   - Updates when new devices found or existing devices disconnect

### BLE discovery cache ownership

`UniversalBleDiscoveryService` owns discovered-device cache entries, not native
connection teardown. A fresh advertisement preserves cached devices whose state
is unknown, discovered, connecting, or disconnecting. A cached connected device
is replaced only when repeated native probes confirm that its link is gone and
its cache identity and Dart state remain stale across the intervening awaits.
The final cache-identity and Dart-state validation runs after the last native
probe, with no await permitted between that validation and removal of the cache
entry, so a connection transition during the final probe cannot be missed.
Cache replacement never calls `disconnect(deviceId)`; connection lifecycle
owners perform native teardown. Disconnect listeners mutate the cache only when
the emitting device instance still owns that entry, so delayed events from an
older generation cannot remove its replacement.

### Android USB attach recovery

`DeviceAttachNotifier` is an optional discovery-service capability.
`SerialServiceAndroid` emits an edge-only, non-replaying hint for every
`ACTION_USB_DEVICE_ATTACHED` broadcast. Incomplete Android metadata is allowed:
the notification only says that scanning may now find something, while serial
detection remains responsible for deciding whether the USB device is supported.
Detach and unknown USB actions do not emit attach hints.

`DeviceController` aggregates notifier streams without adding attach events to
the required `DeviceScanner` interface. A scanner exposes attach hints only when
it also implements `DeviceAttachNotifier`, so BLE, Wi-Fi, and simulated scanners
remain unchanged. It subscribes to each service's attach stream for the
initialization attempt so startup attach hints are not lost, but removes that
attempt-owned subscription when initialization fails. A retry therefore does not
accumulate duplicate listeners, while successful initialization keeps attach
recovery active.

`AttachReconnectCoordinator` owns the attach subscription, configurable 500 ms
settle timer, burst coalescing, in-flight guard, and disposal. Disposal waits
for an in-flight attempt before `ConnectionManager` tears down its
dependencies. The delay lets Android's CDC interface become usable after the
earlier attach broadcast.

`UsbAttachProbe` is a second optional capability for the originating serial
service. `SerialServiceAndroid.connectAttachedMachine` correlates the attach
event with a newly listed USB device (by physical attachment when Android
supplies its ID, otherwise by stable ID or an unclaimed enumeration candidate), runs the normal serial admission
and detection, and connects the device only when it is a supported machine
(`De1Interface`). Android USB IDs use the readable descriptor serial as the
canonical identity. While that serial is unavailable, an attachment-scoped
`usb-<vid>-<pid>-unknown-<physicalId>` identity keeps same-VID/PID devices
separate for the current session; it is never written as a remembered device,
preferred machine, or device-ID machine-settings fallback. Missing VID/PID
descriptors use the same session-only policy (`usb-session-<physicalId>`). Repeated enumeration
for the same physical attachment is reconciled through physical ownership, so a
later descriptor change does not add a competing inventory item or replace a
healthy transport. Once an attachment supplies its descriptor serial, inventory and
preferred resolution recognize that canonical ID without adding its remembered
record beside the live session. Explicit UI and API preference writes also ignore
session-only IDs; UI selection remains local and can still connect the device.
Canonical rebind is deferred until a safe disconnected
redetection rather than forcing a healthy session to reconnect. Scales, sensors,
debug ports, keyboards, and other USB devices are rejected and their transports
disposed. The typed result
distinguishes a connected machine from "no supported machine attached" from
"machine detected but connection or identity initialization failed". When
the originating service only implements the notifier (no probe capability),
the result is "probe unavailable" and the legacy preferred-machine policy
runs instead.

When the scanner implements `UsbAttachProbe`, a physical USB attachment is
explicit connection intent and wins over passive preferred-machine policy:
`ConnectionManager` runs the probe ahead of any preferred-machine scan,
adopts the connected machine, and persists its USB device id as the preferred
machine. A stale BLE preference, a different preferred USB machine, a
simulated preference, or no preference at all are all overridden by the
physically attached machine; no BLE scan runs and no machine picker opens.

USB intent is latched as soon as the attach event is received, not at settle
expiry. `AttachReconnectCoordinator.onLatched` arms while `ConnectionManager`
pauses passive automatic selection: the machine reconnect timer is cancelled,
and an in-flight automatic/adapter-recovery attempt is superseded through the
scan-generation mechanism and `stopScan()`. While latched, automatic machine
connects are refused at `connectMachine()` and deferred at `_executeConnect`;
explicit direct connects, explicit scans, and scale-only work are not
interrupted. A machine that an already-superseded automatic attempt connects
inside the settle window is released through the intentional disconnect path
before the queued probe runs, so the USB machine cannot lose the race to a BLE
connection that completes mid-window.
An attached machine that fails to connect preserves the previous preference
and returns control to the existing preferred-machine recovery policy (or
surfaces the normal machine-connection failure when no preference exists).
Unsupported or uncorrelated attachments change nothing — no scan, no picker,
no preference update, and an already scheduled recovery attempt is left
alone. A machine that is already connected is never replaced; the attach
attempt re-checks before executing. When the latch pauses an interrupted
automatic connect or recovery attempt and the probe does not adopt a machine,
the interrupted automatic policy resumes (recovery re-arms its reconnect
timer, or the deferred automatic connect replays) once the latch clears.

When the probe capability is unavailable (a notifier-only scanner, or a
`DeviceController` whose originating service cannot probe), the original
behavior applies: a preferred machine must exist, and the normal
`ConnectionManager.connect()` policy (remembered-device quick-connect and
scan fallback) runs, with machine recovery explicitly re-armed after an
unsuccessful attempt.

An attach event arriving while another connection operation owns the connect
guard is queued as one coalesced probe; in-flight automatic/recovery scanning
is superseded through the existing scan-generation mechanism, while explicit
user scans and scale-only connects are waited out. The queued probe runs
before other drained work, re-checks that no machine connected meanwhile, and
never runs in parallel with another connect.

At startup, `SerialServiceAndroid.initialize()` subscribes to the platform USB
event stream before enumerating (closing the list-versus-listener gap) and,
when enumeration finds devices, emits one metadata-free startup attach hint.
The hint reuses the latch → settle → probe → adopt path, so a supported USB
DE1 already attached before Decaid starts takes priority over a saved BLE
preference. One generic hint is deliberate: the coordinator keeps only the
latest burst event, and a null-id event makes the probe inspect all not-yet-
known USB devices; an unrelated keyboard or scale still resolves to
"unsupported" and the normal policy continues.

The original incident showed 20.3 seconds between USB enumeration and connection
because recovery was waiting for its backoff timer; the existing backoff can
reach 60 seconds. No improved hardware timing is claimed until the rebased path
is measured on Android hardware.

### macOS native serial failure containment

On macOS only, `SerialServiceDesktop` separates three states for its own backend:

- **Healthy:** port enumeration succeeds, the periodic reconcile timer runs and
discovery behaves as on every other desktop platform.
- **Transient:** an enumeration, device or port error (for example a busy or
  removed port) leaves the backend enabled. `initialize()` keeps its existing
  contract of rethrowing to `DeviceController`, which records a per-service
  initialization failure and can retry. A periodic scan reports its handled
  failure as nonfatal and keeps its timer.
- **Unavailable for this process:** only a confirmed native serial dependency
  load or symbol resolution failure counts as permanent, including a lazy lookup
  during port creation or metadata discovery after successful enumeration. The
  backend then stops enumerating, cancels its periodic timer and reports the
  handled failure once. Later `initialize()`, scan and quick-connect calls return
  without throwing or reporting the failure again.

Anything that is not a confirmed native dependency diagnostic — including an
`ArgumentError` about an unrelated library — stays transient, so the
containment cannot hide ordinary serial failures. Other discovery backends,
their retries and the fatal top-level framework report path are unchanged.
Other desktop platforms retain their existing handling of native failures.

The handled report travels through the ordinary root-logger record path
(`forwardLogRecordToTelemetry`), which appends the scrubbed line to the log
buffer, applies the existing forwarded/transient filters and per-message
throttle, and records the error as nonfatal with its diagnostic context. No
other handler's severity changes.

Because a disabled backend returns from `initialize()` instead of failing,
`DeviceController` cannot use initialization success as evidence that it is
serving. `SerialServiceDesktop.discoveryAvailable` is read-only, and the
production startup-relevance predicate used by `main()` treats an unavailable
desktop serial backend as not relevant. A startup whose only other relevant
backend failed therefore still blocks and surfaces its failure instead of
reporting a ready device layer, while the same startup with a working second
backend proceeds normally.

---

## Device Controller

**File:** `lib/src/controllers/device_controller.dart`

The DeviceController is the central coordinator for all device discovery services.

### Responsibilities

1. **Service Coordination:**
   - Manages multiple discovery services
   - Subscribes to each service's device stream
   - Merges devices from all services into unified stream

2. **Device Lifecycle:**
   - Tracks discovered devices
   - Removes disconnected devices on scan (allows re-discovery with fresh transport)
   - Prevents duplicate device entries

3. **Scan Management:**
   - Exposes `scanningStream` for scan lifecycle tracking
   - Coordinates parallel scans across all discovery services
   - Suppresses disconnect/reconnect detection during active scans — intermediate device list changes are transient noise. Genuine disconnects outside of scans are still detected.

4. **Startup Outcome:**
   - Records each service's initialization success or failure
   - `startupOutcome` reports startup-relevant failures and whether no relevant
     service initialized, using the injected applicability predicate
   - Recovery re-attempts only services that did not initialize

**Note:** DeviceController does **not** handle connection policy. All connection decisions (which device to connect, when to connect) are handled by `ConnectionManager`.

### Key Methods

```dart
// Initialize all services
Future<void> initialize() async {
  for (var service in _services) {
    await service.initialize();
    _serviceSubscriptions.add(
      service.devices.listen((devices) => _serviceUpdate(service, devices))
    );
  }
}

// Trigger scan across all services
Future<void> scanForDevices() async {
  _scanningStream.add(true);
  // Scan all services in parallel
  await Future.wait(_services.map((s) => s.scanForDevices()));
  _scanningStream.add(false);
}
```

### Device Stream

The unified device stream combines all devices from all services:

```dart
Stream<List<Device>> get deviceStream => _deviceStream.asBroadcastStream();

List<Device> get devices => 
  _devices.values.fold(List<Device>.empty(growable: true), (res, el) {
    res.addAll(el);
    return res;
  }).toList();
```

---

## Connection Manager

**File:** `lib/src/controllers/connection_manager.dart`

The ConnectionManager is the centralized orchestrator for all device connection decisions. It replaces the previously scattered auto-connect logic that was spread across DeviceController, ScaleController, and De1StateManager.

### Pending connect attempts

Machine and primary-scale attempts track the device instance, ID, transport,
and owning scan/selection session. Timeout, cancellation by that owner, BLE
adapter loss, explicit disconnect, or shutdown invalidate an attempt and release
admission immediately. An unrelated direct or background-watch connect survives
scan cancellation. Generation checks prevent late source completion from
adopting a stale candidate; cleanup waits for that source work to settle.

Retirement targets the attempted instance and protects same-link replacements;
see [the BLE retirement rules](AI_BLE_NOTES.md#stale-retirement-is-deferred-only-for-a-shared-ble-link).
Failed retirement is quarantined for explicit-disconnect retry without blocking
new connects. Shutdown waits for pending source work and retirement. An already
started preference write is not cancelled by the attempt fence.

### Connection Status

ConnectionManager exposes a `ConnectionStatus` stream driven by the
`ConnectionPhase` enum.

- **`idle`:** No connection activity
- **`scanning`:** BLE/USB scan in progress
- **`connectingMachine`:** Connecting to a DE1 machine
- **`connectingScale`:** Connecting to a scale
- **`ready`:** All requested devices connected

The status also tracks:
- `foundMachines` / `foundScales` — devices discovered during the last scan
- `pendingAmbiguity` — `machinePicker` or `scalePicker` when the UI needs to show a device selection dialog
- `intent` — automatic connection, explicit discovery, or scale recovery
- `activeTargetTransport` — transport of the selected device while connecting
- `conditions` — transport-scoped discovery conditions and affected device types
- `error` — error message from the last connection attempt

USB discovery continues while Bluetooth is unavailable. A Bluetooth condition
is shown as a nonblocking notice when a serial path remains viable, so serial
scanning, selection, and connection continue normally. It becomes blocking when
the current operation has only BLE candidates, such as BLE-only machine
selection or scale recovery. Selected-device connection failures remain visible
independently of discovery conditions.

#### Phase transitions

All phase writes route through `StatusPublisher.publish`. If a
transition isn't listed below, it's not supposed to happen.

```
                              ┌───────────────────┐
                              │ quick-connect path │ (machine-only)
                              │ idle → connMachine │
                              │       → ready      │
                              └───────────────────┘

                       ┌──────────────────────────────┐
                       │                              │
                       ▼                              │
   ┌─────┐         ┌──────────┐    ┌───────────────┐  │    ┌───────────────┐    ┌───────┐
   │idle │──scan──▶│ scanning │───▶│connectingMach.│──┴───▶│connectingScale│───▶│ ready │
   └─────┘         └──────────┘    └───────────────┘       └───────────────┘    └───────┘
      ▲                │                    │                       │                │
      │                │ error              │ error/no-match        │ error/no-scale │
      │                ▼                    ▼                       ▼                │
      │          (idle + error)       (idle + error / ready)   (ready / idle+err)    │
      │                                                                              │
      └──────────────────────────── disconnect ──────────────────────────────────────┘
```

Transition owners (where the `publish(phase: …)` call lives):

| Edge                                    | Owner                                                   |
|-----------------------------------------|---------------------------------------------------------|
| `idle → connectingMachine` (QC)         | `ConnectionManager._connectImpl` (before QC attempt)    |
| `connectingMachine → ready` (QC)        | `ConnectionManager._connectImpl` (after machine adoption)|
| `connectingMachine → scanning` (QC fail)| `ScanOrchestrator.runScan` (QC returned null)            |
| `idle → scanning`                       | `ScanOrchestrator.runScan`                              |
| `scanning → idle` (scan failure)        | `ScanOrchestrator._emitScanStartError`                  |
| `scanning → connectingMachine`          | `ConnectionManager.connectMachine` (policy stage)       |
| `connectingMachine → connectingScale`   | `ConnectionManager.connectScale` (post-machine policy)  |
| `connectingMachine → ready` (no scale)  | `ConnectionManager._settleAfterMachinePhase`           |
| `connectingScale → ready`               | `ConnectionManager._settleAfterScalePhase`             |
| `connectingScale → idle` (scale error)  | `StatusPublisher.emitError` → gatekeeper folds to idle  |
| any `→ idle` on disconnect              | `DisconnectSupervisor._onMachineGone / _onScaleGone`    |

`scaleOnly` reconnects (`connect(scaleOnly: true)`) skip every machine-phase
edge. With a machine connected they settle at `ready`; without one they settle
at `idle` after the scale connects.

Non-phase status fields (`error`, `foundMachines`, `pendingAmbiguity`)
are allowed to change on any edge; only the `phase` field follows the
table above.

### Connection Policy

`connect()` is the automatic startup/recovery path: it may quick-connect a missing remembered machine before falling back to scanning. `scanAndConnect()` is the explicit user/API path: it always scans first, preserves connected machine and scale slots, then fills only missing slots.

Automatic `connect()` scans may early-connect preferred devices as they appear. Explicit `scanAndConnect()` scans collect the complete result first, then apply policy:

1. **Machine phase** — apply preferred machine policy:
   - Preferred set + found → auto-connect
   - Preferred set + not found, but others available → show picker (`machinePicker`)
   - No preferred, 1 machine → auto-connect
   - No preferred, multiple → show picker (`machinePicker`)
2. **Scale phase** — after machine resolution, apply the same policy to a missing scale. If no machine is found, an unambiguous scale can still connect while the overall phase remains `idle`. Machine ambiguity is resolved before scale ambiguity, and selecting a machine continues with scale candidates retained from the same scan. Bengle skips external-scale policy because its integrated scale always owns the slot.

REST and devices-WebSocket scan callers can opt in with
`connectPreferredScaleEarly=true` (default false, only with `connect=true`).
This selects `ConnectionAttemptPolicy.explicitPreferredScaleReconnect`, not the
automatic early-connect policy. It requires an already-connected non-Bengle
machine with resolved ownership, no pending machine/selection work, an empty
primary scale slot, and a configured preferred scale without an auxiliary claim.
Sleeping-scale restrictions still apply. When that scale appears, discovery is
stopped and its scan future must confirm successful teardown before the normal
scale phase starts GATT. No exhaustive rescan is required. Eligibility is
rechecked on sighting and after teardown; losing ownership after the stop aborts
the shortcut. After shortcut activation, BLE service failures or uncertain BLE
teardown also abort without GATT. Unrelated discovery-service failures retain
normal partial-failure semantics and do not block a confirmed BLE handoff.
If requesting early stop throws but the scan subsequently completes normally
with BLE ownership released, the legacy post-scan policy connects the scale;
that failed early-stop attempt does not latch recovery or retain partial-scan
guards.
After unconfirmed teardown, scale reacquisition stays blocked until a later scan
confirms teardown, including ScaleWatch cached-device connections. A confirmed
retry restores normal recovery.
Ineligible requests, other scales and an absent preferred scale retain normal
full explicit discovery and post-scan policy, including partial-service-failure
handling unless an earlier shortcut teardown fault is still latched. `quick`
controls waiting only;
automatic `connect()` and Bengle precedence are unchanged. Coalesced connect
requests preserve an opt-in from any caller, including post-wake deferral.

The `ScanReport` covers this full selection session. It is finalized after any
picker continuation and retained scale work complete; a newer full scan or a
disconnect finalizes the superseded session as cancelled.

**Early stop.** With a preferred machine set, the scan stops as soon as
its targets connect rather than running the full timeout: when a preferred
scale is also configured, only once *both* connect; when no preferred scale
is configured, as soon as the machine connects. In the no-preferred-scale
case a scale that advertises just after that stop would be missed, so a
deferred (fire-and-forget) scale-only rescan is armed ~3s later — the
machine is already usable and the scale connects in the background if one
shows up. The delay mirrors the post-wake reconnect (lets the DE1 BLE link
stabilise). The rescan is armed only when the scan was actually cut short,
so a full scan that ran to completion never triggers one.

### Key Methods

- `connect()` — Startup/recovery quick-connect with scan fallback
- `scanAndConnect()` — Explicit scan-first flow that fills missing slots
- `connect(scaleOnly: true)` — Automatic scale recovery (skips machine phase)
- `connectMachine(De1Interface)` / `connectScale(Scale)` — Deliberate direct connection
- `selectMachine(De1Interface)` / `selectScale(Scale)` — Continue the active selection session; stale choices are rejected
- `disconnectMachine()` / `disconnectScale()` — Explicit disconnects
- `shutdown()` — Terminal, idempotent connection teardown

The deliberate connect and selection methods return `ConnectionResult` with a
connected, already-connected, conflict, failed, or timed-out outcome. REST and
WebSocket connect handlers preserve that result instead of inferring success
from normal completion.

`shutdown()` permanently rejects new connection requests, stops active discovery,
adapter and USB-attach recovery, scale watch, and reconnect timers, releases
queued requests, and waits for in-flight connection work. It then disconnects
the machine before the scale while isolating each cleanup failure. Flutter
`detached` and requested desktop exit use this path; `paused` and `hidden` do not.

### Disconnect Handling

ConnectionManager listens for disconnects automatically:
- Watches `de1Controller.de1` stream — `null` means machine disconnected
- Watches `scaleController.connectionState` — resets `_scaleConnected` flag on disconnect
- Resets phase to `idle` when machine disconnects

### Machine Auto-Reconnect (recovery mode)

An *unexpected* machine disconnect (not announced via
`markExpectingDisconnect` / `disconnectMachine`) puts `ConnectionManager`
into machine recovery mode: full `connect()` scans retry with the same
5s→60s exponential backoff the legacy preferred-scale loop uses, rescheduling
after every attempt that ends without a machine, until the machine
reconnects (or the user disconnects deliberately). Gated on
`preferredMachineId` so a background retry can never pop a machine picker —
the id is auto-set on every successful connect, so coverage is effectively
total. Motivation: a power outage previously left the app "disconnected"
indefinitely because nothing ever rescanned for the machine.

### Background Scale Watch (preferred-scale reacquisition)

When a machine is connected but the preferred scale is missing (scale
powered off, unexpected drop, machine wake without the scale), scale
reacquisition runs in one of two modes, selected by
`ConnectionManager.supportsBackgroundScaleWatch`. This requires
`DeviceScanner.supportsBackgroundWatch` and excludes a preferred scale known
through discovery or remembered devices to use serial or WiFi transport:

- **Watch mode (Android):** one persistent, low-duty-cycle BLE scan.
  `UniversalBleDiscoveryService` starts an `AndroidScanMode.balanced`
  scan (~40% radio duty cycle) — the duty cycle, not filtering, is what
  protects the DE1 link. The scan is deliberately unfiltered: remembered
  device names are friendly constants ("Felicita Arc") that rarely equal
  the advertised name a filter would be matched against, and the
  universal_ble fork evaluates `withNamePrefix` plugin-side anyway (the
  OS scan runs unfiltered either way, so there is no hardware-filter or
  screen-off benefit to reclaim). Matching stays with the normal Dart
  `DeviceMatcher` path, identical to burst scans. The `ScaleWatch`
  collaborator (`lib/src/controllers/connection/scale_watch.dart`)
  listens on the device stream and, on sighting the preferred scale id,
  stops the watch scan (freeing the radio for GATT) and connects —
  typically 1–5s after the scale powers on. Caveat: Android suspends
  OS-unfiltered scans while the screen is off, so a scale powered on
  with the display asleep connects once the screen wakes.
- **Legacy mode (serial/WiFi preferred scales, all other platforms, and fallback
  when the watch fails to start):** periodic 15s scale-only burst scans with 5s→60s
  exponential backoff (the pre-watch behavior, unchanged).

The watch replaced the backoff loop on Android because each lowLatency
burst monopolizes the shared radio and starves DE1 GATT traffic
(observed as 10s GATT write timeouts → HTTP 500s on machine endpoints),
while the backoff gaps meant a freshly powered-on scale could wait up
to 60s to connect.

Watch lifecycle details:

- Armed whenever *machine connected && preferred scale set && scale not
  connected && not blocked by scale power mode*; disarmed on scale
  connect, machine disconnect, power-mode sleep, deliberate scale
  disconnect, at the start of any full `connect()` (EarlyConnectWatcher
  owns preferred-device connects during bursts), and on dispose.
- Never armed while a Bengle is the machine — its integrated scale owns
  the scale slot, mirroring `_runScalePhase`'s rule.
- Burst scans pause the watch scan (universal_ble has one global scan
  session) and resume it when they finish. The watch self-restarts
  every 4 minutes so its unfiltered scan never outlives Android's scan
  timeout, after which Android silently moves the scan to opportunistic
  mode and delivers nothing (30 minutes through Android 13, 10 minutes
  from Android 14, 5 minutes observed on a field tablet). It also
  survives adapter off/on cycles.
- While its scan is believed running, the watch checks liveness every
  30 seconds: it probes `UniversalBle.isScanning()` (a host-side
  bookkeeping check, no radio use) and notes whether any advertisement
  arrived since the previous check. A scan the plugin no longer tracks,
  or one that was hearing advertisements and then heard none for a
  whole interval, is torn down and restarted through the same failure
  path as refresh/resume, so a restart that also fails reports
  watch-unavailable and hands off to the legacy backoff fallback. If
  the native stop that precedes a refresh or silence restart fails,
  the watch also reports unavailable, drops its request and leaves
  scan ownership faulted; no scan starts until the adapter recovers.
  Probe errors fail open (treated as alive) so an unprovable probe
  never churns the session, and a scan that has heard nothing since it
  started is not restarted for silence. Coverage limit: with no other
  BLE advertisers in range, a scan that Android moved to opportunistic
  mode is only caught by the 4-minute refresh — see
  `doc/AI_BLE_NOTES.md` ("Watch Scan Silent Death").
- `ConnectionManager` owns primary-scale wake recovery. Its existing machine
  snapshot listener detects sleeping-to-awake and arms the shared three-second
  deferred scale scan. On expiry it rechecks the current primary slot, machine
  connection and power mode; a scale connected during settling needs no scan.
  Wake-owned requests queued behind another connection attempt revalidate these
  conditions and Bengle slot ownership when executed, completing normally if
  recovery is no longer needed. Ordinary scale-only callers keep their existing
  queue semantics, including when coalesced with wake recovery.
  A supported preferred-scale watch re-arms on wake without a competing burst;
  watch failure retains the existing backoff fallback. Serial/WiFi and
  unsupported-watch platforms use settled scale-only discovery. With a preferred
  scale configured, recovery attempts only that scale: alternatives remain in
  inventory but do not create a picker or cancel retries when the preferred scale
  is absent or fails to connect. Without a preference, scale-only discovery keeps
  its normal selection policy. Explicit scans retain their picker behavior, and
  recovery never supersedes a pending user selection. `De1StateManager` only handles
  physical scale power/display operations and sleep/disconnect expectation marks.
  This preferred-only rule is limited to scale-only recovery: full automatic
  startup/machine-recovery scans retain their existing picker policy and may still
  pause preferred-scale retries when the preferred scale is missing. Broadening
  that policy is separate from the controlled USB-loss recovery fix.
  Rescheduling a pending legacy reconnect timer on wake preserves its already-counted
  tier; settling does not consume another tier. A genuine scan advances the next
  fallback once, preserving the 5s -> 10s -> 20s progression (60s cap).
- Watch-driven connects do **not** emit a `ScanReport` — they bypass
  the scan/report machinery entirely.
- The watch does not flip `scanningStream`, so no scanning indicator
  shows in the UI while it runs.

### Zombie-Link Detection (BLE transport)

A dead BLE link doesn't always deliver a disconnect event (observed on
Android: GATT writes time out forever while the app still believes it is
connected, and no recovery is possible without an app restart).
`UniversalBleTransport` detects this and emits `disconnected` itself —
which drives the normal disconnect cascade and, for machines, the
auto-reconnect above:

- **On a GATT operation timeout** it probes the OS connection state
  (async, never blocking the caller). An OS-confirmed drop declares the
  link dead; three consecutive timeouts force a teardown even if the OS
  still claims connected. A single timeout on a healthy link keeps the
  existing fail-fast behavior (profile-upload safety — see the comment on
  `UniversalBleTransport.write`).
- **On seeing its own deviceId advertising** while believed connected, it
  runs the same probe (throttled). Teardown is probe-confirmed only,
  because the transport is shared with scales/sensors and some peripherals
  legitimately advertise while connected.

### Gone-Device GATT Error Handling (BLE transport)

When a BLE write/read/subscribe hits a device that has already
 disconnected (scale powered off mid-session, Bluetooth adapter off on
 macOS, DE1 unplugged), `universal_ble` throws `UniversalBleException`
with error codes like `characteristicNotFound`, `deviceNotFound`,
`serviceNotFound`, `connectionTerminated`, `deviceDisconnected`, or
`unknownError`. The transport's `_handleGattError()` catches these,

1. Emits `ConnectionState.disconnected` (drives the normal disconnect cascade),
2. Drains the BLE queue (`clearQueue`) so pending writes don't pile up, and
3. Throws `DeviceNotConnectedException` so upper layers handle it gracefully
   instead of crashing.

GATT error 133 (`gattError`) is treated as transient — the queue is cleared
and a `BleTimeoutException` is thrown so `UnifiedDe1Transport` can retry via
`_handleBleTimeout`. The link is NOT declared dead for GATT-133.

Successful machine timeout recovery keeps the logical connection and existing
typed subscriptions alive. It retires callbacks and clears cached replay from
the old physical link before reconnecting, then restores notification
subscriptions, including Bengle samples when enabled. New snapshot subscribers
wait for fresh samples instead of receiving the previous link's cached snapshot.
If recovery fails, normal disconnection handling resumes.

### Crashlytics Error Filtering (telemetry)

The `DeviceNotConnectedException` thrown from `_handleGattError` and the raw
`UniversalBleException` can escape to the Flutter framework's global error
handlers (`FlutterError.onError`, `PlatformDispatcher.instance.onError`)
from fire-and-forget contexts — e.g. a `Timer.periodic` heartbeat callback
where nobody is awaiting the write Future. Without filtering, the
Crashlytics integration records these as FATAL crashes (false positives —
the transport already emitted `disconnected` and the device impl's
connectionState listener handles cleanup).

`isBenignFrameworkError()` in `lib/src/services/telemetry/crashlytics_error_filter.dart`
filters these from both framework error handlers:

- `DeviceNotConnectedException` (any kind)
- `UniversalBleException` with gone-device error codes
- `Exception('Queue Cancelled')` — from `universal_ble`'s `Queue.dispose()`
  when `clearQueue` cancels pending items

This is the safety net. Device implementations should ALSO catch
`DeviceNotConnectedException` at their write level for graceful recovery
(see [Best Practices](#best-practices)).

### Preferred Device Settings

Device preferences are stored via `SettingsController`:
- `preferredMachineId` — auto-set on successful machine connection
- `preferredScaleId` — auto-set on successful scale connection; serial-less USB HDS uses the durable `usb-hds:any` family selector rather than an attachment ID
- `preferredGrinderDeviceId` — auto-set on successful runtime grinder connection
- Configurable in Settings → Device Management

Serial-less USB Half Decent Scales keep their attachment-scoped runtime IDs for
inventory, commands and role ownership. Their auto-connect preference is the
family selector `usb-hds:any`, not a claim to identify the same physical scale
across reattachment. Only a completed scan with exactly one matching,
protocol-identified USB HDS not reserved as auxiliary may connect automatically.
Multiple eligible matches enter the normal scale picker. Family selection waits
for scan completion rather than connecting the first sighting, and uses the
existing scale-only scan recovery and bounded retries rather than BLE watching.
Stable serial-numbered USB scales and other transports keep exact preferences.
The native device-management page shows one serial-less USB HDS preference;
explicit connection pickers still list the individual physical attachments.
Settings API readback presents a unique matching attachment ID for existing
clients; durable settings and backups always retain the family selector.

Identity remains per transport. BLE and USB IDs for the same physical machine
are not aliased. If the BLE ID is preferred while Bluetooth is unavailable, a
discovered USB identity is offered for selection; selecting it persists that USB
ID. Later automatic startup and recovery scans can quick-connect
through the remembered USB record, with normal implementation validation and
scan fallback on failure. A physically attached Android USB machine bypasses
preference entirely (see "Android USB attach recovery") and persists its USB
ID as the preferred machine after a successful connection.

---

## Device-Specific Controllers

Device-specific controllers manage the lifecycle and state of individual device types. They handle the low-level connection mechanics; the ConnectionManager handles the policy of *when* and *which* device to connect.

### De1Controller

**File:** `lib/src/controllers/de1_controller.dart`

**Responsibilities:**
- Manages DE1 connection (manual, user-selected)
- Exposes machine state streams
- Handles steam/hot water/flush settings
- Manages shot settings and profile uploads

**Connection Flow:**
```dart
Future<void> connectToDe1(De1Interface de1Interface) async {
  _onDisconnect(); // Clean up any existing connection
  _de1 = de1Interface;
  await de1Interface.onConnect();
  _de1Controller.add(_de1);
  
  // Subscribe to machine streams
  _subscriptions.add(_de1.ready.listen(_initializeData));
  _subscriptions.add(_de1.connectionState.listen(_processConnection));
}
```

On each DE1 connection, the firmware flow estimation multiplier is read into the live session cache; legacy saved calibration overrides are inert and are never replayed during startup defaults. An explicit calibration write caches the **effective** multiplier derived from Decaid's register encoding (raw 130–2000, converted through the read scale) after acknowledgement when the session is unchanged. Successful transparent BLE recovery triggers a fresh, read-only firmware observation. An explicit write that spans recovery awaits a fresh observation after releasing the MMR gate. Failed or obsolete observations leave the session value unknown without blocking readiness or turning a successful write acknowledgement into a failure. Failed writes neither update the cache nor create a deferred write. Workflow provenance uses the current session cache, not a stored override.

**Key Streams:**
- `de1`: Current connected DE1 (or null)
- `steamData`: Steam settings
- `hotWaterData`: Hot water settings
- `rinseData`: Flush/rinse settings

### ScaleController

**File:** `lib/src/controllers/scale_controller.dart`

**Responsibilities:**
- Manages scale connection lifecycle (called by ConnectionManager)
- Processes weight and flow data
- Calculates low-lag Kalman control flow for weight-based decisions
- Calculates separately smoothed display flow for snapshots and shot history
- Exposes weight snapshots and connection state

**Note:** ScaleController does **not** auto-connect. Connection decisions are made by `ConnectionManager`. ScaleController only handles the mechanics of connecting to a specific scale.

Device implementations define their own readiness gate before `ScaleController`
adopts them. See [`device-notes/scales.md`](device-notes/scales.md).

#### Scale Power Settings

`scalePowerMode` controls automatic primary-scale power management on machine
state transitions: `displayOff` sleeps/wakes the display, `disconnect` disconnects
on sleep and permits recovery on wake, and `disabled` sends no sleep power
command. During graceful exit, `disabled` uses `TransportHandoffScale` when
available to release the transport without power-off; other drivers use their
normal disconnect. Manual disconnects and auxiliary cleanup keep their existing
behavior. See [terminal lifecycle teardown](AI_BLE_NOTES.md#terminal-lifecycle-teardown).

Settings changes need no restart and apply on the next transition or graceful
exit; they do not reverse a power action already taken while sleeping. Firmware
auto-sleep and operating-system force stops remain outside these guarantees.

Decent Scale sleep is capability-gated but never intentionally disconnects a healthy link. After a connection is confirmed the scale runs an unawaited profile negotiation: the canonical LED ON/status command (`0A 01`, heartbeat byte `00`) followed by the HDS `0x22` voltage probe. Only a valid `0x22` response promotes the connection to Half Decent Scale capabilities (extended commands and power off). `displayOff` sends the shared `0A 00` display-off command and keeps the connection for unknown, original and pre-modern HDS scales; proven HDS SoftSleep (`0A 04`) is attempted first and falls back to `0A 00` on failure. Wake restores the same connection (`0A 01`, or `0A 04 00` then `0A 01` after SoftSleep). Decent Scale no longer advertises `DisconnectToSleepScale`, so `De1StateManager` does not mark it sleeping on machine sleep. Power-off is withheld unless the profile proves support. Capabilities are re-confirmed on every physical connection and are discarded if a response arrives after a reconnect. The reported device name follows the same negotiation: a promoted connection reports `Half Decent Scale`, and an unknown or original identity reports `Decent Scale`. Because negotiation finishes after the connected event, a late promotion emits a `DeviceNameChangeCapable.nameChanges` event and `/ws/v1/devices` pushes a fresh snapshot with the same device ID and state; repeated HDS or weight frames do not. Remembered-device records capture the name at the connected event, so a scale promoted later stays stored as `Decent Scale`. Discovery and remembered-device matching still key on the advertised BLE name, which both products share as `Decent Scale`.

**Connection Flow:**
```dart
Future<void> connectToScale(Scale scale) async {
  _onDisconnect();
  _scaleConnection = scale.connectionState.listen(_processConnection);
  _scaleSnapshot = scale.currentSnapshot.listen(_processSnapshot);
  await scale.onConnect();
  _scale = scale;
}
```

**Key Streams:**
- `connectionState`: Scale connection status (`BehaviorSubject<ConnectionState>`)
- `weightSnapshot`: Processed weight data with flow calculation
- `currentConnectionState`: Synchronous getter for current state

### SensorController

**File:** `lib/src/controllers/sensor_controller.dart`

**Responsibilities:**
- Manages sensor connections (basket sensors, debug port)
- Auto-connects to first found sensor
- Exposes sensor data streams

**Pattern:** Mirrors ScaleController auto-connect logic

Named sensor behavior lives in
[`device-notes/sensors.md`](device-notes/sensors.md).

Decent Temp publishes `connected` only after the temperature service is
discovered and notifications are subscribed. Concurrent connect requests share
one initialization. A disconnect cancels that attempt: the shared connect
future fails with `StateError` immediately, so REST/WS callers cannot report a
connected outcome for a cancelled attempt, and every coalesced caller observes
the same failure. The published state also flips to `disconnected` at
cancellation start, before native teardown finishes, so the REST/WS
already-connected shortcut cannot return a stale connected outcome during
retirement. Teardown runs once (overlapping disconnects share one transport
close), and no `connected` state is published for a cancelled generation. A
teardown failure is reported through `disconnect()` with its original error;
it is never lost as an unobserved asynchronous error.

Connect requests are never queued behind a disconnect: while a disconnect or
its teardown is pending, they fail promptly with a `StateError`
recovery-in-progress result. A cancelled attempt that is still running when
the disconnect's bounded initialization wait (`initializationTeardownWait`)
expires is likewise quarantined — further connects fail promptly instead of
silently joining the cancelled work — until that attempt settles. The
production BLE admission transport deliberately keeps native ownership until
teardown is confirmed, and confirmed teardown has no total deadline, so the
`disconnect()` future itself may remain pending; new requests do not join it.

Every failed teardown — an ordinary disconnect, a failed initialization
cleanup, or a failed late-link retirement — keeps the connection quarantined
until a later cleanup is confirmed. While quarantined, connect requests fail
promptly: the first starts one internal cleanup attempt, concurrent requests
join it, and none of them wait for it; no automatic reconnect is chained.
A successful explicit disconnect is itself a confirmed cleanup and clears the
quarantine; otherwise, once a background cleanup is confirmed, a fresh
explicit request may initialize. A failed cleanup keeps the quarantine and a
later request starts another attempt.

Notification callbacks are fenced by connection generation, and a subscription
installed by a cancelled attempt is removed best-effort when it completes. A
cancelled attempt whose connect finishes after teardown ends retires the link
it may have opened (joining an in-flight teardown or issuing one more
confirmed teardown) before it settles; the quarantine ensures no replacement
generation can be affected. A failed retirement is never reported as
recovered. A transport that reports `disconnected` during initialization
fails that connect; a link loss after `connected` is published is handled as
an ordinary disconnect.

`PluginDeviceService` is a `DeviceDiscoveryService` that publishes `PluginScale`,
`PluginGrinder`, and sensor adapters registered by plugin generations. They enter
the normal `DeviceController` discovery inventory and the matching
`ScaleController`, `GrinderController`, or `SensorController` lifecycle. Public identity
comes from plugin id, declared driver id, and plugin-local instance id; unload
removes the retiring generation without changing that identity for a later
reload. Plugin connection handlers must complete protocol initialization before
the device reports `connected`. Registrations are runtime-only; sensor
registrations are not added to remembered-device selection.

Plugin-backed Grinder devices use the same generic controller and
REST/WebSocket lifecycle. `GrinderController` owns one selected runtime
`GrinderDevice`, its latest validated snapshot, and command forwarding.
Replacement disconnects the old instance and generation-fences late
publications. `ConnectionManager.connectGrinder()` connects
`preferredGrinderDeviceId` only when the device appears in a normal scan after
machine and primary-scale selection resolves. Grinder failures do not change
machine or scale connection status.

Runtime grinder identity is not equipment metadata. Persisted `Grinder.id` is a
UUID used by `/api/v1/grinders` and workflow records; `GrinderDevice.deviceId`
identifies the live transport/plugin device. Fixed controls and session
overrides are published with `context.publishInfo({controls, surfaces})` and
validated by the shared `PluginDeviceSurfaceAuthority`. The connected Grinder
info endpoint projects those validated controls and surfaces; inventory and
snapshots do not contain them. Plugin settings remain owned by the plugin's
namespaced KV store.

The opt-in [E64 WebSocket plugin](https://github.com/MaxRink/decaid-e64ws-plugin)
is an external `type: "grinder"` consumer targeting the current Decaid `main`
baseline. Its initial network boundary is read-only: state, configuration,
machine information, and log reads are allowed; motor, calibration, and
configuration-write commands remain unavailable.

### Bengle EBus tap

See [`device-notes/bengle.md`](device-notes/bengle.md#ebus-tap).

### RememberedDevicesController

**File:** `lib/src/controllers/remembered_devices_controller.dart`

Persists devices the user has connected to (machine + scale) so they stay
visible — marked **unavailable** — when they're not currently present, instead
of vanishing. Cross-transport (BLE/USB/WiFi) by construction.

- **Registry:** `{id, name, type}` per device, persisted as a JSON list in the
  settings layer (`SettingsService.rememberedDevices`), mirroring the
  preferred-device persistence pattern. Loaded on `initialize()`.
- **Observation:** consumes two `Stream<RememberedDevice?>` (machine, scale);
  `main.dart` wires these from `De1Controller.de1` and
  `ScaleController.connectionState` (+ `connectedScale()`), reading
  `{id, name, type}` off the connected device. A null emission (disconnect)
  does **not** forget — the device stays remembered.
- **Availability:** computed at the API layer. `DevicesStateAggregator` /
  `DevicesHandler` merge discovered devices, the actively connected primary scale
  and grinder, and connected auxiliary scales
  (`available: true`) with remembered devices that aren't present
  (`available: false`, `state: "disconnected"`) via the shared
  `buildAvailabilityDeviceList`. The aggregator re-emits when the registry or
  connected scale/grinder or auxiliary sessions change. `DeviceController` itself
  stays discovery-only.
- **Forget:** `RememberedDevicesController.forget(id)`, exposed as
  `PUT /api/v1/devices/forget` (deviceId in body/query). A GUI Forget control
  lives in the web skin (separate repo), driven by this endpoint.
- **Identity:** by `deviceId`, stable per transport (BLE MAC, WiFi `wifi:<host>`,
  serial USB stable id or — on macOS where vid/pid is unreadable — the port
  path). Moving a USB device to a different physical port yields a new id (new
  remembered entry); Forget removes the stale one.

### Connected-session device information

Devices may implement the optional `DeviceInformationCapable` interface for
connected-session metadata. The Devices page follows that stream and replaces
subscriptions when a same-ID device instance is rebuilt during reconnect.
REST clients read connected-scale metadata from `GET /api/v1/scale/info`.
The `/api/v1/devices` and `/ws/v1/devices` inventories remain inventory-only:
they do not include `deviceInfo` or emit updates for metadata refreshes.

Skale reads the standard Device Information Firmware Revision String
(`0x180A` / `0x2A26`) as best-effort metadata after service discovery. Missing,
empty, malformed, late, or failed reads do not fail the scale connection. The
opaque revision is cleared on disconnect and is display-only; Decaid does not
download or install Skale firmware.

Skale also reads the standard Battery Level characteristic (`0x180F` / `0x2A19`)
on connect and every 30 minutes while connected. Only a single-byte value in
the device-reported `0..100` range is published; unavailable or invalid reads
clear the connected-session value. Battery metadata is nullable and appears in
the Devices UI and the connected-scale `GET /api/v1/scale/info` response when
available.

### Bengle integrated scale

See [`device-notes/bengle.md`](device-notes/bengle.md#integrated-scale).

---

## Connection Flow

### Quick Connect

Before running a full scan, `ConnectionManager._connectImpl` tries a
**machine-only quick-connect** — a direct connection to the preferred machine
from remembered-device metadata, without scanning:

```
ConnectionManager._connectImpl()
  |
  +-- Publish connectingMachine phase (UI shows spinner, not Retry)
  |
  +-- Look up preferred machine in RememberedDevicesController
  |
  +-- deviceScanner.tryQuickConnect(machineRemembered)
  |     |- BLE: getSystemDevices (Apple) / direct connect (Android)
  |     |      -> BleDevice + UniversalBleTransport + DeviceFactory.create()
  |     |      -> transport.connect() -> device.onConnect() -> identity check
  |     |      -> return connected Device or null
  |     |
  |     |- Serial: open SerialPort(storedPath) -> _detectDevice()
  |     |         -> verify match -> onConnect() -> return Device or null
  |     |
  |     +-- WiFi: WifiScaleDiscoveryService.tryQuickConnect()
  |            (returns null — WiFi scales use deferred discovery)
  |
  +-- If machine returned:
  |     |- de1Controller.adoptDevice()
  |     |- Bengle → attach integrated BengleVirtualScale
  |     |- DE1 + preferred scale configured → schedule preferred scale reconnect
  |     |- DE1 + no preferred scale → arm deferred scale-only scan (~3s delay)
  |     +-- publish ready. DONE (no scan fallthrough).
  |
  +-- If machine null -> fall through to ScanOrchestrator.runScan()
       (existing scan -> match -> EarlyConnectWatcher -> connect)
```

Scales are **excluded** from quick-connect. The machine-only critical path
publishes ready immediately after machine adoption, then kicks off background
scale discovery:

- **Preferred scale configured:** `_maybeSchedulePreferredScaleReconnect()`
  (exponential backoff: 5s → 10s → 20s → 40s → 60s cap)
- **No preferred scale:** `_armDeferredScaleScan()` (single deferred
  scale-only scan after ~3s, same delay as the post-wake reconnect)

Quick-connect is reserved for automatic startup and recovery. Android
USB-attach recovery probes the attached device directly instead of
quick-connecting when the scanner supports `UsbAttachProbe` (see "Android USB
attach recovery"). Explicit native, REST, and WebSocket scans call
`scanAndConnect()` and always scan before applying policy. The phase stream shows
`idle → connectingMachine → ready` on success. On failure:
`connectingMachine` is published before the attempt, then phase falls
through to `scanning` (existing scan path).

Android serial discovery replaces a registry entry when quick-connect detects
a new device instance with the same `deviceId`, so REST and WebSocket inventory
never retain the disconnected instance beside its connected replacement.

### Initial App Startup

```
1. main.dart
   ↓
2. Create discovery services with device mappings
   ↓
3. Create DeviceController(services), De1Controller, ScaleController,
   GrinderController, AuxiliaryScaleRegistry, SensorController
   ↓
4. Create RememberedDevicesController, initialize (loads + migrates registry)
   ↓
5. Create ConnectionManager(deviceController, de1Controller, scaleController,
   grinderController, auxiliaryScaleRegistry, settingsController, rememberedDevices)
   ↓
6. runApp(AppRoot(...)); AppRoot creates an inert AppStartupCoordinator
   retained across keyed MyApp recreation
   ↓
7. OnboardingView displayed (conditional steps from one typed descriptor list:
   android-warning → welcome → login → shot-upload → permissions →
   initialization → import → scan; see `doc/onboarding.md`)
   ↓
8. After prior setup/permission stages resolve, the onboarding entry hook
   starts the coordinator independently of the initialization widget.
   DeviceController and local WebUI initialize concurrently; Android foreground
   ownership follows core setup. Plugins and remote skins run in the background.
   ↓
9. Initialization observes the shared Future; import/scan retain a readiness
   guard if the initialization stage is omitted. Blocking discovery failure
   offers explicit retry without mounting the scan; partial discovery failure
   advances with a persistent recovery notice in that guard.
   ScanFlowView calls connectionManager.connect()
   ↓
10. ConnectionManager: machine-only quick-connect (preferred machine)
     -> publish connectingMachine -> BLE/serial tryQuickConnect ->
     adoptDevice -> Bengle virtual scale / deferred scale scan ->
     publish ready. On failure: fall through to full scan.
   ↓
11. Status stream (QC success): idle -> connectingMachine -> ready.
     Status stream (QC failure): idle -> connectingMachine -> scanning ->
     connectingMachine -> connectingScale -> ready.
     ↓
12. On `ready`, onboarding completes -> navigates to LauncherView, then pushes
    SkinView on top when the platform supports an in-app WebView, the device
    isn't a degraded Android (SDK < 31), the skin server is serving, and the
    launcher route captured at navigation is still the visible route.
    Degraded/unsupported devices, and a **Skip device setup** exit, stay on the
    launcher (browser hero card). Completion is recorded durably at that
    terminal transition only; leaving the import screen no longer records it.
```

If multiple machines or scales are found without a preferred device set, ConnectionManager emits `pendingAmbiguity: machinePicker` or `scalePicker`, and the UI shows a picker dialog.

### Reset Onboarding (Setup Replay)

Advanced → **Reset onboarding** re-arms the setup presentation for the next cold
launch without touching accounts, consent, plugin settings, preferences,
profiles, data, devices, skins or OS permissions. The action only writes the
one-shot `onboardingReplayRequested` preference, so the running session stays
usable and a keyed `MyApp`/`AppRoot` restart cannot consume the request before
the operator closes the app. Cancel writes nothing, a repeated request is
idempotent, and a failed write is reported instead of acknowledged as success.

`main()` applies an armed request once per process through
`SettingsController.consumeOnboardingReplayRequest()`, which delegates the
presentation-only reset to `resetOnboardingPresentationProgress()`. That entry
point is the shared, non-destructive half a future new-owner reset reuses. The
startup order is deliberate:

1. The legacy shot-upload `AutoUpload` migration runs first, so it cannot
   swallow the re-armed shot-upload step.
2. An armed replay clears `onboardingCompleted`, `accountStepSeen`,
   `androidWarningDismissed`, `shotUploadStepSeen` and the versioned step-ID
   progress record, then the marker. The cached progress is reset only after
   those presentation writes succeed, so a failed progress write leaves the
   cached progress untouched and the marker armed for the next launch to retry.
   A failed record clear does the same. The marker is cleared last: a
   marker-clear failure after a successful progress reset leaves the cached
   progress already reset and the request still armed, so the next cold launch
   replays again. That repetition is harmless; it is not an untouched cache.
3. The CLI `--force-onboarding` / `--bypass-onboarding` flags keep the last word
   for the launch they were passed to.

Eligibility is unchanged: welcome and import return through
`onboardingCompleted`, account login only for an unlinked installation,
shot-upload only after a successful link, and the platform warning only where
it applies. Replay resets the versioned presentation progress; it never resets
the underlying settings, and a bundled-skin or device chooser must preselect the
real current value so skipping or continuing it changes nothing.

### Live Discovery During Scanning

While the scan is active, the onboarding scan lists the recognized Decent
machines and scales it has found, grouped by the roles Machine and Scale and
labelled with each device's own display name. Duplicate `deviceId` values are
collapsed, distinct devices that share a display name stay distinct, and
missing or blank names fall back to a role label. Long names are ellipsized
inside a bounded, scrollable region that follows the device stream for
additions, renames and removals. When nothing is recognized, the scan says it
is still looking for a Decent machine. The
list is informational: it is read-only during the active scan, never presents
Bluetooth addresses or unsupported peripherals, and makes no connection or
preference call. `ConnectionManager` keeps ownership of connection decisions,
and completed discovery still uses the existing machine and scale pickers with
`selectMachine`/`selectScale`.

### Leaving Initial Discovery

The onboarding scan offers **Skip device setup** immediately while scanning,
while connecting, in the picker, and in the empty, error, Bluetooth-unavailable
and troubleshooting states. Scanning and connecting also explain that the
machine can be connected later from the dashboard. The same skip wording is
used by the 16-second
**This is taking a while...** sheet and by `ScanResultsSummary`.
`LauncherScanPage` keeps **Cancel** and receives no onboarding help copy. The
skip action is presented as a secondary/outline control while scan progress and
connection actions use the theme's primary treatment.

`ScanFlowView` owns exit cancellation for both onboarding and `LauncherScanPage`.
Skip/Cancel actions finish the flow before calling
`ConnectionManager.cancelActiveScan()` and `DeviceController.stopScan()`, then
invoke the caller's navigation callback. System back takes that same exit only
where the view is the Back owner: standalone `LauncherScanPage`, and the
onboarding scan stage when no previously visited safe step exists, where it keeps
its own `PopScope(canPop: false)`. While a safe step is available the wizard owns
system back, returns to that step, and the scan stage installs no competing
`PopScope`; the unfinished scan is then cancelled exactly once by its disposal,
with no skip callback and no flow completion. Disposal of an unfinished scan also
cancels it. Late status, discovery, guardian events and the threshold timer
cannot restart the flow or invoke `onConnected` after exit. Successful `ready`
auto-navigation does not cancel connected devices or their follow-up work.
`OnboardingController` also ignores advancement and pending initialization after
disposal so closed subjects cannot receive late completions, and a callback that
carries a superseded `StepVisit` cannot move a newer visit. The onboarding scan
exit is a controller transition, so skipping device setup records completion
before the wizard leaves and never marks device setup as performed.

### Back navigation inside onboarding

`OnboardingView` offers an accessible **Back** action only when a previously
visited, revisit-safe step exists, and its `PopScope` routes system back through
the same `OnboardingController.back()`. That same condition decides which surface
owns the system Back gesture: while a safe step exists only the wizard handles it,
and with none the current stage keeps its own exit, which for the scan is
cancel-then-skip. Back never re-enters a side-effect stage
(permissions, initialization, import, scan), so it cannot re-request OS
permissions, restart a scan, re-import files or reinitialize services. Forward
navigation re-enters stages normally, which is how a resumed or returning launch
re-establishes real readiness instead of trusting stored progress.

### Explicit Retry from Native Device UI

The legacy `home_feature` StatusTile reconnect affordance is retired. Native
scan and retry controls call `scanAndConnect()`, so they perform a complete
scan before filling missing slots. The launcher’s **Connect your machine** hero
opens `LauncherScanPage`, which reuses this scan-first flow.

### Machine Wake → Scale Reconnect Flow

```
1. Machine state: sleeping → idle
   ↓
2. De1StateManager._handleScalePowerManagement() detects transition
   ↓
3. Check if scale connected → NO, scalePowerMode == disconnect → YES
   ↓
4. Call `connectionManager.connect(scaleOnly: true)`
   ↓
5. Scan runs, preferred scale connected automatically
```

---

## State Management

### Device Connection States

**Enum:** `ConnectionState` (defined in `lib/src/models/device/device.dart`)

```dart
enum ConnectionState {
  discovered,
  connecting,
  connected,
  disconnecting,
  disconnected,
}
```

**Lifecycle:** `discovered → connecting → connected → disconnecting → disconnected`

- `discovered` — device created by discovery service, never connected
- `connecting` — connection in progress
- `connected` — connection established
- `disconnecting` — disconnection in progress
- `disconnected` — was connected, connection lost or explicitly closed

### State Transitions

**Devices:**
```
discovered → connecting → connected → disconnecting → disconnected
```

**Controllers:**
- Subscribe to device `connectionState` stream
- Update internal state on transitions
- Clean up resources on disconnect

### De1StateManager Integration

**File:** `lib/src/controllers/de1_state_manager.dart`

The De1StateManager is the central orchestrator for machine state changes and related behaviors:

**Responsibilities:**
1. Listen to machine state transitions
2. Manage scale power based on state transitions
3. Handle gateway mode logic (full/tracking/disabled)
4. Manage shot tracking in tracking mode
5. Navigate to realtime features in disabled mode

**Dependencies:**
```dart
De1StateManager({
  required De1Controller de1Controller,
  required DeviceController deviceController,
  required ScaleController scaleController,
  required WorkflowController workflowController,
  required PersistenceController persistenceController,
  required SettingsController settingsController,
  required GlobalKey<NavigatorState> navigatorKey,
})
```

**Key Methods:**
- `_handleSnapshot(MachineSnapshot)`: Processes all machine state updates
- `_handleScalePowerManagement(MachineState)`: Manages physical scale sleep/wake

### DE1 firmware update notice

When a connected machine reports a known DE1 model (not `Unknown` and not
Bengle, including degraded DE1-compatible connections), a valid non-zero
reported serial in the signed 32-bit range, and a positive numeric reported CPU
firmware build below 1337, Decaid shows a one-time non-modal host notification
on that affected machine. It explains that older firmware can occasionally skip
the first profile step and that the bundled profiles no longer include the
workaround, and recommends firmware 1358 or newer. The check reads only the
reported connection identity: it performs no extra machine I/O, blocks neither
brewing nor connection, starts no firmware update, and offers no action
buttons. Effective identity overrides do not make an unknown, placeholder, fake,
invalid, out-of-range, or `FFFFFFFF` raw identity eligible.

The notice is not shown for Bengle or for DE1 firmware 1337 and above. It is a
session-only host entry, excluded from the persisted notification array so old
builds keep reading the same snapshot and no stale warning is restored after
restart. It is hidden synchronously when the machine disconnects or reports
unaffected or unidentified hardware, without writing storage or waiting behind
an unrelated notification save, and a pending unrelated save cannot resurrect
it. Unrelated plugin, account, and app-update notices and their read state are
preserved. The DE1 entry has a dedicated runtime host slot: account migration
and app updates keep their two reserved host slots in either arrival order, and
a third ordinary host source is still rejected.

One nudge per machine is remembered by a hash of the reported serial in the
existing notification snapshot's optional `de1FirmwareSeen` field and retained
when the notice is hidden. The session notice is shown only while the machine is
current, before its seen token is persisted; delivery records the token in
memory immediately so a running app does not duplicate it. A failed persistence
attempt does not hide the delivered session notice or block a future launch
from notifying again, and any later save retries persisting the token. A
delivery that is cancelled or superseded before it is displayed never records a
seen token. Seen machines are not re-nudged after reconnects, duplicate
connection events, or restarts, while a second affected DE1 gets its own nudge.
The decision uses the controller's current connected DE1 and connection
generation rather than only the last stream event. Actionless session notices
need no action binding.

### Legacy DE1 identity resolution (post-connect)

See [`device-notes/de1.md`](device-notes/de1.md#legacy-identity-resolution).

### Espresso tare confirmation

`ShotSequencer` tares the scale only while the machine is getting ready (`preparingForShot`), and never once preinfusion or pouring has started. `preparingForShot` covers the DE1 heating and stabilising substates, the same before-flow phase in which de1app auto-tares. Sending no tare during flow means a tare cannot zero coffee that has already reached the cup.

When the machine starts getting ready, the sequencer sends a tare whenever a scale is connected, even if the scale has not reported a fresh reading yet. The tare is confirmed by a reading within 0.5 g of zero that comes from the current scale connection and arrives after the request. Readings from before the request, or from a replaced scale, never confirm it. Until it is confirmed, recorded weight and weight flow are held at 0, and stop-at-weight and weight step exits see nothing.

While the tare is unconfirmed, the sequencer sends another one at the scale's tare retry interval, up to six attempts. The interval is 1 s by default; a driver can declare its own by implementing `TareRetryIntervalScale`, and `EurekaScale` declares 1.5 s because the Eureka Precisa takes about a second to apply a tare. A reading more than 0.5 g from zero after confirmation (for example a cup placed during warm-up) clears the confirmation at once, so frames built after it are masked, and starts a new round of tares with the same interval as a holdoff.

The decision is made when flow starts:

- Zero confirmed, and the latest reading still within 0.5 g: stop-at-weight is armed.
- `blockOnNoScale` enabled and zero not confirmed: the shot is aborted with an `abort` decision, reason `tareUnconfirmed`, the machine is sent to idle, and no shot is saved. This includes a connected scale that never reports. If all six preheat attempts fail, the abort happens during preheat instead. Losing or replacing the scale while the tare is unconfirmed aborts the same way.
- `blockOnNoScale` disabled and zero not confirmed: stop-at-weight is disabled for the shot, the same as losing the scale, and the target volume fallback applies when one is configured.

A tare sent during preheat can still land after flow starts, and the scales give no acknowledgement of when, or whether, a tare was applied. As best-effort detection, for two seconds after the last tare was sent, a reading that falls more than 1 g below the previous one during flow is treated as a late tare. It is handled like losing the scale after a confirmed tare: the shot continues without stop-at-weight. This does not bound the loss: a tare that lands later than that, or while less than 1 g is in the cup, is not detected and shifts the measured yield. The maintainer accepted this residual risk for #1243; a tare acknowledgement and shared confirmation contract are tracked in #1260.

When a tare is confirmed, the scale controller's flow estimators are reset and the confirming reading's flow is zeroed. Otherwise a tare that lands on a cup still reading its weight leaves a large negative flow followed by a positive overshoot lasting several seconds.

Losing the scale after a confirmed tare keeps the existing behaviour: the shot continues without stop-at-weight. Full gateway mode never tares. Cleaning and calibration shots never enable `blockOnNoScale`.

### Guarded plugin machine actions

The REST machine-state route has an opt-in guarded body for an external Skale
plugin's brewing-scale controls. `GET /api/v1/scale/connections` supplies the
primary scale's physical device ID and opaque connection and selection
identities under its `primary` property. A
guarded espresso start requires the captured machine connection and
generation, an idle machine state, an inactive group-head controller, the same
primary scale connection, and a non-full gateway. These preconditions are
rechecked immediately before the queued write and again at the wire dispatch
boundary inside the machine transport.

The generation a guarded action is fenced to advances with the adopted
connection and with every transport session change, so a captured request
recovered in place by an earlier write is stale rather than silently accepted.
Machine state for the guard comes from the live session's state notifications,
not from the last shot sample, so a sleep notification without a following
sample rejects a start. A guarded state write is never replayed after a
transport recovery. A transport that cancels a guarded write at its dispatch
boundary (`BleGuardedWriteCancelledException` or
`SerialGuardedWriteCancelledException`) is reported as the same
`409 guarded_action_rejected`, not a `500`, and no stack trace is returned; the
same status covers a guarded request that arrives when no machine is connected.

A guarded espresso-to-idle stop requires the corresponding espresso state
and source identity. It goes directly through the machine request path so a
full gateway or queued-start backpressure cannot delay the stop. The hardware
request remains asynchronous. Every accepted idle stop advances a controller
cancellation epoch, so an older queued guarded start cannot run after the
stop. Non-primary source requests are rejected with 409. Auxiliary and dosing
projection work is separate and does not change this primary-only policy.
Legacy bodyless and
ordinary unguarded requests retain their existing behavior.

### Hot water stop-at-weight

See [`device-notes/de1.md`](device-notes/de1.md#hot-water-stop-at-weight).

---

## Connection Policy

All connection decisions are centralized in `ConnectionManager`. Individual controllers (De1Controller, ScaleController) only handle the mechanics of connecting/disconnecting.

### Preferred Device Policy

ConnectionManager uses `SettingsController` to read preferred device IDs:

1. **Preferred device set + found during scan** → auto-connect (during discovery for automatic recovery; after discovery completes for explicit scans)
2. **Preferred device set + not found, but others available** → show picker dialog
3. **No preferred device, 1 found** → auto-connect silently
4. **No preferred device, multiple found** → show picker dialog
5. **No devices found** → stay idle

Preferred device IDs are auto-saved on successful connection and can be managed in Settings → Device Management.

### Machine vs Scale Connection

- Connected machine and scale slots are preserved; alternatives discovered by a scan never replace them automatically.
- Machine policy resolves before scale policy so Bengle's integrated scale always wins; selecting or reconnecting Bengle hands off an attached external scale to the integrated scale.
- If no machine is found, a missing unambiguous scale still connects; phase remains `idle` and the scan UI shows the partial result.
- Machine selection continues deterministically into the retained scale phase from the same scan.
- Scale ambiguity pauses preferred-scale reacquisition until the user selects a scale; successful selection updates the preferred ID used by future watches.
- **Scale failures are non-blocking** — if scale connection fails, machine stays connected and phase stays `ready`
- **Scale-only reconnect** — `connect(scaleOnly: true)` skips the machine phase and retains automatic preferred-scale recovery behavior (used by ConnectionManager's settled wake recovery)

---

## Error Surfacing

BLE errors (connect failures, mid-session disconnects, adapter-level problems) emit on `ConnectionManager.status` as a structured `ConnectionError`. The error appears on `ws/v1/devices` as `connectionStatus.error`. See [`doc/Api.md`](Api.md) and [`doc/Skins.md`](Skins.md#handling-connection-errors) for the taxonomy and skin contract.

When wiring a new app-initiated disconnect call site, precede the disconnect with `ConnectionManager.markExpectingDisconnect(deviceId)` so the resulting disconnect event doesn't fire a `scaleDisconnected` / `machineDisconnected` error. A 10s TTL safety timer clears stale expectations if the disconnect event never arrives.

---

## Adding New Devices

### Step-by-Step Guide

#### 1. Define Device Interface

Create an interface in `lib/src/models/device/`:

```dart
// Example: New temperature sensor
abstract class TemperatureSensor implements Device {
  Stream<double> get temperature;
  Future<void> setTargetTemperature(double temp);
}
```

#### 2. Implement Concrete Device

Create implementation in `lib/src/models/device/impl/`:

```dart
class AcaiaTemperatureSensor implements TemperatureSensor {
  final BLETransport _transport;
  
  static const String serviceUUID = "ACAIA-TEMP-SERVICE-UUID";
  
  AcaiaTemperatureSensor({required BLETransport transport})
    : _transport = transport;
  
  @override
  Future<void> onConnect() async {
    // Subscribe to BLE characteristics
  }
  
  @override
  Future<void> disconnect() async {
    // Clean up subscriptions
  }
  
  // ... implement temperature methods
}
```

#### 3. Add Device Mapping

Update `main.dart`:

```dart
services.add(
  UniversalBleDiscoveryService(
    mappings: {
      // ... existing mappings
      AcaiaTemperatureSensor.serviceUUID.toUpperCase(): (t) async {
        return AcaiaTemperatureSensor(transport: t);
      },
    },
  ),
);
```

#### 4. Create Controller (Optional)

If device requires specialized logic, create controller:

```dart
class TemperatureController {
  TemperatureSensor? _sensor;

  /// Called by ConnectionManager when a sensor should be connected.
  Future<void> connectToSensor(TemperatureSensor sensor) async {
    _sensor = sensor;
    await sensor.onConnect();
    // ... subscribe to streams
  }

  void dispose() {
    // ... cancel subscriptions
  }
}
```

**Note:** Connection decisions (when to connect, which device) should be handled by `ConnectionManager`, not by the device-specific controller.

#### 5. Add API Handler (Optional)

Create handler in `lib/src/services/webserver/`:

```dart
class TemperatureHandler {
  final TemperatureController _controller;
  
  void addRoutes(ShelfPlus app) {
    app.get('/api/v1/temperature', () async {
      final temp = await _controller.getCurrentTemperature();
      return {'temperature': temp};
    });
  }
}
```

#### 6. Update OpenAPI Documentation

Add endpoints to `assets/api/rest_v1.yml` and `websocket_v1.yml`.

---

## Best Practices

### Transport Abstraction

Always depend on interfaces, not concrete implementations:

```dart
// ✅ Good
class MyDevice implements Device {
  final BLETransport _transport;
  
  MyDevice({required BLETransport transport}) : _transport = transport;
}

// ❌ Bad
class MyDevice implements Device {
  final UniversalBleTransport _transport; // Coupled to specific implementation
  
  MyDevice({required UniversalBleTransport transport}) : _transport = transport;
}
```

### Stream Cleanup

Always cancel subscriptions in `dispose()` methods:

```dart
class MyController {
  StreamSubscription<Device>? _deviceSubscription;
  
  MyController() {
    _deviceSubscription = deviceStream.listen(...);
  }
  
  void dispose() {
    _deviceSubscription?.cancel();
    _deviceSubscription = null;
  }
}
```

### Error Handling

Use `catchError` for non-critical operations:

```dart
// Scale power management - don't crash if scale disconnected
scale.sleepDisplay().catchError((e) {
  _logger.warning('Failed to sleep scale display: $e');
});
```

Use `try-catch` for critical operations:

```dart
// Device connection - need to handle error gracefully
try {
  await device.onConnect();
} catch (e) {
  _logger.severe('Failed to connect to device', e);
  // Show user error message
}
```

**Scale writes must catch `DeviceNotConnectedException`.** When a BLE
write hits a disconnected device, the transport's `_handleGattError`
throws `DeviceNotConnectedException`. This can escape from fire-and-forget
contexts (Timer.periodic heartbeat callbacks, unawaited Futures) and reach
the framework error handler. Catch it at the lowest-level write helper so all
command paths are covered:

```dart
// ✅ Good — single catch point in _writeCommand / _safeWrite
Future<void> _writeCommand(List<int> commandBytes) async {
  try {
    await _device.write(serviceId, charId, _buildCommand(commandBytes));
  } on DeviceNotConnectedException {
    // Transport already emitted disconnected; the connectionState
    // listener handles cleanup.
  }
}
```

```dart
// ❌ Bad — bare _transport.write() without catch; crashes if scale
// disconnected mid-session
Future<void> tare() async {
  await _transport.write(serviceId, charId, Uint8List.fromList([0x10]));
}
```

The framework error handler filter (`isBenignFrameworkError`) is the safety
net — but scale-level catches are defense-in-depth and keep the log trace
informative (`.info` level rather than silently swallowed).

### State Broadcasting

Use `BehaviorSubject` for stateful streams:

```dart
final BehaviorSubject<ConnectionState> _connectionController =
  BehaviorSubject.seeded(ConnectionState.discovered);

Stream<ConnectionState> get connectionState => _connectionController.stream;
```

### Initialization Order

Controllers must be created before state managers:

```dart
// main.dart
final deviceController = DeviceController(services);
final de1Controller = De1Controller(controller: deviceController);
final scaleController = ScaleController(controller: deviceController);

// app.dart
final stateManager = De1StateManager(
  deviceController: deviceController,
  de1Controller: de1Controller,
  scaleController: scaleController,
  // ...
);
```

---

## Debugging Tips

### Install published Bengle firmware

Connect a compatible Bengle over USB or Bluetooth, then open Machine Debug.
**Check stable firmware** opens the stable release dialog. Use **Check beta firmware**
for prereleases. **Update from file** opens the local file picker.
New releases in a supported format do not require a new Decaid build.

1. Select the release and choose **Prepare install** to download and verify it.
2. Check the machine serial and proposed build. Read and acknowledge any warnings
   before choosing **Install now**. If you are unsure about compatibility, contact
   Decent support before continuing. Reinstalling the current build or installing
   an older build requires acknowledging the corresponding warning.
3. Wait for **Firmware staged** before restarting the Bengle. After restarting,
   reconnect and check the running build in Machine Debug.

If the install outcome is unknown, firmware may have been erased or only
partially written. Check the machine before retrying. If the update fails or you
cannot confirm the running build, contact Decent support for recovery guidance.

### Enable Detailed Logging

Set log level in settings UI or SharedPreferences:

```dart
// Settings → Log Level → FINEST
Logger.root.level = Level.FINEST;
```

Logs are written to:
- **All platforms:** `<app_documents>/log.txt`

### Inspect Device Stream

Add temporary logging in DeviceController:

```dart
_deviceStream.listen((devices) {
  _log.info('Current devices: ${devices.map((d) => d.name).join(", ")}');
});
```

### Check ConnectionManager Status

Monitor connection phases via WebSocket or logs:

```dart
// Subscribe to ConnectionManager status
connectionManager.status.listen((status) {
  _log.info('Phase: ${status.phase}, ambiguity: ${status.pendingAmbiguity}');
});
```

Or via the `/ws/v1/devices` WebSocket — the `connectionStatus` field shows the current phase, found devices, and any pending ambiguity.

### Monitor State Transitions

Add logging in De1StateManager:

```dart
void _handleSnapshot(MachineSnapshot snapshot) {
  _logger.info('State transition: $_previousMachineState → ${snapshot.state.state}');
  // ... state handling
}
```

### Simulated Devices

See [`device-notes/simulators.md`](device-notes/simulators.md).

---

## Common Issues

### Scale Doesn't Connect

See [`device-notes/scales.md`](device-notes/scales.md#troubleshooting).

### Multiple Scans Interfere

**Symptoms:** Devices disappear/reappear during scan

**Cause:** Multiple overlapping scans (BLE stack limitation)

**Solution:** Use `_isScanning` flag pattern:

```dart
bool _isScanning = false;

Future<void> scan() async {
  if (_isScanning) {
    _log.info('Scan already in progress');
    return;
  }
  _isScanning = true;
  try {
    await actualScan();
  } finally {
    _isScanning = false;
  }
}
```

### DE1 Auto-Connects (Unexpected)

See [`device-notes/de1.md`](device-notes/de1.md).

### Serial Devices Not Found

**Symptoms:** Serial scales/machines not discovered

**Platform-Specific Issues:**
- **Desktop:** Check `libserialport` package is included
- **Android:** Enable USB debugging, check USB permissions
- **macOS:** Grant serial port access in System Preferences

**Debug:**
```dart
// In SerialService.scanForDevices()
final ports = SerialPort.availablePorts;
_log.info('Found serial ports: $ports');
```

---

## Future Roadmap

### Planned Enhancements

1. **Smart Reconnection:**
   - Exponential backoff for failed reconnections
   - Connection quality monitoring

2. **Multi-Device Support:**
   - Connect to multiple scales simultaneously
   - Aggregate sensor data from multiple sources
   - Switch between devices without disconnection

3. **Connection Indicators:**
   - Signal strength monitoring
   - Connection quality metrics

4. **Device Fingerprinting:**
   - Unique device identification beyond UUID
   - Detect duplicate devices (same scale via BLE + Serial)
   - Prevent double-connection issues

---

## Related Files

### Core Device Management
- `lib/src/controllers/connection_manager.dart` - Centralized connection orchestration
- `lib/src/controllers/device_controller.dart` - Discovery coordination
- `lib/src/controllers/de1_controller.dart` - DE1 machine management
- `lib/src/controllers/scale_controller.dart` - Scale management
- `lib/src/controllers/sensor_controller.dart` - Sensor management
- `lib/src/controllers/de1_state_manager.dart` - State orchestration

### Discovery Services
- `lib/src/services/blue_plus_discovery_service.dart` - BLE (Android/iOS/macOS/Linux)
- `lib/src/services/universal_ble_discovery_service.dart` - BLE (all platforms)
- `lib/src/services/serial/serial_service.dart` - Serial device factory
- `lib/src/services/serial/serial_service_desktop.dart` - Desktop serial
- `lib/src/services/serial/serial_service_android.dart` - Android USB OTG
- `lib/src/services/simulated_device_service.dart` - Testing mocks

### Device Implementations
- `lib/src/models/device/impl/de1/` - DE1 machines (BLE + Serial, unified interface in `unified_de1/`)
- `lib/src/models/device/impl/decent_scale/` - Decent Scale (BLE + Serial + WiFi)
- `lib/src/models/device/impl/acaia/` - Acaia scales (unified: IPS protocol for older ACAIA/PROCH, Pyxis protocol for Lunar/Pearl/Pyxis, auto-detected at connect time)
- `lib/src/models/device/impl/felicita/` - Felicita Arc scale
- `lib/src/models/device/impl/bookoo/` - Bookoo Miniscale
- `lib/src/models/device/impl/mock_de1/` - Mock DE1 for testing
- `lib/src/models/device/impl/mock_scale/` - Mock scale for testing

### UI Components
- `lib/src/home_feature/tiles/status_tile.dart` - Connection status display
- `lib/src/sample_feature/sample_item_list_view.dart` - Device list debugging

---

## Post-Initialization Profile Synchronization

See
[`device-notes/de1.md`](device-notes/de1.md#post-initialization-profile-synchronization).

## Plugin BLE Ownership

The Bookoo example retains a distinct stable plugin ID through reload and restart.
Tests persist it via normal Scale connection, prove remembered quick-connect misses,
then rediscover/connect the same ID. With the plugin absent, native Bookoo remains
available for explicit selection without replacing the saved plugin preference.

Plugin Scales with `disconnectToSleep` mark deliberate sleep before disconnecting
in display-off power mode. Host Scale recovery pauses until an awake machine
snapshot, just as radio-disconnect power management waits for wake. Protocol
failure outside deliberate sleep still follows normal recovery policy.
Intermediate `disconnecting` cleanup preserves the previous connected state for
terminal disconnect classification; an expected sleep consumes its expectation
without starting recovery.

The existing BLE discovery service arbitrates plugin ownership before native
matching, including nameless advertisements, system results, background watch,
and remembered native quick-connect. Initial scanning waits for plugin loading
to settle, including failed or disabled plugins. Factories do not perform
hardware initialization during registration.

On Apple platforms, remembered quick-connect records fresh system-device names
and services before arbitration, with service evidence still incomplete. Persisted
remembered names are not fresh ownership evidence on any platform.

One definite plugin match wins only when no other matcher is unresolved. Multiple
definite matches conflict; missing or incomplete required evidence stays pending.
A complete observation proving a required field absent is a definite non-match.
Pending and conflict exclude native fallback and remain visible in BLE diagnostics
through the normal scan deadline. Evidence is generation-scoped and replaced as
whole observations, never merged across packets.

Recognised machine names and aliases (DE1, Bengle, nRF5x) and advertised `a000`
remain native even with a matching plugin. Shared `ffff` is not positive machine
identification, but an advertisement carrying it is plugin-eligible only when a
matching plugin name predicate is present; a service-only `ffff` matcher does not
grant access.

Before granting plugin GATT authority, the host discovers services on the
connected device while the session is still connecting. It rejects normalized
`a000` in the inventory and denies authority on discovery failure, timeout,
malformed, empty or generic GAP/GATT-only evidence. A rejected attempt retires
without plugin connect or cleanup authority and leaves native discovery and
retry available once confirmed teardown releases the physical claim. The verified
inventory answers the plugin session's `discoverServices` call, so a plugin
request cannot start another native discovery or BlueZ maintenance reconnect;
there is no persistent or cross-connection verdict cache. Plugin GATT reads,
writes, subscriptions and cleanup independently reject normalized `a000` before
the transport, regardless of discovery results. Native machine access is
unchanged.

Loading or unloading a driver re-evaluates unconnected candidates. Occupied links
keep their ownership until teardown; native admission and plugin admission both
reserve the normalized physical ID before connecting. A failed plugin handshake
does not trigger native fallback in the same attempt. A timed-out teardown retains
the claim until native disconnection is confirmed. Adapter loss revokes sessions
without attempting protocol cleanup over a lost link.

Plugin Sensors and Grinders join the existing controllers and REST/WebSocket
APIs. Their public IDs include plugin, driver, and physical identity.
Remembered plugin IDs are not reconstructed through native quick-connect:
fresh discovery must establish current ownership. A BLE plugin driver may keep
up to four physical bindings active at once; each binding owns its own
transport, session, publications, and teardown claim. See `doc/Plugins.md` for
the session-bound GATT contract.

## Plugin device settings

Device management offers a **Device settings** action on each current
plugin-backed device whose driver declares a validated surface with
`role: "settings"`. Scale, Sensor, Grinder, and other plugin devices use the
same `PluginDeviceSurfaceAuthority`. The action uses declared surfaces without
connection/session availability filtering, so settings can open before connecting.
The owning plugin runtime must be active: settings eligibility is revoked when
the owning generation starts retiring, before asynchronous disconnect finishes.
Button visibility and launch refusal use the same runtime-liveness gate.
Machine, Scale, and Grinder auto-connect preferences remain independent; other
devices with settings surfaces appear in a neutral listing.

The action resolves the authority-built relative `href` against
`http://localhost:8080` and opens it in the platform in-app browser. Its query is
`ui=1`, the exact runtime `deviceId`, plus an optional display-only `deviceName`,
encoded once by the authority. Native device management supplies the device name;
it is not identity. Retired, replaced, or unloaded device instances cannot
launch settings, even if a replacement reuses the same ID. A failed launch shows
`Unable to open device settings.` The plugin validates identity and owns
persistence through its existing namespaced KV store; there is no native mirror
store or ownership inference from device IDs.

## Glossary

- **BLE:** Bluetooth Low Energy, wireless protocol for IoT devices
- **Transport:** Abstraction layer for device communication (BLE, Serial, etc.)
- **Discovery Service:** Component that scans for and creates device instances
- **Device Controller:** Central coordinator for all discovery services
- **Device-Specific Controller:** Manages lifecycle of a specific device type (DE1, Scale, Sensor)
- **ConnectionManager:** Centralized orchestrator for device connection policy
- **ConnectionStatus:** State object with phase, found devices, and ambiguity info
- **Device Stream:** RxDart BehaviorSubject broadcasting list of discovered devices
- **State Manager:** Orchestrator for machine state changes and related behaviors
- **UUID:** Universally Unique Identifier, used to identify BLE services/devices
- **Service Mapping:** Dictionary mapping UUIDs to device factory functions
