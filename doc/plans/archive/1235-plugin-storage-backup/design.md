# Issue #1235 — plugin storage backup, restore, and synchronization

## Refinement result and boundary

This is the refinement-only plan for the accepted `.lane/issue.md` specification at base
`3b0f1c9b8f5f2d720763fea1b8d622ec7d4b62b1` (parent-approved recovery rebase from original
`6814797757c1c05fc9be451b5e13a9dce93c3d89`; merged #1344 test corrections are baseline).
The maintainer's later authorization supersedes
`.lane/admission-prerequisite.md`: the host-owned device-operation admission is part of #1235,
not a separate issue or prerequisite. `.lane/admission-prerequisite.md` is retained as historical
race analysis only; its proposed architecture is not authoritative.

This pass changes only this plan. Tests and build gates are not applicable to documentation-only
refinement. No physical device, other worktree, stage, commit, push, or product edit is authorized.
The implementation worker must first write deterministic red tests, then the smallest green fix;
this plan does not claim that implementation or any race has already been verified.

## Export delivery linearization boundary

For backup export and sync push, ownership and the applicable authorization decision are read before
section serialization begins. Every protected section is serialized against that immutable snapshot;
that snapshot is the authorization linearization point for the archive. Ownership is rechecked after
ZIP finalization and again immediately before delivery: HTTP performs the second check after awaiting
the archive file length and before returning the response, while sync push performs it immediately
before adding the archive body to the upload request. A mismatch means the archive is not delivered or
uploaded. The temporary archive is disposed and the caller receives a typed, retryable refusal with
the generic message `ownership changed during export; retry`; protected values, namespace identities,
and plugin IDs are never included. Stable ownership preserves ordinary and compatibility-only export,
push, and pull behavior, and this boundary adds no transactional rollback.

## Observed source boundary

The current working tree already contains storage/ownership work, but its restore safety callback
is still a check-then-act probe and must be replaced, not extended with more checks:

- `lib/src/services/webserver_service.dart:315-327` checks `connectionWorkActive`, pending DE1
  writes, shot state, plugin pending counts, storage operation count, connect attempts, and
  `hasRegisteredPluginDevices`. Registration is not active work and must never be used as the
  admission decision. No value read there reserves the next device-operation admission.
- `lib/src/plugins/plugin_loader_service.dart:743-817` takes sorted per-plugin mutation locks,
  checks safety, unloads, checks again, performs the action, and reloads in `finally`. Those
  locks serialize lifecycle mutation only; they do not stop a new machine write, reconnect,
  plugin device invocation, transport operation, or native scale/grinder command between the
  checks. The shared `StorageOperationCoordinator` remains the storage boundary and is not
  replaced by this plan.
- `lib/src/services/webserver/data_export/kv_store_export_section.dart:163-218` validates a
  safety callback before and inside `runMaintenance`, but has no atomic host-operation lease.
  Store-first import and whole-import deferral remain required; adding another storage
  coordinator is forbidden.

The following are the actual conflicting entrypoints that the worker must cover. A plan that only
adds a probe to `webserver_service.dart` is incomplete:

### Machine writes, state requests, and recovery

- `lib/src/controllers/de1_controller.dart:431-460` (`runDeviceWrite` and replaceable writes)
  reaches `lib/src/controllers/de1_controller.governor.dart:53-124`, where queue admission and
  backend execution are separate. Admission must happen before coalescing or queueing, so a
  restore refusal cannot replace/replay an older queued command.
- `De1Controller.requestMachineState` at `de1_controller.dart:808-827` sends `idle` directly via
  `connectedDe1().requestState(state)` but sends other states through `runDeviceWrite`. The
  direct idle path is intentional stop/cleanup behavior, but it still needs the typed admission
  classification and backend accounting; it cannot be left as an ungoverned bypass.
- The complete existing `runDeviceWrite` callers include machine REST/WebSocket handlers at
  `lib/src/services/webserver/de1handler.dart:740,847,991`, workflow upload at
  `lib/src/controllers/workflow_device_sync.dart:88`, battery/presence and Bengle stop/Saw
  bridges (`lib/src/controllers/battery_controller.dart:85`, `presence_controller.dart:405`,
  `bengle_steam_stop_bridge.dart:105`, `bengle_saw_bridge.dart:103`), and debug UI at
  `lib/src/debug_feature/debug_item_details_view.dart:441`. They must continue to use the
  controller seam rather than receive one-off restore checks.
- `de1handler.dart:752-756` has a separate `withDe1` direct-device seam for reads, while
  `de1handler.dart:1106` sends a raw machine message directly from the WebSocket callback;
  `debug_item_details_view.dart:472` has the corresponding debug raw-message call. The worker
  must classify the raw-message writes explicitly (or route them through the controller), and
  must not mistake read-only `withDe1`/snapshot streams for command activity.
- `de1_controller.dart:858-904` firmware admission/update/cancellation and
  `de1_controller.dart:152` machine `onConnect` are recovery-sensitive. Preserve firmware
  cancellation, machine replacement, stop/idle/abort, and teardown behavior. A refused new
  ordinary action must not cancel, replay, or interrupt an already-running firmware/recovery
  operation.
- Direct state/device calls discovered by `rg` include `lib/src/debug_feature/debug_item_details_view.dart:85`,
  `lib/src/realtime_steam_feature/realtime_steam_feature.dart:34,108,229`, and device-model
  internals such as `lib/src/models/device/impl/bengle/bengle.dart:43` and
  `lib/src/models/device/impl/de1/unified_de1/unified_de1.firmware.dart:61`. The controller and
  connection admission boundaries must cover host entry to these paths; autonomous device
  notifications and firmware/device-internal cleanup cannot be made impossible by a host guard.

### Connection and reconnect entrypoints

`lib/src/controllers/connection_manager.dart` has a separate `_activeConnectionWork` counter at
`1289-1297`, but it is observability, not atomic admission. The worker must instrument the public
and automatic starts without double-counting nested tracking:

- `connect()`/`_runConnect` (`1136`, `1270-1297`), explicit `requestExternalScan` and
  `scanAndConnect`, and the scan/attach/watch collaborators;
- `connectMachine` (`2300-2311`), `_connectMachineTracked`, USB attach recovery, machine watchdog
  reconnect, and `_forceMachineReconnect`;
- `connectScale`/`connectGrinder` (`2490-2510`), `_connectScaleTracked`, preferred-scale watch,
  auxiliary scale connect, and preferred-grinder reconnect;
- all reconnect paths around `1949-1957`, `2037-2080`, `2147-2167`, `2261`, `2297`, and
  `2700-2780`.

A refused connection attempt returns the existing `ConnectionResult.conflict()` and is not queued
or replayed by the admission layer. Existing stop/disconnect/reacquisition cleanup remains
allowed through an explicit cleanup capability and still completes its underlying backend work.

### Plugin device and transport entrypoints

- `lib/src/plugins/plugin_manager.dart:1683-1804` (`_invokeDeviceHandler`) is the host-side
  invocation funnel for connect, execute/create, scale/grinder commands, BLE events, and
  disconnect. `PluginManager` also handles device messages at `1221-1668`; GATT at the `bleService.call`
  branch is a physical operation and must be accounted for.
- `plugin_manager.dart:1914-2070` (`_handleTransportMessage`) admits transport open/send and
  receives onEvent/close. `PluginTransportService.open/send/close` is the backend; the admission
  token must remain active if a caller's timeout returns while that backend future is unresolved.
- `plugin_device_service.dart` creates `PluginScale` and `PluginGrinder`; their native command
  methods are `plugin_scale.dart:220-238` and `plugin_grinder.dart:222-257`, flowing through
  `PluginProtocolDevice.command` at `plugin_protocol_device.dart:172-187` and then the manager
  invocation funnel. Registration is not operation activity; it is not a substitute for this
  accounting.
- `plugin_manager.dart:2660-2710` cleanup and `_cleanupPluginResources` allow generation-retirement
  disconnect/transport close. Cleanup messages are a narrow exception, not permission for an
  unloading plugin to issue arbitrary commands. Preserve generation checks, stale-session
  errors, BLE retirement, transport close, and pending invocation rejection.

### Native scale/grinder commands outside plugin manager

- `ScaleController.tare` (`lib/src/controllers/scale_controller.dart:224-227`) is used by shot
  and hot-water sequencing as well as `scale_handler.dart:137`; timer commands currently call
  `connectedScale()` directly at `scale_handler.dart:103-107`. Add controller-level governed
  methods or an equivalent injected seam so REST and sequencer calls cannot bypass admission.
- Addressed auxiliary tare at `scale_handler.dart:103-124` calls `auxiliary.scale.tare()`
  directly. Route it through an admission-aware `AuxiliaryScaleRegistry` operation (or a single
  injected helper), while preserving addressed IDs and disconnect cleanup.
- `de1_state_manager.dart:575-603` directly calls `scale.sleepDisplay`, `scale.wakeDisplay`,
  and `scale.disconnect` in response to machine-state notifications. These are power-management
  transitions, not arbitrary plugin actions: preserve their cleanup/notification behavior and
  classify only their physical backend call, while allowing the notification stream itself to
  continue during restoration. `ScaleController` and the auxiliary registry must not leave a
  second direct scale-command path unguarded.
- `GrinderController.start/stop/setGrindSetting/setRpm` at
  `lib/src/controllers/grinder_controller.dart:180-207` already centralize native calls and
  are used by `grinder_handler.dart`; inject the same object there. Capability and validation
  failures retain their existing `GrinderOperationException` codes.
- Read-only snapshots/info, registration, publication, notifications, and ordinary plugin
  storage operations are not physical command starts and must not be blocked merely because a
  plugin is registered. `StorageOperationCoordinator` remains the authoritative storage
  boundary. Autonomous state notifications and physical transitions are observable but cannot be
  prevented by this host-only object; tests must not claim otherwise.

## Canonical admission object

Add one host-owned object, proposed at
`lib/src/services/device_operation_admission.dart`, and inject that same instance from
`lib/main.dart` into `De1Controller`, `ConnectionManager`, `ScaleController`,
`AuxiliaryScaleRegistry`, `GrinderController`, `PluginManager`, and `PluginLoaderService` (or
through their existing constructors). Do not use a singleton, service locator, second storage
coordinator, or general job framework.

The object owns a small synchronous state machine:

- `open`: ordinary host operations may acquire an operation token;
- `restoring`: one restoration lease owns the critical interval; new ordinary host-operation
  admissions fail synchronously;
- `closing`: no new work; only already admitted backend completion and explicit cleanup may run;
- `closed`: terminal diagnostics remain available, including unresolved backend count.

The API is deliberately bounded:

```text
AdmissionResult<HostOperationLease> tryAcquireHostOperation(HostOperationKind kind)
AdmissionResult<RestorationLease> tryAcquireRestoration()
Future<T> trackBackend<T>(HostOperationLease lease, Future<T> backend)
void release(RestorationLease lease)
CleanupCapability cleanup(RestorationLease or HostOperationLease owner)
Future<void> close()
```

The exact Dart names may follow project style, but the semantics are mandatory:

1. `tryAcquireRestoration()` is synchronous and performs the active-count check and state
   transition in one synchronous section. It never awaits a probe, lock, timer, or backend. If
   any previously admitted operation token is active, it returns `activeOperation` immediately;
   the caller defers the entire selected import before any lifecycle/storage mutation. If the
   object is closing/closed it returns `shutdown`.
2. A normal host operation calls `tryAcquireHostOperation` synchronously before its first
   physical or connection await. If restoration is already held it returns `restorationInProgress`
   and the caller returns its existing typed refusal. It does not enqueue, coalesce, schedule,
   replay, or retry the rejected action.
3. An operation token is counted from synchronous admission until its actual backend future
   settles. The token is released exactly once in `whenComplete`/`finally`, including errors and
   cancellation. A caller-facing `.timeout` is not settlement: if the backend remains unresolved,
   the token remains active and a later restore still receives `activeOperation` or
   `unresolvedBackend`. This rule applies to DE1 writes, connect/reconnect attempts, plugin
   device calls, GATT calls, transport open/send, and native scale/grinder commands.
4. Cleanup is capability-based, not a global `allowDuringRestore` flag. The restoration owner may
   authorize only the existing unload/disconnect/stop/idle/abort/firmware-recovery cleanup path.
   A retiring plugin generation may close its own BLE/transport/device resources, but cannot use
   cleanup authority to issue execute/start/tare/set-RPM or another arbitrary plugin action.
5. The restoration lease is idempotent and released in `finally` on successful import, validation
   failure after acquisition, lifecycle retirement failure, storage refusal, reload failure,
   explicit cancellation, authorization invalidation, and application shutdown. Release must not
   decrement an operation token whose backend is unresolved. Shutdown closes new admissions first,
   cancels pending restore, runs legitimate cleanup, and reports unresolved backend diagnostics
   until the real backend futures settle.

### Refusal mapping

Do not invent a parallel public error framework. Add a typed admission code/exception only at the
host seam, then map it at existing boundaries:

- restore `activeOperation`, `restorationInProgress`, unresolved backend, or shutdown maps to
  `StorageOperationException(StorageErrorCode.maintenance)` (and whole-import pending/deferred
  outcome where the current data-transfer contract permits deferral); no store or later section
  is mutated on a refusal;
- machine writes/state requests continue through `_mapDe1WriteErrors`; map admission refusal to
  the existing service-unavailable/maintenance response shape, while preserving queue-full,
  superseded, device-not-connected, timeout, and firmware error mappings;
- connection/reconnect entrypoints return existing `ConnectionResult.conflict()` and do not
  schedule an identical rejected attempt;
- plugin device and BLE command refusals use `PluginDeviceException` or `PluginBleException` with
  a stable existing-style `code: 'maintenance'` (generation retirement still uses
  `stale_session`); transport refusals use `PluginTransportException(code: 'maintenance')`;
- scale/grinder wrappers preserve `ScaleOperationException`/`GrinderOperationException` and set
  `code: 'maintenance'`; existing unsupported/invalid/device-not-connected codes win when they
  are discovered before host admission.

Responses must say pending/deferred, refused, cancelled, failed, or completed accurately. A
rejected operation is never later treated as successful and never replayed after the lease is
released.

## Restoration critical interval and lock order

`KvStoreExportSection` and `PluginLoaderService` must use this exact order. The shared storage
coordinator remains the only storage maintenance guard:

1. Parse/validate the archive, ownership metadata, conflict strategy, limits, and authorization.
2. Perform a non-mutating safety observation. This is diagnostic only; it is not the admission
   decision and must not use `hasRegisteredPluginDevices`.
3. Before acquiring restoration, identify the plugin IDs owned by the selected archive and
   query live device-connect transport sessions for affected loaded generations. If one exists,
   defer the whole selected import before unloading or writing any section. The session remains
   open and is never disconnected, interrupted, or replayed; pending status is session-scoped and
   generic, without protected plugin identities. Otherwise immediately call synchronous
   `tryAcquireRestoration()`. If it reports active prior work, defer the whole selected import.
   No await occurs between the final safety observation and this try-acquire.
4. With the restoration lease held, acquire existing plugin mutation locks in sorted plugin-ID
   order. Lifecycle mutation methods must acquire the admission object before their per-plugin
   lock; they cannot bypass it through a second entrypoint.
5. Identify previously running affected generations and retire them through existing loader/
   manager paths. Valid unload-time plugin storage writes and teardown cleanup use their existing
   accounting/capabilities and must settle. Do not interrupt extraction, active device work, or
   firmware recovery.
6. Enter `StorageOperationCoordinator.runMaintenance()` for canonical affected namespace
   identities. Refuse unresolved/quarantined writes using its existing error code; never replay an
   indeterminate write and never release an admission token merely because a storage timeout was
   returned.
7. Restore the selected store section under that storage guard, preserving store-first ordering,
   legacy archives, aliases/deduplication, `skip`/`overwrite`, ownership validation, limits, and
   secure-store exclusion.
8. Release the storage guard before plugin reload, as required by the accepted issue, but retain
   the host restoration lease through the eligible reload/cleanup interval. Reload only previously
   running plugins that remain installed, eligible, authorized, and loadable.
9. During reload, restored settings must not initiate a machine/device action. The reloaded
   generation is marked restricted: plugin load may perform registration, logging, storage, timers,
   notifications and read-only setup, but fetch, local API, Decent proxy, unscoped transport
   open/send, or native scale/grinder command is refused. A distinct host-admitted device connect
   may use only its existing invocation/session-scoped transport or device capability; it never
   enables the whole generation and ends with that invocation/session. Teardown disconnect/close
   remains allowed only with its existing capability. A refused on-load action makes the
   reload/import outcome incomplete rather than bypassing the lease.
10. Release the restoration lease exactly once after reload decisions and all allowed cleanup have
    settled. Failure/cancellation/revocation/shutdown follows the same `finally` path. No later
    selected section runs after a whole-import refusal.

The lock order is therefore **admission → sorted plugin mutation locks → generation retirement →
`StorageOperationCoordinator.runMaintenance` → store writes → release storage guard → eligible
reload while admission remains held → admission release**. No code may acquire a plugin lock and
then wait for host admission, avoiding the restore/lifecycle deadlock.

## Concrete implementation passes and exact files/tests

Each pass is one writer change: add the focused red test first, capture its failure, then apply the
smallest fix and capture green. The worker may add a new file only where listed below.

### Pass A — object and accounting

Files:

- New `lib/src/services/device_operation_admission.dart`.
- `lib/src/main.dart` for one object construction/injection.
- `lib/src/models/errors.dart` only if the typed host exception cannot live beside the new object.

Tests:

- New `test/services/device_operation_admission_test.dart`: synchronous try-acquire race,
  active-count refusal, restoration state, idempotent release, cleanup capability, shutdown,
  error/cancel completion, caller timeout with unresolved backend, and no count release until the
  backend settles.

### Pass B — machine and connection seams

Files:

- `lib/src/controllers/de1_controller.dart` and `de1_controller.governor.dart`.
- `lib/src/controllers/connection_manager.dart`.
- `lib/src/controllers/scale_controller.dart`, `auxiliary_scale_registry.dart`, and
  `grinder_controller.dart`.
- `lib/src/services/webserver/de1handler.dart`, `scale_handler.dart`, and `grinder_handler.dart`
  only for existing typed response mapping or direct timer/auxiliary calls.

Tests:

- Extend `test/controllers/de1_controller_governor_test.dart` or add
  `test/controllers/de1_controller_admission_test.dart`: a barrier admits a write between the
  old safety observation and retirement; restore defers; a post-lease write is refused without
  entering the queue; idle/stop/abort, firmware cancellation/recovery, queue coalescing, and
  `finally` release retain current behavior.
- Extend `test/controllers/connection_manager_test.dart` and the wake/USB recovery tests: explicit
  connect, automatic reconnect, preferred-scale watch, auxiliary scale, grinder connect, and
  shutdown cleanup each acquire/release once; a refused reconnect is not replayed.
- Extend `test/unit/controllers/scale_controller_test.dart` and `grinder_controller_test.dart`
  plus relevant handler tests: tare/timer/native grinder commands receive typed maintenance
  refusals, auxiliary addressed tare is covered, read-only info/snapshots remain available, and
  teardown still completes.

### Pass C — plugin device/transport and lifecycle

Files:

- `lib/src/plugins/plugin_manager.dart` and, only if needed for backend settlement,
  `plugin_transport_service.dart`.
- `lib/src/plugins/plugin_loader_service.dart`.
- `lib/src/plugins/plugin_protocol_device.dart`, `plugin_scale.dart`, `plugin_grinder.dart`, or
  `plugin_ble_binding.dart` only where their current invocation/cleanup seam cannot be guarded in
  `PluginManager`.

Tests:

- Extend `test/plugins/plugin_manager_devices_test.dart`, `plugin_manager_scale_test.dart`,
  `plugin_manager_ble_test.dart`, and `plugin_manager_transport_test.dart`: connect/execute/
  create/tare/start/stop/set-setting/set-RPM, GATT, transport open/send, and native plugin
  scale/grinder calls are refused during restoration; disconnect/BLE cleanup/transport close for
  a retiring generation remains allowed; registrations alone do not defer restoration.
- Extend `test/plugins/plugin_loader_service_lifecycle_test.dart` and
  `test/plugins/plugin_manager_storage_test.dart`: sorted lock order, concurrent load/unload/
  enable/disable/remove, generation retirement, valid unload storage writes, unresolved writes,
  eligible reload after storage guard release, reload failure/ineligibility, and no arbitrary
  unload bypass.
- Add backend barriers proving an invocation/transport timeout does not release its admission
  count until the underlying future settles.

### Pass D — #1235 integration and outcomes

Files:

- `lib/src/services/webserver_service.dart`: inject the single admission object and remove the
  registration-based safety refusal and duplicated active probes.
- `lib/src/services/webserver/data_export/kv_store_export_section.dart` and
  `lib/src/services/webserver/data_export_handler.dart`: acquire admission synchronously before
  lifecycle mutation, defer whole selected imports on active prior work, release in all finally
  edges, and preserve store-first/maintenance/quarantine behavior.
- Existing ownership/data-transfer files only when required to propagate the typed refusal and
  accurate incomplete outcome; do not introduce a second coordinator or general job framework.

Tests:

- Extend `test/data_export/data_export_handler_test.dart` and
  `test/data_export/kv_store_export_section_test.dart`: barrier after the former safety check,
  active DE1/connection/plugin/transport/scale/grinder work, active registration without active
  work, lease-held new-action refusal, unresolved backend, cancellation, authorization
  invalidation, shutdown, retirement/reload failure, no partial later-section import, and exact
  pending/cancelled/failed/completed result mapping already supported by the current contract.
- Keep existing ownership tests in `test/services/storage/plugin_storage_ownership_test.dart`,
  authorization tests, and sync tests green. A pending import is incomplete to sync and cannot
  trigger a two-way push.

No product/API/spec change is intended for admission itself. If the existing pending-import
response contract is changed during implementation, update `assets/api/rest_v1.yml` and the
matching API documentation in the same pass; do not silently add an admission-specific endpoint.

## What remains deliberately unblocked

The admission object blocks host starts that can conflict with runtime retirement and storage
replacement. It does not and cannot prevent a physical machine, scale, grinder, BLE peripheral, or
plugin from changing state autonomously, emitting a notification, or completing an already-issued
wire operation. Tests must distinguish prevention (host admission), detection (backend/state
observation), and irreducible external-device risk. Simulated devices and temporary Hive storage
prove host ordering only; authorized physical validation remains a required later gap and is not
claimed here.

Preserve stop/idle/abort, firmware recovery, watchdog/reconnect cleanup, plugin disconnect/close,
BLE retirement, unload-time storage writes, notifications, ordinary non-conflicting reads and
snapshots, native permission/namespace boundaries, and all existing storage coordination. Never
turn the guard into a blanket command freeze, never use registration as activity, never queue or
replay rejected actions, and never report a deferred or unresolved operation as complete.

## Later verification gates

This refinement does not run tests. After implementation, run the focused passes above, changed-file
Dart formatting, `flutter analyze`, full `flutter test`, simulated runtime scenarios, and the
required independent review. Physical-device validation is explicitly not performed in this lane.
