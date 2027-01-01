
# Decaid Plugin Development Guide

## BLE Scale Sample Time

The opt-in reference at `examples/plugins/bookoo-mini.reaplugin` implements the
native Bookoo packet/command contract in JS using this path. It is not bundled.
Its README separates deterministic API/protocol tests from required hardware
acceptance and documents the provisional protocol-silence deadline.

BLE notification callbacks receive `(base64Data, sample)`. The optional opaque
`sample` token identifies a host-timestamped notification. After decoding, use
`await session.publish({weight: grams}, sample)` to retain its ingress time even
when JavaScript dispatch/publication is delayed. No timestamp supplied by JS is
trusted. Existing one-argument callbacks/publications remain compatible.

Tokens are binding/session-owned, single-use, ordered, and expire after two
seconds (the existing shot freshness window). At most 256 tokens are retained;
the oldest token is discarded when that bound is reached, without dropping the
notification itself. A foreign, duplicate, out-of-order, evicted, or expired token
returns `stale_sample`. That rejection remains visible to plugin code, but if it
escapes a notification callback the host drops that sample and continues the
subscription. Other callback failures remain fatal. Retirement invalidates all
tokens. A backward clock change retires the BLE session rather than leaving
publication blocked behind its previous timestamp. Reconnect establishes a fresh
timestamp sequence and follows normal Scale recovery policy.

Omitting the token retains publication-ingress time for non-BLE or synthetic
measurements. Do not use that fallback to disguise delayed notification samples.
Accurate sample timestamps do not reduce delivery latency or recover stop commands
missed while JavaScript was stalled.

Plugin Scale commands report stable error codes through the existing Scale REST
routes, including `unsupported_operation` for undeclared tare or timer support.
Automatic shot timer failures are logged without aborting the shot. A Scale with
`disconnectToSleep` uses host deliberate-sleep policy: display-off disconnects it
without recovery until the machine wakes. No plugin reconnect loop is needed.

## Overview

The bundled Settings plugin checks `GET /api/v1/account/decent` before offering
its feedback form. Signed-out or unavailable account status shows a sign-in
message instead. `POST /api/v1/feedback` re-verifies the host account before
sending feedback and returns `400` when authentication cannot be verified.

> **Note on naming:** Plugin JS APIs use `Rea`-prefixed names (`fetchReaSettings`, `updateReaSetting`, `convertReaToVisualizerFormat`) for backwards compatibility with existing plugins. These were not renamed during the app rename from ReaPrime to Decaid.

Decaid plugins are JavaScript modules that extend the functionality of Decaid.
Plugins run in a sandboxed JavaScript environment and can react to machine events,
store data, make HTTP requests, and emit events through the Decaid API.

## External device plugins

Concrete device integrations are maintained separately from the Decaid runtime
and target the current `main` API baseline:

- [Skale plugin](https://github.com/MaxRink/decaid-skale-plugin): opt-in Scale
  integration. Skale machine actions remain held for the #845/#853 human review
  decision; the repository does not make those actions part of the host contract.
- [E64 WebSocket plugin](https://github.com/MaxRink/decaid-e64ws-plugin): opt-in
  read-only `type: "grinder"` integration over the host network transport. It
  must not bypass TLS trust or expose motor, calibration, or configuration-write
  commands.

These repositories are consumer plugins, not bundled runtime features. Validate
their manifest and API compatibility against the Decaid `main` revision before
installing or reviewing a change.

## Plugin Structure

A Decaid plugin consists of two required files:

### 1. `manifest.json` - Plugin metadata and configuration

> **`id` restrictions:** The plugin id becomes a directory name under the app's `plugins/` folder, so it must be a single safe filesystem path component: no `/` or `\` separators, no `.` or `..`, no leading drive letter or NUL byte, and no Windows-reserved characters. Unsafe ids are rejected with a clear error and the plugin is not installed. A plugin id that is not installed yet must also match `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$` (ASCII letters, digits, `.`, `_` and `-`, the rule driver ids already follow); plugins installed before this rule keep loading and updating under their existing ids.

```json
{
  "id": "unique.plugin.id",
  "author": "Your Name",
  "name": "Plugin Display Name",
  "description": "What your plugin does",
  "version": "1.0.0",
  "apiVersion": 1,
  "permissions": [
    "log",
    "api",
    "emit",
    "pluginStorage",
    "events.machine"
  ],
  "drivers": [
    {
      "id": "humidity",
      "type": "sensor"
    }
  ],
  "settings": {
    "SettingName": {
      "type": "string",
      "label": "Setting name",
      "secure": false,
      "description": "Setting description"
    },
    "Roast": {
      "type": "enum",
      "label": "Roast degree",
      "values": ["Light", "Medium", "Dark"],
      "default": "Medium",
      "description": "Roast degree"
    }
  },
  "api": [
    {
      "id": "eventName",
      "type": "websocket",
      "data": {
        "field1": {
          "type": "number",
          "description": "Field description"
        }
      }
    }
  ]
}
```

#### Manifest Fields

- **id**: Unique identifier using reverse domain notation (e.g., `com.example.plugin`)
- **minDecaidVersion**: Optional minimum Decaid version, as a strict SemVer string such as `0.9.6`. Decaid evaluates it before parsing other version-dependent manifest features and rejects a malformed value. Beta and RC builds satisfy the corresponding stable minimum; an explicit prerelease minimum keeps normal SemVer ordering. Build metadata does not affect precedence. The known unversioned local development build (`0.0.0-dev`) bypasses only the comparison, with a warning; malformed requirements are still rejected. There is no maximum version. An incompatible plugin is never installed or executed, and an incompatible update keeps the working installed version, its settings and its grants. Manifests without `minDecaidVersion` keep their previous behaviour. Older Decaid releases that predate this field cannot enforce it.
- **permissions**: Array of capabilities the plugin needs:
  - `log`: Call `host.log`
  - `api`: Use plugin `fetch` and expose declared HTTP endpoints
  - `emit`: Call `host.emit`
  - `notifications`: Show, update, and dismiss plugin-attributed native notices
  - `pluginStorage`: Call `host.storage`
  - `events.machine`: Receive `stateUpdate`
  - `events.shots`: Receive `shotStored`, `shotUpdated` and `shotsImported`
  - `events.workflow`: Receive `workflowUpdated`
  - `proxy.decent_api`: Send read requests through `host.decentProxy`
  - `proxy.decent_api.write`: Send allowlisted write requests through `host.decentProxy`
  - `network.websocket`: Open outbound WebSocket connections (`ws://` and `wss://`) through `host.transport`
  - `network.tcp`: Open outbound raw TCP connections through `host.transport`
  - `network.tls`: Open outbound TLS connections (platform trust store) through `host.transport`
  - `manage.extensions`: Call `host.localApi`, which reaches the plugin and skin
    management routes. A plugin holding it can install, replace, configure,
    enable, disable and remove any plugin or skin, change the default skin, start
    and stop the skin server, and approve pending permission updates for any
    plugin, itself included. Decaid shows a warning naming these powers when the
    plugin is installed from the native screens, on the plugin's card, and in the
    approval dialog when an update adds the permission. A plugin cannot obtain it
    by itself: an update that adds it waits for approval like any added
    permission, and without the permission the management routes refuse the
    plugin and `host.localApi` rejects. `host.localApi` covers plugin and skin
    management only and does not stand in for `api`, as `api` gives no
    management authority: it refuses every route outside that surface, such as
    machine control, and a plugin that also needs the rest of the REST API
    declares `api` and uses `fetch`. Management itself is still full trust: a
    plugin that can install plugins and approve permissions can install one
    holding any permission, or give itself `api` by rewriting its own source
    (`PUT /api/v1/plugins/:id/source`), which applies the new manifest at once.
    See
    [`host.localApi`](#hostlocalapipath-options).
- **drivers**: Device classes the plugin may register. Each declaration has a plugin-local `id` and a `type`: `sensor`, `scale`, or `grinder`. A manifest may declare at most 8 drivers. Driver declarations authorize registration; they do not grant transport access. For example, a WebSocket-backed device also needs `network.websocket`. A driver may declare up to 8 `surfaces`, each with a unique safe `id`, `role` (`settings` or `diagnostics`), and a safe non-reserved `endpoint` naming a declared same-plugin HTTP endpoint. At most one surface has role `settings`. Surfaces require the `api` permission; optional `label` is display text. Plugins cannot supply URLs, authority, credentials, or routes through surfaces. Surface endpoints must not contain unpaired UTF-16 surrogates, which cannot round-trip through URI encoding; valid surrogate pairs remain supported.
- **settings**: User-configurable options with `type` (`string`, `number`, `boolean`, `enum`), an optional `label` giving the setting a human-friendly name, an optional `description` explaining what the setting does, an optional `default`, and an optional `secure` flag for credentials such as passwords. Enum `values` are a JSON array of strings. Secure values use platform credential storage, are supplied in memory to `onLoad(settings)`, and are never returned by the REST API. They belong to the code they were entered for: new code receives them only when the user keeps them (see [Replacing an installed plugin](#replacing-an-installed-plugin)).

  `GET /api/v1/plugins` returns this schema verbatim under `settings`, so a skin can render a settings form — labels, help text and defaults included — without reading the plugin's repository. `GET /api/v1/plugins/:id/settings` returns the stored values only.

  Write a `label` and a `description` for every setting. Without a `label`, clients fall back to the storage key, so a user sees `LengthThreshold` rather than "Minimum shot length"; the `description` is the only explanation they get.
- **surfaces** (optional): Plugin-level pages with role `setup`, `settings` or `diagnostics`, not tied to a device. See [Plugin surfaces](#plugin-surfaces).
- **api**: HTTP and WebSocket endpoints exposed by the plugin

Unknown permission names make the manifest invalid. Calls without their required
permission throw or reject with `PluginPermissionError` and are logged by Decaid.
`setTimeout` and `clearTimeout` are baseline runtime facilities and need no
manifest permission.

### 2. `plugin.js` - Main plugin implementation

```javascript
function createPlugin(host) {
  "use strict";

  // Internal state
  let state = {};

  function log(msg) {
    host.log(`[plugin-id] ${msg}`);
  }

  return {
    id: "unique.plugin.id",
    version: "1.0.0",

    onLoad(settings) {
      // Called when plugin loads
      // `settings` contains user-configured values
    },

    onUnload() {
      // Clean up resources
    },

    onEvent(event) {
      // Handle events from Flutter app
      // event.name: string, event.payload: object
    }
  };
}
```

## Host API

The `host` object provides these methods:

### `host.log(message)`
Log messages to the Flutter app's logger. Requires `log`. Messages are recorded
at FINEST as `[JS:<plugin-id>] <message>`, below the default FINE log level, so
they are dropped unless the log level is set to FINEST (the **Advanced** page,
or `logLevel` in `/api/v1/settings`).

### `host.emit(eventName, payload)`
Emit events to the Flutter app. Requires `emit`.

### `host.notify(notification)` / `host.dismissNotification(id?)`

Requires `notifications`. Save or update a native notice using a plugin-local ID:

```javascript
const requestId = host.notify({
  id: "connection",
  message: "The service needs your attention.",
  action: {
    id: "help",
    label: "Help",
    type: "openExternalUrl",
    url: "https://example.com/help"
  }
});
host.dismissNotification("connection");
```

`action` is optional. IDs are nonempty strings of at most 128 characters; messages
are limited to 600, action labels to 40, and URLs to 2,048. Missing permission
throws `PluginPermissionError`; Dart also checks the permission and live caller
generation before accepting bridge calls.

`notify` returns an opaque request ID. The host delivers `notificationResult`
only to the originating live generation, with `{requestId, id, status}`. Status
is `accepted` after saving, or `rejected` with a `reason` of `validation`,
`capacity`, or `storage`. A rejected result includes `id` only when that ID is
valid. Acceptance means retained for presentation, not displayed, read, or
acknowledged. A plugin can retry capacity or storage rejection while its
condition remains relevant; it must correlate each result with its request ID.

Three action types are supported: `openExternalUrl` opens an absolute HTTPS
URL without embedded credentials in the external browser; `openDecentAccount`
opens native account settings and additionally requires `proxy.decent_api`;
`openPluginSurface` opens one of the plugin's own declared surfaces in the
[native surface sheet](#native-surface-sheet). All require an explicit user tap.

```javascript
host.notify({
  id: "setup",
  message: "E64 needs its password again.",
  action: { id: "setup", label: "Set up", type: "openPluginSurface", surfaceId: "setup" }
});
```

`openPluginSurface` names its target with exactly one of `surfaceId` (or
`surface` as an alias) or `endpoint`, and accepts only the keys `id`, `label`,
`type`, `pluginId`, `surface`, `surfaceId`, `endpoint` and `deviceId`:

- Without `deviceId` the target must be a top-level
  [plugin surface](#plugin-surfaces); the host opens
  `/api/v1/plugins/<id>/<endpoint>?ui=1&surface=<surfaceId>`.
- With `deviceId` (1-256 characters) the target must be a driver surface on
  that plugin generation's active registration for that device; the host
  validates the surface against the device's driver/surface authority and opens
  it with `ui=1&deviceId=<deviceId>` like device management does. Nonexistent,
  retired or foreign devices reject with `validation`. The page validates the
  device identity, as for any device surface.
- `pluginId`, when present, must be the posting plugin's own ID. A plugin can
  never open another plugin's pages or an arbitrary URL; the host resolves the
  href when the notice is published. An `endpoint` target must match exactly one
  declared surface; an ambiguous endpoint is rejected like an undeclared one.

An undeclared or ambiguous target, another plugin's ID, an unknown key or a
resolved href that fails restoration validation rejects the notice with
`reason: "validation"`. Hosts without this action reject it the
same way, so feature-detect from `notificationResult` and republish without the
action:

```javascript
onEvent(event) {
  if (event.name === "notificationResult" && event.payload.id === "setup" &&
      event.payload.reason === "validation") {
    host.notify({ id: "setup", message: "Open Decaid > Settings > Plugins > E64 > Set up." });
  }
}
```

The host's own machine-control notice (`id: "host.machine-control"`, raised when
a plugin without the grant writes a machine route) carries a host-only
**Review** action. It opens a native dialog, "Allow <name> to control the
machine?", with **Allow** (grants, like the switch on the Plugins screen, and
removes the notice) and **Not now**. The host captures the installed plugin
manifest before showing the dialog and refuses Allow if the plugin was updated
or replaced meanwhile. Retained machine-control notices are rebound during
startup so Review stays available after a restart without another refused write.
Plugins cannot post this action type.

For `openPluginSurface` the plugin receives `notificationAction` with phase
`activated` when the user taps the action, followed by `returned` once when the
native surface sheet closes, or `failed` if the page cannot be opened. Where
the host has no native sheet and opens the platform browser instead (Linux or
an equivalent fallback), it reports `returned` after the browser launch in the
same leave/resume tracking as an external URL, not immediately on launch. The
host-only `reviewMachineControl` action emits no `notificationAction` to
plugins. Plugins cannot supply native routes, custom URL schemes, executable
callbacks, automatic actions, or UI priority. The host displays the plugin
name/ID and external destination hostname alongside the copy.

Notifications represent current conditions, not transient feedback or history.
The launcher Notifications destination shows all current conditions, including
read ones and their approved actions. The skin bell appears only when unread
conditions exist and opens a compact unread-at-opening snapshot with a Go to
notification center control. That control exits the skin to the dashboard before
opening the full center. Marking that snapshot read hides the bell but does
not empty or close the open list. Later arrivals and revisions remain unread.
Opening or closing the compact list does not resize or remount the skin WebView.
Transient SnackBars remain independent. Closing either view does not resolve a
condition or resume plugin work.

The app retains source identity, approved actions, order and read status in one
private SharedPreferences snapshot, outside skin-accessible Hive namespaces.
Identical publications preserve read state and order across restarts. Changing
the message or action marks a notice unread. Restored notices say "Awaiting
confirmation" and disable actions until the current generation republishes them.

At most five notices per plugin and twenty plugin notices overall fit in the
center. The host reserves two separate entries, one per source, for app updates
and account migration. These do not consume plugin capacity. Capacity rejection
does not evict existing notices. Omit the ID when dismissing to remove only the
calling plugin's notices. IDs starting with `host.` (any case) are reserved for
notices the host posts under the plugin's name, such as the
[machine control](#machine-control-grant) prompt: `host.notify` rejects them
(`validation`) and `host.dismissNotification` leaves them in place, with or
without an ID. Shutdown and reload retain messages but retire action bindings;
explicit unload, disable, uninstall, removal of the notification permission,
programmatic resolution remove the relevant messages. A host-owned
`host.machine-control` Review notice is the exception: it is not plugin-posted,
so removing the plugin's `notifications` permission or loading a plugin without
it preserves that Review notice. Startup also removes retained notices from
missing or disabled plugins, then rebinds retained host machine-control Review
notices for installed, loaded or auto-loaded plugins so Review remains
available after a restart.
Failed saves preserve the previous visible state and report an error. Corrupt or
unknown saved snapshots remain untouched rather than resetting the center.

`notificationAction` is delivered only to the originating plugin, with payload
`{id, actionId, phase}`. `activated` means the user invoked an action; `failed`
reports an unsuccessful external launch or plugin page open. `returned` is
delivered once after a successful external launch and a subsequent leave/resume
transition, once when an opened native plugin surface sheet closes, or once
after a browser-fallback plugin surface launch and its leave/resume transition,
provided the notification and plugin generation remain current. It is not evidence that
an external task or plugin task succeeded. The plugin decides whether to
refresh or retry.
The app tracks browser return independently of the overlay. Closing the overlay
or marking a notice read does not cancel an outstanding return; replacement,
removal and generation retirement do. A plugin surface sheet likewise reports
`returned` only when it closes while the notification and generation remain
current.

There is no generic user dismissal, trash control, Dismiss all, or user-dismissal
event. `host.dismissNotification(id?)` remains the originating plugin's operation
for withdrawing resolved conditions, isolated to that plugin. Reading retains
the condition and never runs an action. Only explicit domain actions may change
application state. The trusted app-update notice has a single View action that
opens the existing Settings updater; it does not download in Notification
Center. This host-only action does not change plugin action routing. Resolved
conditions are removed without a history entry.

Hosts that reject unknown manifest permissions cannot load a plugin declaring
`notifications` until they support this contract. No new REST or WebSocket route
is introduced.

### `host.storage(command)`
Interact with persistent storage. Requires `pluginStorage`. Commands:
```javascript
// Read from storage
host.storage({
  type: "read",
  key: "keyName",
  namespace: "plugin.id"
});

// Write to storage
host.storage({
  type: "write",
  key: "keyName",
  namespace: "plugin.id",
  data: { foo: "bar" }
});
```

**Note:** namespace is not used by Decaid internally, the plugin storage is namespaced to the plugins' identifier. Ordinary plugin storage is included in backup and synchronization when ownership is known, but it may contain sensitive values and exported archives must be protected. Secure plugin settings and the separate credential store are excluded; they are never represented in `store.json`.

Backup `store.json` keeps its existing `namespaces` map and may add additive
`ownership` metadata for validated plugin ID/namespace claims. Installed,
disabled, and explicitly recorded previously installed plugins can therefore
be discovered without opening their namespace in the current session. Legacy
archives without ownership metadata remain compatible, and unidentified
legacy namespaces retain ordinary storage behavior. `skip` and `overwrite`
retain their existing conflict semantics.

In protected mode, an unauthorized export omits protected plugin storage and
adds only the non-sensitive `omissions: ["protected_plugin_storage"]` flag.
Import and synchronization do not modify omitted protected storage and report
an incomplete result rather than completion. A selected import that includes
owned storage remains pending while an affected plugin generation has a live
host-admitted driver connection or session, including an idle session. The
session is not disconnected, interrupted, or replayed; restoration begins
only after it closes. The pending response is session-scoped and uses generic
status text without revealing protected plugin identities.

These legacy commands answer with `storageRead {key, value}` and
`storageWrite <data>` events and carry no request ID. They are unchanged for
plugins that do not opt in to correlated results.

#### Correlated storage results (storage protocol 2)

Hosts that support correlated results expose `host.storageVersion === 2`.
Older hosts leave it undefined; keep using the legacy commands there. A plugin
opts in per command by adding `version: 2` and a `requestId`:

```javascript
let nextStorageRequest = 0;
const pending = new Map();

function storage(command) {
  const requestId = nextStorageRequest++;
  return new Promise((resolve, reject) => {
    pending.set(requestId, { resolve, reject });
    host.storage({ ...command, version: 2, requestId });
  });
}

// in onEvent(event)
if (event.name === "storageResult") {
  const entry = pending.get(event.payload.requestId);
  if (!entry) return;
  pending.delete(event.payload.requestId);
  event.payload.ok ? entry.resolve(event.payload.value) : entry.reject(event.payload.error);
}
```

- `requestId` is a nonnegative JavaScript safe integer (`0` to
  `Number.MAX_SAFE_INTEGER`). Each ID must be greater than every ID the same
  plugin generation already sent. Reused, lower or malformed IDs are dropped
  without a result, so the original request still gets its single result; the
  host keeps only the highest ID, so it cannot tell an unused lower ID from a
  reused one. The first drop in a generation is logged as a warning. Send IDs
  from one increasing counter and do not reorder commands before sending them.
  The sequence restarts with each new generation.
- Only `version: 2` opts in. A command with any other `version`, or none,
  stays on the legacy path unchanged, as it did before storage protocol 2.
- Every accepted command gets exactly one `storageResult` event, delivered
  only to the generation that sent it. Results for a generation that has been
  unloaded or replaced are discarded. Concurrent requests can settle in any
  order.
- Success: `{requestId, operation, generation, ok: true}`, plus `value` for a
  read (`null` when the key is missing). A version 2 command emits no legacy
  `storageRead` or `storageWrite` event.
- Failure: `{requestId, operation, generation, ok: false, error: {code,
  message}}`. `operation` is `null` when the command type is not `read` or
  `write`. Messages are fixed host strings; they never contain stored values,
  paths, credentials or exception details.

| `error.code` | Meaning |
| --- | --- |
| `invalid_command` | Unknown type, missing key, or a write without `data`. |
| `invalid_key` | The key is longer than 255 bytes of UTF-8. |
| `capacity` | The plugin already has 32 storage operations outstanding. |
| `quarantined` | An earlier write to this key timed out and has not settled. |
| `maintenance` | The host is restoring or maintaining this plugin's storage. |
| `timeout` | A read took longer than 5 seconds, or a write could not start within 5 seconds and was not applied. |
| `write_indeterminate` | A write started but did not settle within 5 seconds; it may still be applied. |
| `storage_error` | The storage backend failed, or a read value cannot be encoded as JSON. |

Bounds and ordering apply to legacy and version 2 commands alike:

- Keys are strings of at most 255 bytes of UTF-8, the Hive limit. Longer keys
  are refused before they reach storage, and a backup restore skips them. Values are not size-limited by the
  host.
- A timeout ends the plugin's wait, not the backend operation. A timed-out
  operation that reached the backend still counts toward the 32-operation
  budget until it settles; a queued write that gave up before starting frees
  its slot at once. The budget is per plugin and survives reload, so a
  replacement generation cannot bypass a stuck predecessor.
- Writes to the same key run one at a time in the order they were accepted,
  across generations. After a `write_indeterminate` result the key is
  quarantined: later writes to it fail with `quarantined` until the earlier
  write actually settles or the app restarts. Reloading the plugin does not
  clear quarantine, and the host never replays a timed-out write; the plugin
  decides whether to write again. Other keys stay writable.
- Reads have no read-after-write guarantee until the corresponding write
  succeeds.
- A version 2 command over the budget fails at once with `capacity`. A legacy
  command has no way to report that, so it waits for a free slot instead,
  behind at most 256 other waiting commands of the same plugin, and runs in
  arrival order. A legacy command that finds the wait full, or does not get a
  slot within 5 seconds, fails with `capacity`.
- Legacy events are dispatched only for operations that settle within the
  deadline; failed, refused or timed-out legacy operations are logged as
  warnings without an event, as failures were before.
- Every storage operation settles within its 5-second deadline, so unload and
  reload wait at most that long for outstanding storage work and a stuck
  backend cannot block lifecycle completion. Writes issued from
  `onUnload` are still accepted while the generation retires.
- Backup restore, data sync and every `/api/v1/store` route use the same
  storage coordinator, so a REST write to the plugin's namespace is ordered
  with plugin writes to the same key. Namespaces are matched by the Hive box
  they open: case-insensitively, and the REST `default` namespace is the same
  as `kvStore`.
- Backup restore and data sync hold the namespaces they restore. While a
  restore holds a namespace, new plugin reads and writes to it fail with
  `maintenance`, and so do REST reads, writes and deletes. Reads admitted
  before the restore are not waited for. A restore waits up to 5 seconds for
  outstanding writes to the namespaces it restores and is refused while any
  write stays unresolved; a refused restore imports no section of the
  backup.
- An automatically reloaded generation that was running before restoration is
  marked restricted. Its `onLoad` code, timers, Promise continuations, fetches,
  `host.decentProxy`, `host.localApi`, and unscoped `host.transport` actions
  retain their normal permissions but cannot initiate a device or machine
  action. Registration, logging, storage, notifications, timers, and passive
  events remain available. A host-admitted device connect may use only the
  existing invocation-bound transport or device session; that capability ends
  with the invocation or session, and it never enables the whole generation.
  Retired-generation cleanup keeps its existing stop, abort, disconnect, GATT
  read, and transport-close behavior. During host maintenance, cleanup handlers
  must pass the invocation capability supplied by the host as the trailing
  argument to their transport or GATT operation. A saved connect context or
  transport/GATT object alone confers no maintenance authority; missing or
  mismatched capabilities are refused. Ordinary operation outside maintenance
  is unchanged. Handlers that ignore the supplied capability continue to work
  normally, but cannot perform maintenance-time cleanup through that context.

### `host.decentProxy(path, options)`
Call the Decent account proxy without exposing stored credentials to plugin code. `GET` requires the read-only `proxy.decent_api` permission. `POST` requires the distinct write permission `proxy.decent_api.write` **and** is restricted to an explicit path allowlist (currently only `support/api/shot_upload`); other methods/paths are rejected and logged. The first request from each plugin id pauses for approval in Decaid's native UI. Explicit allow and deny decisions are remembered; denial or timeout rejects the call before any upstream request. The remembered decision belongs to the plugin's code, not only its id: removing the plugin forgets it, and so does replacing its code from another source (another repository, another branch, a switch between release and branch installs, a local ZIP or folder, or `PUT /api/v1/plugins/:id/source`), so the new code is asked again. Updates from the repository and branch the plugin was installed from keep it.

```javascript
const response = await host.decentProxy("support/api/sn", {
  method: "GET",
  query: { onlyespressomachines: "1" }
});

if (response.status === 200) {
  const serials = response.body.trim().split("\n");
}

// POST with a body (needs proxy.decent_api.write; only allowlisted write paths)
const upload = await host.decentProxy("support/api/shot_upload", {
  method: "POST",
  body: JSON.stringify(shot),
  contentType: "application/json",
  gzip: true
});
```

The returned object has `{ status, headers, body }`. Consent denial or non-decision rejects with `error.code === "account_consent_denied"`. `GET` (read) needs `proxy.decent_api`; `POST` (write) needs `proxy.decent_api.write` and a path on the write allowlist. Credentials are attached in Dart and never exposed to plugin JS.

Missing or known-invalid stored credentials reject with
`error.code === "account_authentication_required"` before any upstream request.
An upstream HTTP 401 remains a response with `status: 401`.
Only a 401 for unchanged credentials and authentication generation invalidates
the host account. A late response cannot invalidate a newer login, even when
that login uses the same stored credentials.
The generation is captured with the final post-consent credential snapshot;
account changes during that snapshot or an unfinished login abort before sending.
Failure to reread credentials after an upstream 401 suppresses invalidation but
does not replace the upstream response with a storage exception.

The optional `gzip` boolean lets a plugin request host-side compression for its
POST body. It defaults to false; omitting it or passing false forwards the body
unchanged, even for shot-upload JSON. Invalid types reject the request before
upstream traffic. With `gzip: true`, Decaid compresses bodies of at least 1,024
UTF-8 bytes only when gzip reduces their size, setting `Content-Encoding: gzip`
and preserving `Content-Type`. The proxy does not infer compression from an
endpoint or media type. Permissions, the write allowlist, and native account
consent still apply. A failed compressed POST has no automatic plain-body
fallback. This transport option is not a user-facing upload setting.

### `host.localApi(path, options)`
Call the plugin and skin management routes of Decaid's own REST API in-process,
with the authority to manage plugins and skins. Requires the `manage.extensions`
permission. It is the only way a plugin reaches the management routes listed in
[Plugin Lifecycle Management](#plugin-lifecycle-management-rest-api) with an
authority of its own. A plugin's `fetch` to the plugin and skin management
routes on this device, and to settings writes that change the skin or automatic
updates, is refused in both modes except for its own settings, enabled state
and removal (see [HTTP Requests](#http-requests)), and `host.transport` cannot
open a raw `tcp` or `tls` connection to the API port. Those own-id routes are
reached by `fetch` without authority, so they are refused (401/403) while
extension management protection is ON, even though they work in compatibility
mode where no credential is needed.

`path` is a path under `/api/v1/`, optionally with a query string. A scheme, a
host, a port or a fragment is refused.

`host.localApi` builds its request in process and sends no `Origin` header, so
the browser-origin check in `doc/Api.md#browser-origins` never applies to it: an
approved plugin is judged by its grant, in both modes. A plugin that calls the
API with `fetch` from its own page sends that page's origin, which is the API
origin because plugin pages are served on the API port; those calls pass the
origin check and are judged by the credential policy instead.

`host.localApi` reaches these routes and no others:

| Routes | What they are |
|--------|---------------|
| The 18 plugin and skin routes decaid#1031 put behind `extensions:manage` (and that need a token only while extension management protection is ON): those marked **yes** in [Plugin Lifecycle Management](#plugin-lifecycle-management-rest-api) and the skin routes in `doc/Skins.md` (`doc/Api.md` lists them all), except `PUT /api/v1/plugins/:id/machine-control`, which no plugin calls | The plugin and skin management operations |
| `GET /api/v1/plugins`, `GET /api/v1/plugins/{id}/settings` | Reading plugins and their settings |
| `GET /api/v1/webui/skins`, `GET /api/v1/webui/skins/default`, `GET /api/v1/webui/skins/{id}`, `GET /api/v1/webui/server/status` | Reading skins and the skin server |
| `POST /api/v1/settings` with a JSON object holding only `defaultSkinId` or `automaticUpdateCheck` | The settings that choose the default skin and turn automatic update checks on or off (plugin and skin updates are installed; app updates are only offered) |

Any other request is rejected before it is sent, whatever the plugin's other
permissions: machine control, workflow, other settings (`webUiPath` included,
which serves an arbitrary folder and stays with token holders), reading
settings, data export, import and sync, the key-value store, the account proxy,
skin assets and plugin-defined endpoints (`/api/v1/plugins/{id}/{endpoint}`) are
all out of reach. `host.localApi` does not stand in for the `api` permission,
and `api` gives no management authority. A plugin that holds `api` keeps calling
the rest of the API with `fetch`, which carries no management authority of its
own and is how it reads `GET /api/v1/settings`; a plugin that holds only
`manage.extensions` has no call of its own into the rest of the API.

That limit is on what the plugin itself can call, not on what it can cause.
Managing extensions means choosing the code that runs on the device: a plugin
with `manage.extensions` can install or rewrite a plugin whose manifest holds
`api` or any other permission, and can approve an update that adds one,
including to itself. With one call it can rewrite its own source with `api`
added: a source write applies the manifest directly, without a pending update.
Treat the permission as full trust in the plugin; the install warning says to
allow it only for a plugin you trust completely.

| Option | Default | Meaning |
|--------|---------|---------|
| `method` | `GET` | `GET`, `POST`, `PUT` or `DELETE` |
| `body` | none | A string is sent as is; any other value is JSON-encoded |
| `contentType` | `application/json` when there is a body | Request `Content-Type` |

The promise resolves to `{ status, headers, body }`, where `body` is the response
text. An HTTP error such as 400 or 409 is a resolved response, not a rejection.

```javascript
const list = await host.localApi("/api/v1/plugins");
const plugins = JSON.parse(list.body);

await host.localApi("/api/v1/plugins/my.other.reaplugin/enable", {
  method: "POST"
});

const install = await host.localApi("/api/v1/plugins/install/github-release", {
  method: "POST",
  body: { repo: "acme/my-plugin" }
});
if (install.status !== 200) {
  host.log("install failed: " + install.status + " " + install.body);
}
```

Errors (the promise rejects with an `Error`):

- `PluginPermissionError` when the manifest does not hold `manage.extensions`.
  Decaid checks this in JavaScript and again on the Dart side.
- `Plugin generation changed` when the plugin was unloaded or reloaded after the
  call started.
- `localApi path must start with /api/v1/` for any other path, and
  `localApi does not support method ...` for another method.
- `localApi reaches only the plugin and skin management routes, not ...` for a
  route outside the table above, and `localApi changes only these settings: ...`
  for a settings body that is not a JSON object of those two keys.
- `Local API request timed out` after 60 seconds, and an error when the response
  is larger than the plugin fetch response limit.

Authority rules:

- The authority belongs to the loaded generation of the plugin. It ends when the
  plugin is unloaded, disabled, uninstalled or reloaded, before `onUnload` runs,
  and a reloaded plugin gets a new one only if its manifest still holds the
  permission.
- It is checked again on every request, so a request sent after the plugin
  stopped is refused even if the call was prepared earlier. A request that was
  admitted while the authority was valid runs to completion, as a request
  admitted before a token was revoked does.
- It is attached only to `host.localApi`. `fetch` and `host.transport` never
  carry it, including requests to `localhost` or the device's own address.
- No token exists in JavaScript. The request is dispatched in-process and carries
  the plugin's grant, which a network caller cannot present.
- The plugin cannot supply headers or a host. A redirect response is returned to
  the plugin as data and is not followed.

A plugin with this permission can approve pending permission updates, including
its own. That delegation is what the permission is for: hand it only to plugins
you trust as much as the native settings screens.

## Events System

### Events from Flutter → Plugin

Plugins receive events in the `onEvent` method:

Machine broadcasts require `events.machine`. Shot lifecycle and import batch
broadcasts require `events.shots`. Workflow broadcasts require
`events.workflow`.

- **`stateUpdate`**: Machine state changes (temperature, pressure, flow, etc.)

  ```javascript
  {
    name: "stateUpdate",
    payload: {
      groupTemperature: 93.5,
      targetGroupTemperature: 94.0,
      pressure: 9.2,
      flow: 2.1,
      // ... other machine metrics
    }
  }
  ```

- **`workflowUpdated`**: Contains exactly the current workflow serialization
  returned by `WorkflowController.currentWorkflow.toJson()`. A permitted plugin
  receives the current workflow when a controller is attached or replaced and
  after each successful load or reload. Later events are delivered when the
  workflow revision changes. The payload is the same serialization
  `GET /api/v1/workflow` returns and includes its top-level `profileHash`, the
  host-computed content hash of the payload's own embedded `profile`. Read that
  field for profile identity instead of re-deriving a hash or matching on a
  title; see [Api.md](Api.md#workflow-profile-hash).

  ```javascript
  {
    name: "workflowUpdated",
    payload: {
      id: "workflow-id",
      name: "Espresso",
      description: "",
      profileHash: "profile:a3f2c8b4d1e6f9a21c7d",
      profile: { /* profile fields */ },
      context: {
        targetDoseWeight: 18.0,
        targetYield: 36.0
      },
      steamSettings: { /* steam fields */ },
      hotWaterData: { /* hot-water fields */ },
      rinseData: { /* rinse fields */ }
    }
  }
  ```

- **`shutdown`**: Plugin is about to be unloaded
- **`notificationAction`**: A host-approved notification action or browser-return
  event. Requires `notifications`; see `host.notify` for the targeted payload
  and lifecycle. No action event is broadcast to unrelated plugins.
- **`notificationResult`**: A targeted persistence result for `host.notify`.
  Requires `notifications`; see the request ID, status and rejection reasons
  above. Other plugins cannot receive the result.
- **`decentAccountChanged`**: The host account's authentication or registered
  machines changed, or an explicit account refresh was requested. Payload is
  `{}` and requires `proxy.decent_api`. Invalidate account-derived caches and
  refetch required data before retrying account operations. The event
  contains no account identifiers or credentials.
- **`storageRead`**: Response to a storage read request

  ```javascript
  {
    name: "storageRead",
    payload: {
      key: "lastUploadedShot",
      value: "shot-12345"
    }
  }
  ```

- **`storageWrite`**: Confirmation of storage write
- **`storageResult`**: Correlated result of a version 2 `host.storage` command;
  see "Correlated storage results" above. Delivered only to the generation that
  sent the command.
- **`shotStored`**: A new shot finished persisting from a live shot, a Settings JSON import, or a backup restore. De1App history imports (onboarding and Data Management) do not emit `shotStored`; they emit one `shotsImported` batch. Payload: `{id: "<shot id>"}`.
- **`shotsImported`**: A De1App history import stored one or more shots. Requires `events.shots`. Delivered once after the import stores its shots, to every permitted plugin, with only successfully stored IDs in import order. Skipped duplicates and failed writes are omitted; empty, all-duplicate and all-failed imports emit neither `shotsImported` nor `shotStored`. Only the De1App import writes suppress `shotStored`; a concurrent live shot keeps its own `shotStored` event. This event does not change bean inventory; imported shots must not decrement it.

  ```javascript
  {
    name: "shotsImported",
    payload: {
      source: "de1app",
      ids: ["de1app-123", "de1app-456"]
    }
  }
  ```

  **Migration (0.9.6, breaking change from #964):** Handle `shotsImported` by refreshing indexes, recents and derived views once per batch, not by fetching every shot. Keep `shotStored` for live shots, other import paths and older hosts, which still send individual events for De1App history. An older plugin that listens only for `shotStored` will miss the batch. Its index can stay stale until the plugin rescans the stored shots. Decaid does not replay missed events.
- **`shotUpdated`**: A stored shot was edited (e.g. notes in History, `PUT /api/v1/shots/<id>`, or a changed backup overwrite). The payload always contains `id`, `shot` (current metadata without measurements), and `patch` (fields changed by this mutation). PUT preserves the submitted request patch; native edits provide an equivalent field patch; backup overwrites provide changed replacement metadata, with removed fields set to `null`. Measurement-only overwrites can have an empty metadata patch. Unchanged, skipped, and failed imports emit no Shot event. Events are per Shot, not batched. The Visualizer plugin uses the patch to forward-sync only edited fields without overwriting unrelated remote edits.

  ```javascript
  {
    name: "shotUpdated",
    payload: {
      id: "shot-12345",       // local shot id
      shot: { /* full shot without measurements */ },
      patch: { annotations: { espressoNotes: 'edited notes' } }
    }
  }
  ```

#### Visualizer Forward Sync

The bundled Visualizer plugin merges recipe and shot-review tags, reads the current Visualizer tags before replacing them, and forwards later local edits in order. Visualizer tag writes require a Visualizer Premium account. The upload endpoint returns `202` with `visualizer_id` after the Visualizer upload succeeds while the tag PATCH continues in memory. Follow-up failures, including Visualizer's premium-account rejection, are reported through `shotForwardSyncError` and `forwardSyncStatus`; tag ownership is restored after an app or plugin restart. Pending work is not restored though.

Upload folds the `grinderBurrs` snapshot recorded on the shot into the uploaded `grinder_model` (Visualizer has no separate field for them). Back-sync suppresses only a value that matches the string it uploaded, compared on normalized text, so a genuine remote edit still applies; an applied edit takes ownership of the field, clearing the shot's burrs snapshot so a re-upload does not decorate the edited text again — see `doc/AI_PLUGINS_NOTES.md` for why and how.

### Events from Plugin → Flutter

Plugins can emit custom events that the Flutter app can listen to:

```javascript
host.emit("timeToReady", {
  remainingTimeMs: 120000,
  heatingRate: 0.5,
  status: "heating",
  message: "02:00 remaining"
});
```

The event name is tied to the api endpoint, defined in the plugin manifest.
When Decaid matches an external request to an endpoint that is defined in the
plugins manifest,
it will send over events emitted by the plugin.

The bundled `time-to-ready.reaplugin` records the group temperature when the
machine first reports below-target operation, with the reference reset on
sleep, a target temperature change, or cooling 2 K below the session start. It
estimates the remaining time from the recent heating rate rather than the whole
climb: it keeps an 18-second trailing temperature window, requires at least eight
samples, and measures the rate over the shortest span that shows a clear rise
(six, twelve, then eighteen seconds, trimming any leading plateau). The estimate is
`max(readyTemperature - currentTemperature, 0) / heatingRate`, rounded to
ten seconds and clamped to 5-300 s. `readyTemperature` is `targetGroupTemperature`,
except on a DE1-family machine, where it is `targetGroupTemperature - 10`.

A DE1 reports ready with the group head about 10 K below its target and keeps
climbing for another minute or more (#1396), so that is its finish line. While it
still reports `idle` + `preparingForShot` past that point the plugin holds a 5 s
countdown, and once it leaves `preparingForShot` for another `idle` substate the
plugin reports `reached` until the machine prepares again, sleeps, or the target
changes. `heatingRate` reports the recent rate in degrees per second.

The plugin holds the `api` permission to read `GET /api/v1/machine/info` and
cache `model`. Discovery treats a non-2xx response, an unparseable body or an
empty model as a failure, retries five times at 30 s intervals, and re-runs at most
once a minute from the state stream, so a machine that connects after startup is
classified without a restart and a machine swap resets the heating session instead
of inheriting the previous classification. Pending retries are cancelled on unload
and a response that arrives after unload is discarded.

On a Bengle the first published countdown of a heating session becomes its
ceiling, and later publications may only decrease. A DE1 group head heats at two
distinct rates with a sharp bend between them, so the estimate made before the bend
is too short; on DE1-family machines the countdown follows the recent rate in both
directions. If machine info is unavailable the plugin stays on the ceiling and
counts to the full target.

Stall detection keeps its own 30 second history, separate from the 18 second rate
window, and answers one question: did the group climb at least 0.25 K above its
coldest reading in the past 30 seconds? Measuring from the coldest reading keeps a
machine recovering from a temperature dip in the countdown. The history retains the sample just before the cutoff, so ordinary
sampling jitter cannot make the window look incomplete and suppress a stall
indefinitely. The continued-heating threshold is derived from the same numbers - a
rise of `0.25 K * 18 / 30` over the rate window - so there is no band of
slow-but-real heating that neither publishes nor stalls. A machine that is not
heating, such as one whose standby switch is on, reports `status: "not_heating"`
as soon as a full window gained less than 0.25 K. That check runs before the rate
is measured, so it also ends a countdown already in progress, and the display cap
is released so a later resume starts clean. Continued cooling past the 2 K session
reset keeps the history and stays `not_heating`. Short pauses stay in the countdown.

The 30 second rise is deliberately not used as the ETA rate. Heaters ramp slowly at
first, so a 30 second average lags the current rate: on the recorded Bengle cold
start it put the first estimate 98 s off, against 9 s for the recent rate.

Once a session has published, the five-kelvin start gate is no longer required:
a slow positive ramp keeps its countdown as long as the window gained more than
0.15 K, which is what a decelerating DE1 approaches near target. Below that, the
stall detector decides between `not_heating` and continued measurement.

A session that published and then stalled can publish again without the start gate
once the newer half of the rate window averages more than 0.075 K above the older
half. Averaging keeps a single noisy reading on standby from starting a countdown,
while a slow reheat such as 0.03 K/s regains it. A session that never published
still has to pass the start gate.

That ceiling is stricter than de1app, whose own monotonic guard is unreachable: its
`force_update` flag is set to `1` immediately before the comparison, so the guard
never runs.

`status: "insufficient_data"` with `remainingTimeMs: null` is published until the
recent rate is established. The heating skin renders that state and `not_heating`
as "Heating" without a countdown.

Example:

```bash
npx wscat -c ws://localhost:8080/ws/v1/plugins/time-to-ready.reaplugin/timeToReady

```
Will open a websocket through which Decaid will forward all the `timeToReady` events

## HTTP Requests

Plugins can make HTTP requests using the standard `fetch` API (polyfilled by the host):

Plugin `fetch` requires `api`. Declared HTTP endpoints also require `api` before
Decaid dispatches a request to the plugin.

`fetch` can reach Decaid's own API at `localhost:8080` or the device address,
but it does so as an ordinary network client with no authority. Plugin and skin
management from a plugin goes through
[`host.localApi`](#hostlocalapipath-options) with the `manage.extensions`
permission, in both modes. A plugin that gets `plugin_management_forbidden`
needs one change: declare `manage.extensions` and send the same request through
`host.localApi` instead of `fetch`. It reaches every plugin and skin management
route and the `defaultSkinId` and `automaticUpdateCheck` settings, which is
everything this refusal covers except `webUiPath`, a setting no plugin changes.

- These writes never leave the device: any plugin route for another plugin's
  id (`enable`, `disable`, `settings`, `source`, `update/approve`, `DELETE`);
  the plugin's own `source` and `update/approve`, which would change its code
  or permissions (a source write applies a manifest with new permissions
  directly); the install and update routes, which can replace any plugin;
  every skin management route (install, update, remove, `PUT
  /api/v1/webui/skins/default`, and starting or stopping the skin server); and
  `POST /api/v1/settings` with a JSON body that holds `webUiPath`,
  `defaultSkinId` or `automaticUpdateCheck`, whatever their values. The skin
  runs as the app's main page with a trusted origin, so a skin the plugin could
  install or pick would manage plugins for it. `fetch` resolves with `403` and
  `{"error":"Plugin <id> cannot manage plugins or skins through fetch. Use host.localApi instead (requires the manage.extensions permission): it reaches the plugin and skin management routes and the defaultSkinId and automaticUpdateCheck settings.","code":"plugin_management_forbidden"}`.
  This holds in both modes, for every plugin including one with
  `manage.extensions`, and for every spelling of the path. The check runs
  against the peer the request is connected to, before any header is sent, so
  it covers `localhost`, `127.0.0.1`, `[::1]` and this device's own addresses.
  Plugin `fetch` connects directly and ignores any HTTP proxy configured in the
  environment, so the peer is the server itself. The check covers direct
  connections only: a relay on the network that forwards to this device's API
  port (a reverse proxy, or a router's hairpin NAT) is a different peer and is
  outside it, like any other client on the network. Plugin `fetch` follows
  redirects itself, with `HttpClient`'s rules, and checks every hop the same
  way, so a redirect from another server cannot carry it to a refused route.
- The plugin's own `settings`, `enable`, `disable` and `DELETE` answer 401
  while extension management protection is ON, whatever headers the plugin
  sets, and work in compatibility mode. Reading routes such as
  `GET /api/v1/webui/skins` and settings writes without those three keys stay
  open in both modes.
- `host.transport` cannot open a raw `tcp` or `tls` connection to the API port
  on this device (`host_api_forbidden`).
- Backups and other plugins' storage: every route under `/api/v1/data/`
  (export, import, the pending-import routes and sync in every mode), and
  every `/api/v1/store/<namespace>` route, read or write, for a namespace
  another plugin owns. A backup carries every plugin's storage, and a restore
  or sync also sets the skin and update settings. `fetch` resolves
  with `403` and
  `{"error":"Plugin <id> cannot back up, restore or sync app data, or reach another plugin's storage, through fetch. It keeps its own data with host.storage.","code":"plugin_data_forbidden"}`,
  with the same peer check, in both modes and for every plugin including one
  with `manage.extensions`. No `host.localApi` route replaces these. The
  plugin's own namespace and namespaces no plugin owns, such as a skin's
  settings, stay open.

Writes to the host's own `/api/v1/machine/*` routes need the user's
[machine control grant](#machine-control-grant); machine reads and the rest of
the API stay open to `fetch`, as they are to any client on the network. These
rules apply to the plugin's JavaScript runtime. A page the plugin serves runs in
a browser and is an ordinary browser request, not a plugin request.

### Machine control grant

A plugin `fetch` that writes (any method but `GET`/`HEAD`) to the host's own
`/api/v1/machine/*` routes, for example `PUT /api/v1/machine/state/espresso`,
reaches the API only after the user has allowed that plugin to control the
machine. There is no manifest permission for it: a stock Decaid rejects unknown
permission names, so the grant is a host-side, per-plugin setting the user turns
on.

**Machine control is approved only in native Settings on the device that runs
Decaid, normally the tablet.** There, open **Plugins** on the Decaid dashboard
and turn on **Allow machine control** on the plugin's card (shown for plugins
holding `api`). A phone or any other browser on the LAN, including Streamline or
another skin opened there, cannot grant it: there is no network approval. Those
clients use the grants already approved on the tablet, so a plugin approved
there works the same whichever device the user drives Decaid from. When a
plugin is refused, the fix is that one step on the tablet.

- Without the grant the call does not reach the API. `fetch` resolves (it does
  not reject) with `status` 403 and a JSON body
  `{"error": "Plugin <id> is not allowed to control the machine. ...",
  "code": "machine_control_not_granted"}`, and Decaid shows a notice under the
  plugin's name: "<plugin name> tried to control the machine and was refused.
  To allow it, on this device open Plugins on the Decaid dashboard and turn on
  "Allow machine control" on the <plugin name> card. A phone or browser cannot
  allow it." It is shown once per load of the plugin: later refused writes do
  not raise it again, even after the user dismisses it, until the plugin is
  reloaded. Handle the 403 by telling the user to approve the plugin on the
  tablet; retrying does not help.
- The switch on the card both allows and forbids it. `GET /api/v1/plugins`
  reports it as `machineControl`. `PUT /api/v1/plugins/<id>/machine-control`
  with `{"granted": false}` revokes it (an extension-management route:
  `extensions:manage` token while protection is ON); `{"granted": true}`
  answers 403 `machine_control_forbidden` from every caller, in both modes.
- No plugin can change a grant, not even revoke one: `host.localApi` refuses
  the route, and a plugin `fetch` to it on the host answers 403
  `machine_control_forbidden`, whatever the protection mode. Nor can a page a
  plugin serves: the route answers 403 `machine_control_forbidden` in both modes
  to a request whose `Origin` is the API origin itself (only plugin endpoints
  serve pages there) or whose `Referer` is a plugin page under
  `/api/v1/plugins/`. Skins and other clients can revoke a grant; only the
  native Plugins screen gives one.
- The grant constrains the plugin's JavaScript runtime only. A page the plugin
  serves (see [Serving HTTP Endpoints](#serving-http-endpoints)) runs in a
  browser on the API origin, and its own requests are browser requests under
  the normal rules, like a skin's: its writes to `/api/v1/machine/*` work with
  or without the grant, in both modes. Opening a plugin's page therefore gives
  that page the same machine control as any skin; the grant does not cover it.
- The host checks the grant of the plugin whose realm sent the request (see
  [Plugin isolation](#plugin-isolation)); nothing in the request names the
  plugin, so one plugin cannot use another plugin's grant.
- The grant survives restarts and version-only updates. Removal, a change to
  `plugin.js`, or a change of installation source clears it. For GitHub installs
  the source is the repository, release versus branch, and the branch name.
  A new tag or commit alone does not change it. Installing identical code from
  another repository or writing local source over a managed install requires
  fresh native approval. Repeated local source writes with unchanged code keep
  the grant. A ZIP or folder snapshot has no verifiable origin, so installing
  one over an existing plugin requires fresh approval.
- The grant changes with the settings swap, independently of whether passwords
  are kept or cleared. A refused replacement leaves the grant alone. Successful
  rollback restores the previous grant with the previous code, source and
  settings. A later revocation still applies. The host compares `plugin.js`,
  not code the plugin might evaluate from settings, storage or the network.
- A granted plugin's own HTTP endpoints (`/api/v1/plugins/<id>/<endpoint>`)
  answer any client, other plugins' `fetch` included. An endpoint that writes
  machine routes on the caller's behalf passes its grant on to whoever calls
  it, so let the plugin decide what it writes, not the caller.
- Firmware (`/api/v1/machine/firmware`, `/api/v1/machine/firmware/apply`) is
  refused for every plugin, with or without the grant, as 403
  `{"code": "machine_control_forbidden"}`. So is a `fetch` to the raw machine
  socket `/ws/v1/machine/raw`. `host.transport` refuses a WebSocket that
  connects to `/ws/v1/machine/raw` on this device's API port, by any host name
  or address, for every plugin (`machine_control_forbidden`). Plugin WebSockets
  never follow redirects, as in a browser: a `3xx` answer to the handshake fails
  the `open()`, so a redirect cannot lead one to the raw socket. Raw `tcp`/`tls`
  to the API port is refused for every plugin anyway (see
  [HTTP Requests](#http-requests)).
- The target counts as the host when the connection it opened goes to loopback,
  `0.0.0.0` or an address of this device, on the API port. The check uses the
  peer address of the open connection, before the request is sent, so a host
  name that resolves differently on a second lookup cannot slip past it.
  Plugin `fetch` and WebSockets connect directly, never through a proxy from
  the environment. The check covers direct connections only: a relay on the
  network that forwards to this device's API port (a reverse proxy, or a
  router's hairpin NAT) is a different peer and is outside it, like any other
  client on the network.
- The grant covers `/api/v1/machine/*` only. These routes also affect the
  machine or a shot in progress, stay open to any plugin with `api` (and to any
  client on the network) and need no grant:
  - `PUT /api/v1/workflow`, which uploads the workflow's profile and shot
    settings to the machine;
  - `POST /api/v1/settings` with `chargingMode` or the night-mode keys
    (`nightModeEnabled`, `nightModeSleepTime`, `nightModeMorningTime`), which
    switch the machine's USB charger, and with `gatewayMode`, which changes how
    Decaid drives shots;
  - `POST /api/v1/presence/settings` and the `/api/v1/presence/schedules`
    routes, which wake the machine or let it sleep on a schedule;
  - `PUT /api/v1/devices/connect`, `PUT /api/v1/devices/disconnect` and
    `PUT /api/v1/devices/forget`, and the `connect` and `disconnect` commands
    on the `/ws/v1/devices` WebSocket, which can drop the machine connection,
    also during a shot;
  - the scale routes (`/api/v1/scale/*`, `/api/v1/scales/<id>/tare`), whose
    tare and timer commands feed stop-at-weight during a shot, and the grinder
    routes (`/api/v1/grinder/*`).

```javascript
// Basic GET request
const response = await fetch("https://api.example.com/data");
const data = await response.json();

// POST with authentication
const authHeader = "Basic " + btoa(username + ":" + password);
const upload = await fetch("https://api.example.com/upload", {
  method: "POST",
  headers: {
    "Authorization": authHeader,
    "Content-Type": "application/json"
  },
  body: JSON.stringify(data)
});
```

**Note**: The JavaScript environment has limited APIs. Currently available:

- `fetch()` for HTTP requests
- `btoa()` for base64 encoding (polyfilled)
- Standard JavaScript language features

## BLE Declaration Work in Progress (#809)

Manifest parsing accepts the separate `transport.ble` permission, `scale` and
`grinder` driver types, their type-specific capabilities, and one `ble.match`
declaration per plugin. BLE binding and public non-BLE registration use the same
typed adapter for each driver type.
Accepting a declaration does not grant GATT access. See
`doc/plans/issue-809-design.md` for the remaining implementation and tests.

The matcher supports a case-insensitive `name` predicate (`exact`, `prefix`,
or `contains`, 1-248 characters), and/or `serviceUuids` (1-64 UUIDs). It does not
trim names. UUIDs accept 16-, 32-, and 128-bit forms and serialize as lowercase
128-bit UUIDs. Name and service predicates combine with AND; the service list
uses any-of semantics. Unknown keys and unconstrained matchers are invalid.

`name` may also be a list of 1-64 predicates, for a device family whose models
advertise unrelated names. The name condition holds when any entry matches, and
one invalid entry rejects the whole matcher. Each form serializes as declared.
The list form needs Decaid 0.9.6 or later; earlier versions reject the manifest,
so the plugin does not load there.

```json
{"match": {"name": [{"prefix": "lunar"}, {"prefix": "pearl"}]}}
```

Incomplete evidence remains indeterminate. A complete observation proving a
required name is absent makes the matcher a non-match. The evidence cache keeps
complete observations over incomplete ones regardless of source, uses observation
time between equally complete records, and never merges records. A proven false
predicate makes the matcher a non-match. A definite match cannot win against an
indeterminate competing driver. Two definite matches conflict. Discovery and connection
admission still need to use these arbitration primitives.

### Runtime-v2 session info

Plugin-created and BLE-backed device connection contexts share
`context.publishInfo(info)`. The device type defines the accepted fields.
Publications use the existing plugin-generation, registration/binding and
connection-session fencing and shared 64 KiB JSON payload bound. Oversized info
returns `resource_limit`; retired contexts return `stale_session`.
The shared device-request bridge rejects non-finite JavaScript numbers (`NaN`,
`Infinity`, `-Infinity`), all boxed numbers (`new Number(...)`, including finite
values), and primitive or boxed BigInt values (`1n`, `Object(1n)`) at any JSON depth
with `invalid_argument` before serialization. This
applies to info, snapshots and other device request payloads; explicit `null`
remains supported.
Session info clears when the connection retires, including replacement startup,
disconnect, failed startup, reported connection/protocol failure, replacement or
unregister, plugin unload/reload and dispose. Info does not satisfy readiness.
Invalid info may propagate from a BLE notification callback without retiring an
otherwise healthy connection; snapshot and protocol failures retain their
existing failure semantics.

### Non-BLE Scale Registration

Declare a Scale driver in the manifest. No `transport.ble` permission is needed:

```json
"drivers": [{"id": "memory", "type": "scale"}]
```

A minimal synthetic Scale plugin can register an instance during `onLoad`:

```javascript
function createPlugin(host) {
  return {
    id: "example.scale",
    onLoad() {
      return host.devices.register({
        driverId: "memory",
        instanceId: "one",
        name: "Memory Scale"
      }, {
        async connect(context) {
          await context.publish({weight: 0});
        },
        disconnect() {}
      });
    }
  };
}
```

Each connect invocation receives a fresh context with `transport`,
`publish(snapshot)`, and `reportDisconnected()`. Network `transport` uses the
existing invocation-owned transport API and requires the corresponding network
permission. Capture this context in protocol callbacks; do not look up a mutable
current context when a delayed callback runs. The host rejects stale-session
publications and failure reports. The persistent registration exposes `deviceId`
and `unregister()`, not publication or failure-reporting methods.

Scale disconnect remains in progress until the manager's bounded handler
invocation and host transport cleanup finish. Reconnect waits for that retirement,
including when the handler throws or times out. Host cleanup also closes transports
opened by a connect handler that already completed; old handles cannot send into
a replacement session. The adapter does not apply a separate disconnect timeout.

Weight is finite signed grams. Optional `battery` is an integer from 0 to 100;
omission or null means unknown, including in existing controller serialization.
Optional finite `flow` and nonnegative integer `timerMs` require `flow` and
`timerTelemetry` capabilities respectively. Battery requires `battery`.
Arbitrary timestamps and unknown publication fields are rejected.

Declare optional commands in manifest `capabilities`: `tare` requires a `tare`
handler; `timerControl` requires `startTimer`, `stopTimer`, and `resetTimer`;
`displayControl` requires `sleepDisplay` and `wakeDisplay`. Host registration
validates handlers against these declarations, including direct bridge calls.
Unsupported operations fail with `unsupported_operation`, not success.
Disconnect-to-sleep recovery policy is not yet complete in this branch.

Readiness requires both successful `connect` completion and a valid weight.
Up to 256 initialization samples are retained for controller activation, then
delivered once. Initialization is bounded; invalid samples cannot mark ready.
Publication-ingress timestamps are provisional pending the required timing gate.

#### Scale session info

Both plugin-created and BLE-backed Scales use the
[shared runtime-v2 session info lifecycle](#runtime-v2-session-info):

```javascript
await context.publishInfo({firmwareVersion: "R029", batteryLevel: 87});
```

Only `firmwareVersion` and `batteryLevel` are accepted. Firmware is an opaque
string (including an empty string) or `null`. Battery is an integer from 0 to
100 inclusive or `null`; a non-null battery requires the existing `battery`
capability. Omitted fields preserve accepted values; explicit `null` clears
that field. Empty objects, unknown keys, malformed values, capability mismatches
and out-of-range values, including `NaN`, `Infinity`, `-Infinity`, all boxed
numbers, and primitive or boxed BigInt values, return `invalid_argument` without
changing accepted info.

Accepted info is available to native `DeviceInformationCapable` consumers and
`GET /api/v1/scale/info`; cleared fields are omitted from the response. Info is
separate from weight snapshots and does not replace the valid-weight readiness
requirement. No info enters device inventory, persistence or a new WebSocket.
Existing v1 Scale plugins that never call `publishInfo` remain compatible.

### Grinder Registration

Declare a Grinder driver with only the controls it supports:

```json
{"drivers":[{"id":"grinder","type":"grinder","capabilities":["startStop","grindSetting","rpmControl"]}]}
```

A read-only Grinder may declare observations without any command capabilities:

```json
{"drivers":[{"id":"grinder","type":"grinder","observations":["setting","rpm"]}]}
```

`observations` is a unique array of standard names (`setting`, `rpm`), valid only
for Grinder drivers. Unsupported names and invalid declarations are rejected.
Observations never enable handlers, command capabilities or writable controls.
No observation metadata is exposed as a control; unknown vendor values stay in
plugin diagnostics unless mapped to a standard observation.

Optional driver `controls` describe only declared `grindSetting` and `rpmControl`
capabilities. `grindSetting` supports `{ "kind": "opaque" }`, finite numeric
`min`/`max` and optional positive `step`, or a nonempty unique string `values`
array with `kind: "enumerated"`. `rpmControl` supports numeric descriptors
with nonnegative integer `min`/`max` and optional positive integer `step`.
Bounds are inclusive; `step` guides adjustment only. For example, numeric
grind 1–80 / step 1 and RPM 60–120 need no vendor-specific host logic.
Unknown descriptor fields and unsupported capabilities fail manifest acceptance.

Registered Scale, Sensor and Grinder adapters share a fixed
`PluginDeviceSurfaceAuthority`: explicit plugin ownership, validated declared
surfaces and one host URL resolver. Ownership is never inferred from `deviceId`.
Grinder session availability filters this authority without changing declarations.

### Native per-device settings

Device management consumes the driver's declared surface with `role: "settings"`
through `PluginDeviceSurfaceAuthority`. This applies to Scale, Sensor, Grinder,
and other plugin-backed devices, without requiring a connection or filtering by
session availability. Devices with no settings-role surface have no settings action.
The host validates surfaces against declared same-plugin HTTP endpoints and the
`api` permission when parsing the manifest.

```json
{
  "permissions": ["api", "pluginStorage"],
  "drivers": [{
    "id": "grinder",
    "type": "grinder",
    "surfaces": [{"id": "settings", "role": "settings", "endpoint": "device-settings"}]
  }],
  "api": [{"id": "device-settings", "type": "http", "data": {}}]
}
```

The native action opens the authority-built `href` against `http://localhost:8080`
in the platform in-app browser, preserving its `ui=1`, `deviceId`, and optional
display-only `deviceName` query. Native device management supplies the name to the
shared authority, which encodes all query values once; the UI does not rebuild
the query. The name is not identity, and ownership is not inferred from device IDs.
Other authority callers that omit the name retain their existing hrefs. Only
the current device instance may launch; retired, replaced, and unloaded instances
are fenced. The plugin owns identity validation and per-device persistence through
its namespaced KV store (`pluginStorage` permission), separate from plugin-global
settings and native auto-connect preferences. No native mirror store is created.

Both `host.devices.register` and BLE `host.devices.bindDriver` create the same
runtime `PluginGrinder`. Every connection receives a fresh session context and
must publish a valid initial snapshot before it is ready. Snapshots require
`state` (`idle`, `grinding`, `error`, or `unknown`); optional string `setting`
requires `grindSetting`, and optional nonnegative integer `rpm` requires
`rpmControl`; these existing v1 fields retain their compatibility semantics and
are not redefined as observations. Optional string `observedSetting` requires a
`setting` observation declaration; optional nonnegative integer `observedRpm`
requires an `rpm` observation declaration, independently of command support.
For example, `context.publish({state: "idle", observedSetting: "espresso/A",
observedRpm: 900})` reports read-only values. Explicit nulls and invalid types
are rejected. Each snapshot is self-contained: omitted observed fields mean
currently unavailable, never zero or reuse of a previous value. Drivers decide
freshness during an active session; Decaid rejects disconnected, retired,
superseded and stale-session callbacks before they can become current state.
No `stale` operational state is added. Unknown fields, plugin timestamps, and stale-session publications
are rejected. Decaid supplies the timestamp. `context.publish(...)` accepts
only typed snapshots; controls and surfaces are never snapshot fields. The same
connection context provides `context.publishInfo({controls, surfaces})` for
session-only info, with the same generation, registration, session fencing and
64 KiB payload bound. Info publication does not satisfy initial snapshot readiness.
A supplied
control descriptor replaces that entire session override; `null` clears that
control back to its fixed declaration, and `controls: null` clears all overrides.
Omitted keys preserve existing overrides. `surfaces: ["settings"]` selects a
subset of manifest-declared IDs; `[]` hides all, `null` restores all, and
omission preserves selection. Invalid metadata is rejected with
`invalid_argument` without changing accepted state or disconnecting the device.
BLE notification callbacks may propagate an invalid `publishInfo` rejection
without retiring a healthy connection. Snapshot/protocol failures retain their
existing failure semantics regardless of earlier info publication.
Session metadata clears on reconnect, disconnect, unload, replacement and
dispose. The host validates effective settings/RPM before sending the original
command unchanged. No metadata enters snapshots, inventory, persisted Grinder
records or a new WebSocket.

Network and BLE grinders use a default 10-second invocation budget for protocol
initialization and commands. Initialization includes the connect handler and
first valid snapshot. Grinder timing does not change scale invocation budgets.

Handlers are always `connect` and `disconnect`. `startStop` additionally
requires `start` and `stop`; `grindSetting` requires `setGrindSetting(setting)`;
`rpmControl` requires `setRpm(rpm)`. BLE grinders also require `bleEvent`.
Unsupported controls fail with `unsupported_operation` before a plugin handler
is invoked. Runtime control uses the singular `/api/v1/grinder/*` API and the
generic device connect/disconnect routes.

## Network Transports (`host.transport`)

`host.transport` exposes permission-gated outbound network transports: WebSocket
(`ws://` / `wss://`), raw TCP and raw TLS. Decaid owns connection lifecycle,
permission enforcement, resource bounds and native cleanup; plugins and bundled
JavaScript libraries implement higher-level protocols such as MQTT on top of
these primitives.

Each transport requires its own manifest permission:

| `kind` | Permission | Notes |
|--------|------------|-------|
| `websocket` | `network.websocket` | `ws://` and `wss://`; `wss://` uses normal platform certificate validation and does **not** require `network.tls` |
| `tcp` | `network.tcp` | raw byte stream |
| `tls` | `network.tls` | raw byte stream over TLS using the platform trust store only |

Permission failure rejects the `open()` call with a `PluginPermissionError`
before any DNS lookup or connection attempt. No unrestricted global `WebSocket`
or socket object exists in the JavaScript runtime; all network access goes
through `host.transport`.

### `host.transport.open(options)`

Resolves once the connection is established, with `{ handle, protocol }`. The
`handle` is an opaque string owned by the plugin id + generation that opened it.
`protocol` is present for WebSocket only, when a subprotocol was negotiated.

```js
const opened = await host.transport.open({
  kind: "websocket",
  url: "wss://broker.example/mqtt",
  protocols: ["mqtt"]          // optional WebSocket subprotocols
});
const handle = opened.handle;

const { handle: tcpHandle } = await host.transport.open({
  kind: "tcp",
  host: "192.168.1.10",
  port: 1883
});

const { handle: tlsHandle } = await host.transport.open({
  kind: "tls",
  host: "broker.example",
  port: 8883
});
```

WebSocket options: `kind: "websocket"`, `url` (required, `ws://` or `wss://`),
`protocols` (optional array of subprotocol strings). Arbitrary custom WebSocket
headers are not supported. The handshake does not follow redirects: a `3xx`
answer rejects `open()`, as a browser WebSocket fails.

TCP/TLS options: `kind: "tcp"`/`"tls"`, `host` (required hostname/IP),
`port` (required integer 1..65535). Custom CA material and client
certificates are out of scope; TLS uses the platform trust store only.

Connection failures before establishment reject the `open()` Promise.

### `host.transport.onEvent(handle, callback)`

Registers the single event listener for a handle. Calling it again replaces the
previous listener. Events that arrive after `open()` resolves but before a
listener is registered are retained in the bounded inbound queue and delivered
in order once the listener is registered.

Data events:

```js
// WebSocket text frame
{ type: "data", dataType: "text", data: "plain text payload" }

// WebSocket binary frame, TCP bytes or TLS bytes (base64)
{ type: "data", dataType: "binary", data: "<base64>" }
```

TCP and TLS are byte streams and only emit `dataType: "binary"`. Text encoding,
line framing and request/response semantics belong to plugin/library adapters.

Error events (failures after the connection opened):

```js
{ type: "error", code: "transport_error", message: "human-readable description" }
```

Resource-limit failures use `code: "transport_resource_limit"`. A terminal
transport error is followed by deterministic cleanup; a close event may follow.

Close events:

```js
{ type: "close", code: 1000, reason: "..." }  // code/reason omitted when unavailable
```

Successful `open()` resolution is the connection-open notification; there is no
separate `open` event.

### `host.transport.send(handle, payload)`

Returns a Promise. WebSocket text send:

```js
await host.transport.send(handle, { type: "text", data: "hello" });
```

WebSocket binary, TCP and TLS send:

```js
await host.transport.send(handle, { type: "binary", data: "<base64>" });
```

For TCP/TLS, `type: "text"` is invalid; adapters must encode text to bytes
themselves. Binary data crosses the JS/Dart bridge as base64; WebSocket text
frames remain plain strings and are never base64 encoded.

The Promise resolves once the complete payload is accepted into the native
transport's bounded outbound write path. It does **not** mean the remote peer
received the payload. A send is atomic with respect to the queue limit: if
accepting the whole payload would exceed the outbound limit, the complete send
rejects with `error.code === "transport_resource_limit"`; nothing is partially
enqueued or silently dropped.

### `host.transport.close(handle)`

Returns a Promise that resolves after the native transport is closed and the
handle has been released. Already-accepted outbound frames are written before
the connection is closed; new sends after `close()` reject. Closing an
already-closed or stale handle may reject with a normal transport error; it
never affects another plugin or another generation of the same plugin.

### Resource bounds

- Maximum **8 live transports per plugin generation** (connecting, open and
  closing all count; a transport closed by the peer before `onEvent()` was
  registered also counts until its queued events are delivered). Opening one
  more rejects with `transport_resource_limit`.
- Maximum **1 MiB pending outbound data per transport**. A send that would
  exceed this rejects atomically with `transport_resource_limit`.
- Maximum **1 MiB queued inbound data per transport** waiting for JS delivery.
  Exceeding it closes that transport with a `transport_resource_limit` error;
  data is never silently discarded to stay under the bound.

### Lifecycle and ownership

Every handle is owned by the plugin id + plugin generation that opened it: a
handle cannot be used by another plugin, and cannot be reused by a newer
generation after a plugin reload. Stale native events from retired generations
are dropped. Plugin unload closes all transports owned by that generation even
if the plugin's `onUnload()` throws or never closes its connections, and
`PluginManager` disposal closes everything remaining. Localhost, LAN and
private-address destinations are allowed; there is no hostname/CIDR allow-list.

### Examples

WebSocket text echo:

```js
const opened = await host.transport.open({
  kind: "websocket",
  url: "ws://broker.example/echo"
});
host.transport.onEvent(opened.handle, (event) => {
  if (event.type === "data") {
    // event: { type: "data", dataType: "text", data: "..." }
  }
});
await host.transport.send(opened.handle, { type: "text", data: "hello" });
```

WebSocket binary echo:

```js
const opened = await host.transport.open({
  kind: "websocket",
  url: "ws://broker.example/echo"
});
host.transport.onEvent(opened.handle, (event) => {
  if (event.type === "data" && event.dataType === "binary") {
    // event.data is base64; decode it with your library of choice
  }
});
await host.transport.send(opened.handle, { type: "binary", data: btoa("bytes") });
```

TCP binary echo:

```js
const opened = await host.transport.open({
  kind: "tcp",
  host: "192.168.1.10",
  port: 1883
});
host.transport.onEvent(opened.handle, (event) => {
  if (event.type === "data") {
    // event: { type: "data", dataType: "binary", data: "<base64>" }
  }
});
await host.transport.send(opened.handle, { type: "binary", data: btoa("\x00\x01\x02") });
```

## Device Registration (`host.devices`)

A plugin with a declared sensor driver can register runtime sensor instances.
Registered sensors join Decaid's normal device inventory and sensor registry; no
plugin-specific endpoint is created. They are available through:

- `GET /api/v1/devices`
- `GET /api/v1/sensors`
- `GET /api/v1/sensors/:id`
- `POST /api/v1/sensors/:id/execute`
- `/ws/v1/sensors/:id/snapshot`

Registration and transport authorization are independent. The manifest below
allows a sensor registration and an outbound WebSocket connection:

```json
{
  "drivers": [{ "id": "humidity", "type": "sensor" }],
  "permissions": ["network.websocket"]
}
```

Register the sensor from `onLoad()`:

```js
let sensor;
let transportHandle;

async function registerSensor() {
  sensor = await host.devices.register({
    driverId: "humidity",
    instanceId: "office",
    name: "Office humidity",
    vendor: "Example",
    dataChannels: [
      { key: "relativeHumidity", type: "number", unit: "%RH" }
    ],
    commands: [
      {
        id: "sampleNow",
        name: "Sample now",
        paramsSchema: { type: "object" },
        resultsSchema: {
          type: "object",
          properties: { relativeHumidity: { type: "number" } }
        }
      }
    ]
  }, {
    async connect(transport) {
      const opened = await transport.open({
        kind: "websocket",
        url: "ws://sensor.local/readings"
      });
      transportHandle = opened.handle;
    },
    async disconnect() {
      if (transportHandle) await host.transport.close(transportHandle);
    },
    async execute(command) {
      if (command.commandId === "sampleNow") {
        return { relativeHumidity: 52.4 };
      }
      throw new Error("unknown command");
    }
  });

  await sensor.publish({ relativeHumidity: 52.4 });
}
```

Call `registerSensor()` from the plugin's `onLoad()` method.

`host.devices.register(definition, handlers)` returns a Promise for a device
handle with:

- `deviceId`: stable public identity derived from plugin id, driver id, and
  instance id; plugin generation is not part of the identity.
- `publish(snapshot)`: publishes one complete snapshot. Every declared channel
  must be present, values must match their declared JSON type, and undeclared
  channels are rejected.
- `reportDisconnected()`: marks the sensor disconnected after an unexpected
  transport or protocol failure.
- `unregister()`: removes the sensor from the device inventory.

All three handlers are required. Decaid calls `connect(transport)` when the
sensor joins the sensor registry. The invocation-bound `transport` has the same
methods as `host.transport`; connections opened through it belong to that
connect attempt across Promise continuations. Resolving means the driver is
ready to serve commands, not merely that its transport opened. `disconnect()`
performs normal driver cleanup
and is run before a device is removed: on explicit `unregister()` and on plugin
unload, so the driver can release its transport or other resources. A failing or
timed-out `disconnect()` still removes the device and rejects in-flight
commands; the failure is surfaced to the caller.
`execute({ commandId, params })` handles a declared command and returns an
object. Handler failures propagate through the existing sensor command API.
Calls time out after 10 seconds.

### Sensor snapshot values

SensorBasket snapshots preserve all declared channel keys and represent invalid
channel readings as `null`; valid numbers are unchanged.

Definitions, snapshots, command parameters and command results are limited to
64 KiB of JSON. A plugin generation can register at most 8 devices. Registration
is not remembered across app restarts. On plugin unload, Decaid runs each
device's `disconnect()` handler, removes every device, and rejects in-flight
commands owned by the retiring generation, even if `onUnload()` fails. Late
publications and command results from older generations are ignored. BLE-backed
drivers use the separate binding contract below.

### BLE Driver Binding (`host.devices.bindDriver`)

Declare a BLE matcher and `transport.ble` permission, then bind its factory from
`onLoad()`. Binding does not open a connection or register a synthetic device.
The existing scanner selects physical candidates before invoking the factory.
A driver never receives a machine: an advertisement the native matcher
recognises as a DE1, Bengle or nRF5x name/alias, or that advertises `a000`,
always goes to the native driver, whatever the plugin's matcher says, so no
plugin gets GATT access to the machine. Shared `ffff` is not machine
identification, but an advertisement carrying it is plugin-eligible only when
the plugin's matcher declares a matching name predicate; a service-only `ffff`
matcher does not grant access.

```json
{
  "permissions": ["transport.ble"],
  "drivers": [{
    "id": "humidity",
    "type": "sensor",
    "ble": {"match": {"serviceUuids": ["180f"]}}
  }]
}
```

`await host.devices.bindDriver('humidity', {create(device) { ... }})` binds one
factory per plugin generation. `create` must synchronously return `connect`,
`disconnect`, and `execute` handlers plus Sensor `vendor`, `dataChannels`, and
`commands` metadata using the schema above. Async factories are rejected: all
hardware initialization belongs in `connect(context)`. The frozen factory input
contains `id`, `name`, and `advertisement` (`name`, `nameComplete`, `serviceUuids`,
`servicesComplete`). It has no publication or GATT authority.

The public ID is `plugin:<pluginId>:<driverId>:<normalizedPhysicalId>`, stable
across reloads and reconnects. Sensor inventory, commands, and snapshots use the
existing REST/WebSocket paths. Each connection receives a fresh context:

- `context.publish(snapshot)` and `context.reportDisconnected()` belong only to
  that connection. Retaining a context cannot authorize a replacement session.
- `context.gatt.discoverServices()` returns normalized 128-bit service UUIDs.
- `read(service, characteristic)` returns base64 bytes.
- `writeWithResponse(service, characteristic, base64)` and
  `writeWithoutResponse(service, characteristic, base64)` select acknowledgement
  explicitly. Unsupported acknowledged writes are not silently downgraded.
- `subscribe(service, characteristic, callback)` returns an object with an async
  `unsubscribe()`. The callback receives base64 bytes and may run before subscribe
  resolves. Replacing the same tuple resets native notifications; the old logical
  unsubscribe cannot remove the replacement.
- `onDisconnect(callback)` installs one terminal listener for the session.

These GATT methods are on `context.gatt`. UUID input accepts Bluetooth aliases
but native calls always use 128-bit UUIDs. The host establishes the physical BLE
session before `connect` runs. That acquisition and its platform recovery follow
the transport's own policy and are not bounded by the plugin invocation timeout;
the `connect` handler, and the readiness that resolves it, still are. Before
granting GATT authority, the host discovers services on the connected peer and
rejects normalized `a000`, malformed, empty, GAP/GATT-only, failed or timed-out
inventories. A rejected attempt never runs the plugin's `connect` or cleanup
handlers and releases its physical claim only after confirmed teardown.
`context.gatt.discoverServices()` returns that verified per-session inventory
instead of running another native discovery. Reads, writes, subscriptions and
cleanup independently refuse normalized `a000` before reaching the transport,
and native machine access is unchanged. Resolving `connect` declares protocol
readiness. The plugin owns that readiness: a plugin that creates a first-packet
readiness promise must attach its own rejection handler when it creates it,
because startup can fail before the promise is awaited and a later link loss or
silence watchdog would otherwise reject an unobserved promise. The Bookoo
reference plugin shows that pattern. `disconnect({gatt})` receives separate,
bounded cleanup authority for
discover/read/write only. Link loss or adapter revocation skips protocol cleanup.
After retirement, normal GATT calls and publications fail even if a JavaScript
Promise never settles. Physical ownership remains reserved until native teardown
is confirmed; a cleanup deadline alone cannot authorize another connection.

Limits per session are 16 pending GATT operations, 8 subscriptions, 256 queued
notification events / 64 KiB, and 16 KiB per read or write. Notification overflow
retires the session rather than dropping protocol data silently. Production permits
up to 4 active physical bindings per plugin generation. Definitions and Sensor payloads
retain the 64 KiB JSON limit. Bridge failures carry `code`, including
`stale_session`, `permission_denied`, `resource_limit`, `attribute_unavailable`,
`link_lost`, and `timeout`; other native BLE codes are preserved.

Each `create` call must return independent state for one physical device,
including timers, subscriptions, pending reads, and command state. Asynchronous
callbacks retain that connection's context; they must not switch to a replacement
session's context when an old operation completes. Retiring one binding cancels
only its own timers and subscriptions. Plugin unload retires all bindings owned
by that generation without affecting other plugins.

Test zero, one, and four active BLE bindings under the production quota, then
rejection of a fifth without disturbing the four live bindings. A fixture that
expects the second binding to fail must explicitly use
`PluginBleRegistry(activeBindingLimit: 1)`. Also verify independent physical
identities and state, disconnect/reconnect, stale callbacks and command results,
permission revocation, sibling-binding isolation, and whole-plugin unload.
Deterministic fake GATT tests establish host and protocol behavior; report real
hardware validation separately.

BLE Scale bindings reuse the Scale adapter and declared capability checks. The
opt-in Felicita Arc and Bookoo examples exercise BLE Scale bindings with fake GATT.
Felicita hardware verification covers live notifications, weight, tare, timer
commands, confirmed disconnect, reconnect/reselection, and observed cadence.
Bookoo hardware is optional follow-up work; its device-specific silence threshold
remains provisional.

## Serving HTTP Endpoints

An `api` entry with `"type": "http"` exposes the plugin at
`/api/v1/plugins/:id/:endpoint`. Decaid dispatches the request to the plugin's
`__httpRequestHandler`, which returns a response or a promise for one.

```json
"api": [
  { "id": "edit-shot", "type": "http", "data": {} }
]
```

```javascript
__httpRequestHandler: function (request) {
  const shotId = request.query.shotId;
  return {
    status: 200,
    headers: { "Content-Type": "text/html" },
    body: renderPage(shotId)
  };
}
```

A `handleHttpRequest` method on the object `createPlugin` returns works the
same way — the loader aliases it to `__httpRequestHandler` at load.

The `request` object:

| Field | Type | Contents |
|-------|------|----------|
| `requestId` | string | Correlation id for this dispatch |
| `endpoint` | string | The endpoint `id` from the manifest |
| `method` | string | `GET`, `POST`, and so on |
| `headers` | object | Request headers |
| `body` | any | Parsed JSON request body, `null` when the body is empty |
| `query` | object | Query parameters, percent-decoded |

Change state only on `POST` (or `PUT`/`DELETE`), never on `GET`. Over plain
HTTP a page on another site can send a `GET` to the device with no browser
headers at all (any link or `<img>` on an HTTPS site, or one with
`referrerpolicy="no-referrer"`), which Decaid
cannot tell from a non-browser client, so a `GET` that uploads, saves or
connects something can be triggered blind. A browser always sends `Origin` on a
`POST`, and Decaid refuses foreign origins. Check `request.method` and answer
`405` to a `GET` on an endpoint that writes.

Plugin-defined endpoints need no token, and Decaid does not authenticate them.
When a request carries an `Authorization: Bearer` token that Decaid itself
recognises (an account-proxy or `extensions:manage` token), Decaid removes that
header before the request reaches the plugin, so `request.headers` never holds
it. Any other `Authorization` value is passed through unchanged, so a plugin that
checks its own credentials on its endpoints keeps working.

`query` carries every parameter of the request URL and is always present — an
empty object when the URL has none, so `request.query.name` is safe to read
without guarding. A caller can therefore name the record a page should open on:

```
GET /api/v1/plugins/my.reaplugin/edit-shot?shotId=<id>&return=/skin/history
```

`shotId` is a lookup key. `return` is a navigation target and carries its own
rules — see [The `return` parameter](#the-return-parameter) below. It is a
**skin-local path**, never a host and never an absolute URL.

### Reading parameters in a served page

Pages a plugin serves run in the browser on Decaid's API origin, so a page can
read the same URL client-side instead:

```javascript
const shotId = new URLSearchParams(location.search).get("shotId");
```

Prefer this for a page that fetches its data over the REST API; it keeps the
value out of the generated HTML.

Skins are served from a different browser origin than plugin pages, so a skin
cannot write a plugin page's `sessionStorage` or `localStorage`. A query
parameter on a top-level navigation is how a skin hands a plugin page its
subject; accept a `return` parameter for the way back.

Treat every parameter as untrusted input: never interpolate it into generated
HTML unescaped, and fall back to the page's normal empty state when the value
names nothing. Most parameters are then used as a lookup key against the REST
API. **`return` is the exception, and it needs its own rule**, because it is a
navigation target rather than a lookup key.

### Plugin surfaces

A plugin can declare plugin-level pages in a top-level `surfaces` array. They
are not tied to a device, so a setup page works before any device exists:

```json
"surfaces": [
  { "id": "setup", "role": "setup", "endpoint": "setup", "label": "Set up E64" },
  { "id": "diagnostics", "role": "diagnostics", "endpoint": "diagnostics" }
]
```

- `role` is `setup`, `settings` or `diagnostics`; at most one `setup` and one
  `settings` surface, at most 8 surfaces, unique `id`s.
- Each entry has exactly the keys `id`, `role`, `endpoint` and optional
  `label`, validated like driver surfaces: a safe `id`, a safe non-reserved
  `endpoint` naming a declared HTTP endpoint of the same plugin, and the `api`
  permission. Surface ids must be valid UTF-16 without unpaired surrogates so
  they round-trip through the `surface` query parameter. An invalid declaration
  makes the manifest invalid.
- The host builds the URL: `/api/v1/plugins/<id>/<endpoint>?ui=1&surface=<id>`.
  Plugins cannot supply URLs, hosts or routes.
- The manifest declaration shape is `PluginSurfaceDeclaration`:
  `{id, role, endpoint, label?}`. The OpenAPI `PluginManifest.surfaces`
  response shape is `PluginSurfaceLink`: `{id, role, label?, href}`, where
  `href` replaces `endpoint` with the host-built URL. OpenAPI documents both
  separately so manifest declarations are never confused with host output.
- `GET /api/v1/plugins` lists them per plugin as `surfaces: [{id, role,
  label?, href}]`. The native Plugins screen shows **Set up**, **Settings** and
  **Diagnostics** buttons on a loaded plugin's card and opens them in the
  [native surface sheet](#native-surface-sheet). When a plugin declares several
  surfaces with the same role, each button also shows the declared label (or
  the surface id when it has no label). The generated settings form stays in
  the card's menu.
- Driver surfaces keep the roles `settings` and `diagnostics` only. Do not put
  `setup` in a driver surface: hosts reject the whole manifest.

Hosts without this contract ignore the unknown top-level key, so the plugin
still loads there; such a plugin should keep its pages reachable another way
(for example a `ui` endpoint).

#### Reporting "needs setup"

A plugin reports that it needs setup with an ordinary notice whose action
opens its `setup` surface, and clears the state by dismissing that notice. No
extra API or permission is involved beyond `notifications`:

```javascript
host.notify({
  id: "setup",
  message: "Enter your grinder's address and Owner password.",
  action: { id: "setup", label: "Set up", type: "openPluginSurface", surfaceId: "setup" }
});
// after a successful configuration:
host.dismissNotification("setup");
```

While such a notice is current, `GET /api/v1/plugins` reports
`needsSetup: true` and `setupReason` (the notice message) for the plugin, and
the native Plugins card shows a **Needs setup** badge with the reason. The
state follows the notice: it survives a restart with the retained notice and
disappears when the plugin dismisses it, is unloaded, disabled or removed.
`needsSetup` is always present (`false` otherwise) on hosts that support it;
its absence means an older host. On hosts that reject the action, the plugin
falls back to a plain notice (see `host.notify`) and no badge is shown. A
plugin should load in this state rather than throw from `onLoad` on an
incomplete configuration, because a plugin that fails to load serves no pages.

### Native surface sheet

Native Decaid opens plugin surfaces in a themed bottom sheet
that hosts a WebView instead of a full-screen browser tab. The sheet draws its
own title, a close button and an **Open in browser** button, and adds these
query parameters to the surface URL:

| Parameter | Value |
|---|---|
| `embed` | `1`: the page is embedded; do not draw an own header or back button. |
| `theme` | `light` or `dark`, from the app's current theme. |
| `lang` | The app locale as a BCP 47 tag, for example `en-US`. |

Pages ignore parameters they do not know, so a page written for stock hosts
keeps working. A page can close the sheet itself, for example after a
successful save:

```javascript
window.flutter_inappwebview?.callHandler("pluginSurface", { type: "close" });
```

Only `{type: "close"}` is understood and only the current sheet route closes,
so repeated or delayed messages cannot pop the underlying page; a retained
Close callback becomes a no-op once the sheet is disposed. The WebView stays on
the surface origin: same-origin main-frame and subframe navigation is loaded,
while cross-origin subframes and non-`http`/`https` schemes (`file:`, `content:`,
`javascript:`, custom schemes) are blocked. Cross-origin main-frame `http` and
`https` navigation opens in the external browser instead of inside the sheet;
cross-origin main-frame form POSTs are blocked by the host CSP below because
Android skips the navigation callback for them. On Android the pinned
`flutter_inappwebview` integration intercepts requests to reject every
non-surface-origin target and restricts the JavaScript bridge, handlers and
internal scripts to the surface origin and main frame. File and content access
are disabled. On Linux, where the WebView is a no-op, and for **Open in
browser**, the page opens in the platform browser with `theme` and `lang` but
without `embed`.

Plugins that declare surfaces (plugin-level or driver surfaces) receive a
host-enforced `Content-Security-Policy` on every executable document they serve
(`text/html`, `application/xhtml+xml`, `image/svg+xml`, XML variants, responses
without a usable `Content-Type` or with sniffable types such as
`unknown/unknown`, `application/unknown`, `*/*`, or malformed content types
such as `invalid`, and embedded surface
requests), including same-origin navigation that drops the
`embed` query and pages opened via **Open in browser**. Every request from the
native surface sheet carries an explicit `User-Agent` composed from the
platform default User-Agent plus a dedicated `DecaidPluginSurface/1` token (with
a fallback base User-Agent where the platform cannot report a default), so
executable documents from any plugin reached inside the sheet—including
same-origin navigation or iframes to another plugin that declares no
surfaces—also receive the host policy; requests from ordinary browsers are
unaffected. The policy is
`default-src 'self'`; inline scripts and styles are allowed
(`'unsafe-inline'`), and images/fonts/media allow `'self'` plus `data:`/`blob:`
where needed, while `connect-src`, `frame-src`, `form-action` and `base-uri`
stay same-origin, and `object-src` and `worker-src` are `'none'` (workers do
not inherit the creator document's CSP, so they are disabled). A plugin's own
`Content-Security-Policy` header is preserved and intersected with this host
policy, so plugins can tighten but not loosen it. External CDN scripts, styles,
fonts, images, frames, forms and `fetch` targets are blocked, as are `eval` and
`new Function`. Plugins that declare no surfaces keep ordinary browser pages
unchanged (unless loaded inside the sheet or an explicit embedded surface
request applies the policy).

### The `return` parameter

`return` cannot be assigned to `location` as it arrives, for two reasons.

A plugin page runs on the **API origin**, and the skin runs on its **own**
origin, so a bare path like `/skin/history` resolves against the API origin and
lands nowhere. And accepting an absolute URL instead would be an open redirect:
a link could send the page to any host it liked.

So constrain the value, rebuild the origin from what the page already knows,
and check the result before you use it:

1. **Require a skin-local path.** It must start with a single `/`. Reject `//`,
   which is protocol-relative and means another host, and reject anything
   carrying a scheme. Treat this as a first filter, not as the guarantee.
2. **Rebuild the skin origin from the page's own host.** Keep the host the
   browser actually used and replace only the port, with the live `port` from
   `GET /api/v1/webui/server/status`. Do not build the origin from that
   response's `ip`: on Android it is the server's bind address, `0.0.0.0`,
   which is not an origin a browser can navigate to. The fixed `localhost:3000`
   entry point redirects the same way, preserving the request host and changing
   only the port.
3. **Parse the target, then check its origin.** `new URL(path, skinOrigin)` is
   not enough on its own. The URL parser treats `\` as `/` in an `http` URL and
   strips tab and newline characters before it parses, so a value such as
   `/\example.invalid` passes step 1 and still resolves to another host.
   Require `target.origin === skinOrigin.origin` before you return it.

```javascript
async function skinReturnUrl(raw) {
  // First filter: a single leading slash, and no scheme.
  if (!raw || !raw.startsWith("/") || raw.startsWith("//")) return null;

  const res = await fetch("/api/v1/webui/server/status");
  const { serving, port } = await res.json();
  if (!serving || !Number.isInteger(port)) return null;

  // Same host the browser used; only the port differs.
  const skinOrigin = new URL(location.href);
  skinOrigin.port = String(port);

  const target = new URL(raw, skinOrigin);
  return target.origin === skinOrigin.origin ? target.href : null;
}

const back = await skinReturnUrl(
  new URLSearchParams(location.search).get("return"),
);
// `back` is null when the skin is not being served, or when the target did not
// resolve onto the skin origin. Show the page's own way out instead.
```

**The skin origin is not fixed, so read it every time.** Decaid assigns the
skin server a port and reports it here; a page that remembers one from an
earlier visit can send the user to a port nothing is listening on.

## Plugin Lifecycle

1. **Initialization**: Plugin directory is copied to app storage
2. **Loading**: a fresh JavaScript realm is created for the plugin, then
   `createPlugin()` is called, then `onLoad(settings)`
3. **Running**: Plugin receives events via `onEvent()` and can emit events
4. **Unloading**: `onUnload()` is called for cleanup, then the plugin's realm is
   disposed with every timer and pending request it still held. If a device
   handler timed out while its connection was still being opened, the realm is
   kept until that handler settles; until then it can only report that result.
5. **Removal**: Plugin files are deleted from storage

A reload is an unload followed by a load, so it always starts from a fresh
realm: globals a plugin set in a previous generation are gone. Keep state that
must survive a reload in `host.storage` or plugin settings.

### Plugin isolation

Decaid gives every loaded plugin its own JavaScript engine instance (QuickJS on
Android, Linux and Windows, JavaScriptCore on macOS and iOS). Nothing is shared
between two plugins' realms: not the global object, not the built-ins
(`Object`, `JSON`, `btoa`, typed arrays, ...), not the host bridge, and not the
bookkeeping for timers, `fetch`, `host.transport`, `host.devices`,
`host.decentProxy` or `host.localApi`. Messages from a realm are attributed by
the host to the plugin that owns the realm, so a plugin can only act with its
own manifest permissions, whatever identifiers or tokens it puts in a message.

The same attribution keeps a plugin from managing another plugin through
Decaid's REST API: its `fetch` cannot write another plugin's settings, source,
enabled state or pending update, install or update plugins, remove one,
rewrite or approve an update of its own code to gain permissions, or install,
pick or serve a skin that would do any of that for it, and `host.transport`
cannot reach the API port (see [HTTP Requests](#http-requests)). Only
`host.localApi` with `manage.extensions` manages plugins and skins. Pages a
plugin serves are not covered: when the user opens one in a browser, its
requests are browser requests, and in compatibility mode a browser request can
manage any plugin without a credential, as before. Turn extension management
protection ON to require a token for them.

Realms do not separate `host.storage`. Its values live in one store that the
REST API exposes at `/api/v1/store/<pluginId>/<key>`. With extension management
protection ON those routes need an extension-management token for a plugin's
namespace. In compatibility mode they are open to any client, as before, but
not to another plugin's `fetch` (`plugin_data_forbidden`). Keep
secrets in secure plugin settings, and do not let stored values decide what a
plugin does with its permissions.

Inside its realm a plugin sees the same API as before, and its built-ins
behave as in any JavaScript engine: a plugin may override, subclass or
polyfill them, which affects only its own realm. The host's own globals
(`host`, `fetch`, `sendMessage`, every `__`-prefixed host function) and
`globalThis` are pinned as non-configurable getters before the plugin body
runs, and the host shims use built-ins captured before plugin code runs, so a
plugin that breaks its own built-ins breaks only its own requests. The host
never relies on anything inside a realm to decide which plugin a request comes
from.

Each realm costs one engine instance per loaded plugin; see
`doc/AI_PLUGINS_NOTES.md` for measured figures.

### Load watchdog

Decaid records consecutive load failures for each plugin. After three failures, auto-load is disabled so the plugin no longer runs on subsequent launches. A plugin whose load was interrupted by an app exit is disabled on the next launch immediately, which also covers JavaScript evaluation that blocks before Dart's one-second timeout can fire.

Disabled plugins remain installed and can be re-enabled from plugin settings or `POST /api/v1/plugins/:id/enable`. Re-enabling clears the failure count and gives the plugin a fresh attempt; a successful load also clears it.

## Example: Temperature Monitoring Plugin

```javascript
function createPlugin(host) {
  "use strict";

  let temperatureHistory = [];

  function log(msg) {
    host.log(`[temp-monitor] ${msg}`);
  }

  return {
    id: "com.example.tempmonitor",
    version: "1.0.0",

    onLoad(settings) {
      log("Temperature monitor loaded");
      // Load previous state from storage
      host.storage({
        type: "read",
        key: "history",
        namespace: "com.example.tempmonitor"
      });
    },

    onUnload() {
      log("Saving temperature history");
      host.storage({
        type: "write",
        key: "history",
        namespace: "com.example.tempmonitor",
        data: temperatureHistory
      });
    },

    onEvent(event) {
      if (event.name === "stateUpdate") {
        const temp = event.payload.groupTemperature;
        temperatureHistory.push({
          timestamp: Date.now(),
          temperature: temp
        });

        // Keep only last 100 readings
        if (temperatureHistory.length > 100) {
          temperatureHistory.shift();
        }

        // Emit if temperature exceeds threshold
        if (temp > 95) {
          host.emit("highTemperature", {
            temperature: temp,
            timestamp: Date.now()
          });
        }
      } else if (event.name === "storageRead") {
        if (event.payload.key === "history") {
          temperatureHistory = event.payload.value || [];
        }
      }
    }
  };
}
```

## Best Practices

1. **Error Handling**: Always wrap async operations in try-catch
2. **Resource Cleanup**: Clear timeouts/intervals in `onUnload()`
3. **Storage**: Use the plugin's ID as namespace for storage isolation
4. **Logging**: Use descriptive log messages with plugin identifier prefix
5. **Settings Validation**: Validate user settings in `onLoad()`
6. **State Management**: Keep plugin state in memory; persist to storage only what's necessary

## Development Workflow

1. Create a directory with your plugin ID (e.g., `myplugin.reaplugin/`)
2. Add `manifest.json` and `plugin.js` files
3. Test locally by placing in the app's plugin directory
4. Use `host.log()` for debugging
5. Package as a `.reaplugin` directory (or zip file) for distribution

## Machine Data Structure

When receiving `stateUpdate` events, the payload contains:

```javascript
{
  groupTemperature: 93.5,        // Current group head temperature (°C)
  targetGroupTemperature: 94.0,  // Target temperature (°C)
  mixTemperature: 92.8,          // Mix temperature (°C)
  targetMixTemperature: 93.5,    // Target mix temperature (°C)
  pressure: 9.2,                 // Current pressure (bar)
  targetPressure: 9.0,           // Target pressure (bar)
  flow: 2.1,                     // Current flow rate (ml/s)
  targetFlow: 2.0,               // Target flow rate (ml/s)
  state: {                       // Machine state
    substate: "preinfusion"      // Current substate
  },
  // Scale data if available
  scale: {
    weight: 18.5,                // Current weight (g)
    weightFlow: 1.8              // Weight-based flow rate (g/s)
  }
}
```

For optional Bengle fields, see the [Bengle device notes](device-notes/bengle.md#piston-purge-and-recovery).

On classic DE1 machines, `mixTemperature` is not a reliable measurement of
dispensed hot-water outlet temperature while `state.state` is `hotWater`.
`targetMixTemperature` remains the requested target, not a measured outlet
temperature.

## Troubleshooting

### Common Issues

1. **Plugin not loading**: Check manifest `id` matches plugin directory name
2. **Storage not working**: Ensure `pluginStorage` permission is in manifest
3. **HTTP requests failing**: Verify network connectivity and CORS headers
4. **Events not received**: Check event names match exactly (case-sensitive)

### Debugging

- Use `host.log()` extensively during development
- Check Flutter app logs for JavaScript errors
- Test with simple plugins first, then add complexity
- When iterating, it helps to debug on a platform that can access Decaid
documents. This way, you can edit plugin source directly and simply reload
it in Decaid UI.

## API Reference

### Available in JavaScript Runtime

- **Global Functions**: `fetch()`, `btoa()`, `atob()`, `setTimeout()`, `clearTimeout()`
- **Objects**: `Promise`, `JSON`, `Math`, `Date`, `Array`, `Object`
- **Constants**: `undefined`, `null`, `Infinity`, `NaN`
- **Host API**: `host.log()`, `host.emit()`, `host.storage()`, `host.decentProxy()`, `host.localApi()`, `host.transport`, `host.devices`

### Not Available

- `XMLHttpRequest`, `FormData`, `Blob`, `FileReader`
- `localStorage`, `sessionStorage`, `indexedDB`
- DOM APIs (`document`, `window`, etc.)
- Node.js modules (`require`, `module`, `process`)

## Security Considerations

- Plugins run in a sandboxed JavaScript environment
- HTTP requests are proxied through Flutter (respects system proxy settings)
- Outbound WebSocket/TCP/TLS connections go through `host.transport`, which
  requires the matching `network.websocket` / `network.tcp` / `network.tls`
  permission, enforces per-plugin connection and byte limits, and closes all
  connections on plugin unload or app shutdown. There is no unrestricted
  global `WebSocket` or socket API in the plugin runtime.
- TLS uses the platform trust store only; custom CA material and client
  certificates are not supported
- Storage is kept per plugin, but it is not private: the key-value store routes
  (`/api/v1/store/<namespace>/<key>`), which need no token, read and write the
  same data when the namespace is the plugin id, and backup import and sync
  restore it. Another plugin's `fetch` cannot reach it, or export, import or
  sync a backup. A plugin holding `manage.extensions` must not take instructions,
  server addresses or credentials from `host.storage`; keep them in plugin
  settings, whose POST route is gated and whose secure values are never returned
- No filesystem access beyond the plugin's own directory
- Secure settings are bound to the code and source they were entered for. No
  install, source write or update hands them to different code, or adds a
  permission or device driver, without a decision from the user on the Plugins
  screen or from an `extensions:manage` credential; see
  [Replacing an installed plugin](#replacing-an-installed-plugin). What this
  does not cover in compatibility mode (protection OFF): a client on the LAN
  can still replace the code of a plugin that holds no secrets, or remove a
  plugin, which deletes its secrets, and install other code under its id. If
  the user then enters the credentials again, they go to the replaced code. Check where a plugin came
  from before configuring it again; turning on
  **Settings → Security → "Require authorization for extension management"**
  closes this, because every replacement then needs a token
- The review compares permissions and device drivers only. Other things a
  manifest declares, such as new `api` endpoints and plugin surfaces, are not
  reviewed: they act within the permissions the plugin already holds. Nor are
  changes to a grinder driver's `controls` or a scale driver's `capabilities`
  when the driver's id, type and BLE matcher stay the same: they act on a
  device the plugin already holds
- `fetch` and `host.transport` are not limited by destination, so they can
  reach Decaid's own API like any client on the network. They carry no
  authority: in both modes `fetch` is refused on the plugin and skin management
  routes, except the plugin's own settings, enabled state and removal, and on
  settings writes that change the skin or automatic updates, and
  `host.transport` cannot open raw `tcp` or `tls` to the API port; those own-id
  routes answer 401 while protection is ON. Only `host.localApi`, with the
  `manage.extensions` permission, carries management authority, and only for
  the plugin's current loaded generation
- Writes to the host's own `/api/v1/machine/*` routes are refused unless the
  user granted the plugin [machine control](#machine-control-grant), and
  firmware and the raw machine socket are refused for every plugin
- Each loaded plugin runs in its own JavaScript realm: a separate engine
  instance with its own global object, built-ins, host bridge, timers and
  pending requests (see [Plugin isolation](#plugin-isolation)). A plugin cannot
  read, call or replace anything in another plugin's realm, so its manifest
  permissions are the only permissions it can use
- An `Authorization` header that carries a token Decaid recognises is removed
  from a request before it reaches a plugin-defined endpoint, so a client that
  sends its token to a plugin endpoint does not hand that token to the plugin
- The rest of the REST API has no authentication yet. Run the API server only on
  networks you trust; bearer tokens travel in clear text over HTTP until the
  HTTPS listener exists

## External First-Party Plugins

DYE2 ships from [decentespresso/dye2](https://github.com/decentespresso/dye2), the Decent shot upload plugin ships from [decentespresso/shot-upload](https://github.com/decentespresso/shot-upload), the dcamp community plugin ships from [decentespresso/decaid-dcamp-plugin](https://github.com/decentespresso/decaid-dcamp-plugin), and the Auto Flow Calibration plugin ships from [decentespresso/decaid-de1-autocal-plugin](https://github.com/decentespresso/decaid-de1-autocal-plugin). Each repository publishes a `.reaplugin` directory as a release ZIP. CI and local setup run `scripts/fetch_dye2_plugin.sh`, `scripts/fetch_shot_upload_plugin.sh`, `scripts/fetch_dcamp_plugin.sh`, and `python3 scripts/fetch_auto_flow_cal_plugin.py` to download releases, verify their manifest contracts, and unpack them into `assets/plugins/`. The Auto Flow Calibration fetch is pinned to release `v2.1.1`, verifies the tracked archive SHA-256, accepts only the reviewed archive layout (`manifest.json` and `plugin.js`), manifest id/version/API version and permission set, and promotes only a fully staged copy into `assets/plugins/auto-flow-cal.reaplugin/`. It is also invoked by `./flutter_with_commit.sh` for local builds and runs. DYE2 is not pinned: `scripts/fetch_dye2_plugin.sh` resolves the latest `decentespresso/dye2` release at build time, so a DYE2 fix ships without a Decaid PR and DYE2 code is reviewed in its own repository. Release builds resolve that tag once in `release-metadata` and pass it as `DYE2_VERSION` to every platform job, including reruns of failed jobs. Outside releases, the fetch script still resolves the latest tag unless `DYE2_VERSION=vX.Y.Z` selects a specific release. The shot upload, dcamp, and Auto Flow Calibration plugins are still pinned by version and checksum; bump those in a normal PR when their repositories publish a new release.

## Distribution and Updates

A plugin can be installed from four sources:

| Source | Tracked | Updates |
|--------|---------|---------|
| GitHub release | yes | new release tag |
| GitHub branch | yes | new commit on the branch |
| Local ZIP | no | none, it is a snapshot |
| Local folder | no | none, it is a snapshot |
| Source write (`PUT /api/v1/plugins/:id/source`) | no | none, it is local code |

Every install goes through the same validation: the package must resolve to a
single plugin root holding both `manifest.json` and `plugin.js`, the manifest
must parse, and the id must be a single safe path component. A GitHub archive or
a release ZIP may wrap its content in one directory; more than one candidate
root is rejected rather than guessed.

Provenance for a tracked install is stored in a Decaid-owned
`.rea_source.json` inside the plugin directory. It is not part of your plugin
package, it is rewritten on every install, and it disappears when the plugin is
removed. Provenance always describes the installed code: a source write or a
local ZIP or folder install over a GitHub-installed plugin replaces it with a
local kind (`local_source`, `local_zip`, `local_folder`), so update checks stop
tracking the old repository and never offer its code over the local one. Any
pending update is dropped with it. Installing from GitHub again records that
repository again. When a newer bundled copy replaces source-written code at
startup, the `local_source` record is dropped so the bundled plugin is seeded
with its canonical repository again.

The Plugins page cogwheel menu provides **Refresh plugins**, **Check for
updates**, and **Install plugin**. Installation opens the source choices:
**GitHub Release**, **GitHub Branch**, **ZIP file**, and **Folder snapshot**.
While an update check runs, the cogwheel shows progress and **Check for
updates** is disabled until the check finishes, including after a failure.
Concurrent native, periodic, and REST checks share one in-flight operation.
Leaving and reopening the page preserves its busy state and refreshes the
current plugin list when that operation finishes.
Each plugin's three-dot menu contains **Load** or **Unload**, **Settings**,
**Reload**, and **Remove**.

### Packaging a release

For a GitHub release install:

- tag the release `X.Y.Z` or `vX.Y.Z`;
- the tag must equal `manifest.json`'s `version` after removing the leading `v`,
  so `v1.4.0` requires `"version": "1.4.0"`. A mismatch is rejected;
- attach exactly one `.zip` asset holding the plugin, either flat or inside one
  wrapper directory. If a release carries several `.zip` assets, the installer
  refuses to guess and the caller must name the asset.

Branch installs have no tag rule. The resolved commit is the update signal, so a
branch-backed plugin updates when the branch moves even if `version` never
changes. The branch must be a plain branch name of the repository: segments of
ASCII letters, digits, `.`, `_` and `-` separated by `/`, with no `refs/`
prefix, no empty segment, no segment starting with `.` or `-`, no `..` and no
trailing `.` or `.lock`. Anything else is refused with `400` before GitHub is
asked. The name is resolved through the repository's own branches
(`GET /repos/{owner}/{repo}/branches/{branch}`), so a pull request ref or a
commit that only a fork has cannot be installed as if the repository had
published it.

Both install routes need an `extensions:manage` bearer token while extension
management protection is ON, and need none while it is OFF (the default); see
[Authorization](#authorization).

```bash
curl -X POST http://tablet:8080/api/v1/plugins/install/github-release \
  -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"repo": "acme/my-plugin"}'

curl -X POST http://tablet:8080/api/v1/plugins/install/github-branch \
  -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"repo": "acme/my-plugin", "branch": "dev"}'
```

### Update rules

Tracked plugins are checked on the app's normal update cadence, next to WebUI
skin updates, and on demand from the Plugins settings screen or
`POST /api/v1/plugins/update`. For each plugin:

- an unchanged tag or commit only refreshes `lastChecked`;
- a changed tag or commit is downloaded and validated before anything installed
  is touched. A branch is resolved to a commit first and that commit's archive
  is what gets downloaded, so a branch that moves mid-check cannot install
  contents the recorded SHA does not describe;
- an update must carry the plugin being updated: a candidate whose manifest id
  differs from the installed plugin is rejected before anything is touched;
- downgrade protection applies to release and branch updates alike: a lower
  version is rejected, and going back requires removing the plugin first. A
  moved branch whose manifest version is unchanged still updates;
- the swap is transactional. The plugin is unloaded only once the replacement is
  ready, and a failed copy or a failed reload restores the previous files,
  manifest and running plugin;
- an update installs only over the install it was worked out from. If the
  plugin is reinstalled, source-written or removed while an update check or an
  approval is fetching the candidate, nothing is installed or recorded: the
  check reports the plugin as failed and the approval gets `409`. The
  provenance record is written with the new files, so it always describes the
  installed code;
- settings and the auto-load preference survive an update. Secure settings
  survive an update that keeps `plugin.js` unchanged, or one approved with the
  choice to keep them; see
  [Replacing an installed plugin](#replacing-an-installed-plugin). A
  running plugin is restarted on the new version; a disabled one stays disabled;
- one plugin's failure never stops the others; the failure is recorded in
  `lastError` when its metadata is writable. Diagnostic write failures are logged
  separately; the batch retains the original update failure and continues.

Native/API errors and new `lastError` values use plain-language guidance; parser
details stay in logs. **Retry** retains options and reopens current permission
review for approval downloads. Changed candidates require fresh confirmation.
Downgrades explain removal of the installed version and retain HTTP 409.
Update endpoints return HTTP 200 with per-item `results` (`updated`,
`alreadyCurrent`, `failed`, `pendingApproval`, `incompatible`) even when some or
all items fail, after processing all items and retaining successes. An
incompatible candidate is reported as `incompatible` with the required and
running Decaid versions and a plain-language message; it is never reported as
`alreadyCurrent`. HTTP 500 means the overall check could not run. Background
failures stay quiet; installed plugins remain usable offline.
Native folder installation and plugin removal also use plain-language guidance,
with filesystem and parser diagnostics kept in logs.
Invalid folder selections explicitly require a `.reaplugin` folder; denied iOS
folder access asks the user to select it again and allow access without exposing
the private path.

### Minimum Decaid version

A manifest may declare `minDecaidVersion`. Decaid checks it before it parses
version-dependent manifest features and before it changes an installation, on
every path: GitHub releases and branches, local ZIP and folder installs,
`PUT /api/v1/plugins/:id/source`, manual and automatic updates, bundled plugin
installation and replacement, startup discovery and loading. A rejected
install or source write answers with an actionable error such as:

> This plugin requires Decaid 0.9.7 or later. You are running 0.9.6.

For an update, Decaid keeps the installed version, running instance, permissions
and settings, records the candidate separately from the installed release tag or
commit, and reports `incompatible`. An unchanged incompatible candidate is not
downloaded again until its identity (asset, commit, or host version) changes;
a compatible host upgrade or changed candidate reevaluates it, and a later
compatible update installs normally. An installed release or branch still
short-circuits the check when its recorded tag or commit is the latest, even
when the release asset was re-cut or its asset metadata is absent. Pending
approval stays tied to the exact candidate artifact and its permission delta;
a changed candidate must be reviewed again. Pending reviews recorded before the
staged digest and release asset identity were stored keep their previous tag or
commit, version, permission and compatibility checks.

On an application downgrade, an incompatible installed plugin keeps its files,
settings and auto-load preference but is not loaded and its drivers are not
registered. The Plugins screen lists it as incompatible and explains why. When a
compatible Decaid version runs again, normal eligibility returns subject to the
existing permission and approval rules.

In `GET /api/v1/plugins`, an incompatible installed plugin is still listed with
its existing fields preserved, `loaded` false, no permissions or settings, and
`machineControl` false, plus an `incompatible` object carrying
`minDecaidVersion`, `hostVersion` and `message`. A working installed plugin
whose available update requires a newer Decaid version keeps its installed
version and reports `incompatibleUpdate`; a newer bundled copy that cannot
replace it yet reports `blockedBundleUpdate`. Stale update incompatibility from
another host version is omitted until the next check reevaluates it. Settings
and grant writes, enable and disable for a blocked plugin are refused with
`409` and change nothing; removing it is still allowed.

### Bundled plugins

A bundled plugin is copied out of the app at startup and stays the app-owned
floor: a newer bundled version replaces an older installed copy, an equal or
older one does not.

Bundled plugins published from a GitHub repo also take part in normal update
checks. `bundledPluginRepos` in `plugin_source.dart` maps DYE2, shot upload,
dcamp, and Auto Flow Calibration to their canonical repositories. The first update check or visit to the
Plugins screen seeds `.rea_source.json` as a `github_release` source tagged with
the installed manifest version. Existing installs from before source tracking
are seeded the same way, so they start receiving releases without a reinstall. An
installed tag that already matches the manifest version, with or without a leading
`v`, is preserved as recorded, so consecutive checks keep the unchanged-tag
short circuit. The seeder also realigns the recorded tag when a newer bundled copy
has been laid down, and clears a satisfied pending or incompatible update notice
only when that bundled copy has actually advanced. It never touches metadata that
points somewhere else, so a plugin the user pointed at a fork or branch keeps that
source.

No asset name is recorded for a bundled seed because release asset names include
the version. The installer picks the release's single `.zip`, and a release with
several zip assets asks for an explicit choice. The pinned Auto Flow Calibration
bundle ships `assets/plugins/auto-flow-cal.reaplugin/` with its calibration
`Enabled` setting defaulting to `false`; it is discovered and auto-loaded through
the same bundled-plugin lifecycle as the other external bundles. To use it, grant
**Allow machine control** in the native Plugins screen and turn on **Enable flow calibration** separately.

At startup, Decaid moves Auto Flow Calibration's previous GitHub release
record to the transferred repository. This metadata change alone does not
replace the plugin or reset machine control. If a bundled upgrade or an
official release update clears a previous grant, Decaid shows a notice
explaining how to review and re-enable it on the device. No permission is
granted automatically.

### Permission escalation

An update check, scheduled or manual, installs a candidate on its own only when
its manifest requests the same permissions as the installed version or fewer
and it would not hand the plugin's stored secure settings to new code. Anything
else is not installed. It is recorded as a `pendingUpdate` carrying the
candidate version, the added permissions and `handsOverSecureSettings`, shown in
the Plugins settings screen and in `GET /api/v1/plugins`, and installed only
after explicit approval:

```bash
curl -X POST http://tablet:8080/api/v1/plugins/my.reaplugin/update/approve \
  -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"keepSecureSettings": true}'
```

When the pending update has `handsOverSecureSettings`, the approval has to say
`"keepSecureSettings": true` or `false`; without either it gets `409` with
`"secureSettingsChoiceRequired": true` and the update keeps waiting.

Managed updates cannot reset all settings. If the installed manifest cannot be
read, repair it or use **Install plugin** in Plugins to reinstall manually.
Review the permissions and choose **Replace and clear all settings** only if
you accept losing ordinary settings and passwords. The approval endpoint
returns `409` for manual recovery and does not accept a reset request.

The scheduled check (the one that runs while automatic update checks are on)
also skips plugins installed from a GitHub branch: a branch has no release to
review, so a branch install only moves on a manual check.

A pending update can be approved by:

- the user, in the Plugins settings screen;
- a REST client sending a bearer token with the `extensions:manage` scope (see
  [Authorization](#authorization)). While protection is ON the route answers
  401 without one and 403 with a token of another scope. While it is OFF (the
  default) a client without the token can approve only an update that adds no
  permission to a plugin without stored secure settings; anything else gets
  403;
- a plugin holding `manage.extensions`, through `host.localApi`. This includes
  approving its own pending update. That is the authority the user delegated
  when granting the permission, and it is why the permission carries a warning:
  a plugin with it can raise its own permissions on the next update without
  asking. A plugin without `manage.extensions` cannot approve anything, including
  an update that would add the permission to itself.

Approval is bound to the exact candidate that was reviewed. The pending release
tag or commit is the fetch target, not "whatever is latest now", and the fetched
candidate is revalidated - same plugin id, same version, no permission beyond
the approved ones - before anything is installed. The pending record also stores
the selected release asset identity and a SHA-256 digest of the staged package
contents: sorted relative paths and exact file bytes, excluding only the root
provenance file the installer overwrites. A re-cut release or branch archive
that keeps the same tag or commit, version, permissions and published asset
metadata but changes `plugin.js` or a nested file therefore has a different
digest and is refused the same way as a moved source. Repacking the same files
in a different ZIP order keeps the same digest and is accepted. A pending update
recorded by an older Decaid version has neither the asset identity nor the
staged digest; approving it revalidates the recorded tag or commit, plugin id,
version, added permissions and compatibility. That keeps the older behaviour: an
unchanged candidate is accepted as before, and a candidate at the same version
is also accepted when it requests only a subset of the approved added
permissions, while a changed version or any permission beyond the approved ones
is refused with a 409 and recorded as a fresh pending review with the new
binding. A source that moved between detection and approval is refused with a
409, the new candidate is recorded as the pending update, and its delta has to
be approved in turn.

A pending update the app has already overtaken is cleared: when a newer bundled
copy lands at or above the pending version, the stale approval prompt goes away.
A genuinely newer pending update is kept.

Trusting a repository is not the same as trusting a new permission, so this
holds regardless of where the plugin came from.

One exception applies, and it is narrow. A bundled plugin updating from its
canonical app-owned repository may install an added permission without approval
when that permission is already declared by the copy the app ships. Both halves
are required: the update source must match the entry in `bundledPluginRepos`, and
every added permission must already be in the bundled manifest. A fork that reuses
a bundled plugin id is an ordinary third-party source, a branch source never
qualifies, and a permission the bundle does not declare always waits for approval.
If the bundled manifest cannot be read, the gate applies as usual.

Plugins that live inside this repository rather than a repository of their own,
such as `time-to-ready.reaplugin`, do not use this path at all and need no
exception. `PluginLoaderService._copyBundledPlugins()` replaces an installed
bundled copy - manifest, permissions and script - whenever the copy shipped with
the app is newer, before any update check runs. An app upgrade that adds a
permission to an in-tree bundled plugin therefore lands without an approval step
and without update provenance, and the permission-approval gate above applies only
to plugins hosted in their own repository.

### Replacing an installed plugin

Everything that puts new code or a new manifest in place of an installed plugin
goes through one review in `PluginLoaderService`: the Plugins screen installs
(GitHub release, GitHub branch, ZIP, folder), the REST installs and
`PUT /api/v1/plugins/:id/source`, update checks, and pending-update approval.
The review compares the installed plugin with the candidate:

- **Added permissions**: every permission in the candidate manifest that the
  installed one lacks, `api`, `notifications`, `network.*`, `transport.ble` and
  `manage.extensions` included. A device driver that is new, or whose type or
  BLE matcher changed, counts as an added grant too, because it gives the
  plugin access to devices it could not claim before. It is listed as
  `driver:<id>` next to the permissions and approved the same way.
- **Lookalike ids**: the plugin directory resolves case-insensitively on
  macOS, iOS and Windows, with Unicode case folding and normalization (`ſ`
  reaches `s`, the Kelvin sign reaches `K`) and, on Windows, 8.3 short names.
  An install or update only uses a directory that is listed under exactly its
  id and whose manifest, when readable, declares exactly that id; anything else
  is refused before the review (400 on REST). An id that differs from an
  installed one only in ASCII letter case is refused on every platform. The
  bundled copies at startup go through the same check.
- **Secure settings handed over**: the plugin has stored secure settings and the
  candidate's `plugin.js` differs from the installed one, or the candidate comes
  from a different source than the installed copy: another repository, another
  branch, or a release install replaced by a branch install or the reverse. A
  plugin's identity is its code and where that code came from; the same id from
  another owner is a new plugin as far as its secrets are concerned. A
  candidate with the same code whose manifest no longer declares a stored
  secret as a secure setting of the same type would delete it, so it needs the
  same choice.

A replacement that does neither installs without a question, so reloading the
same code and same-code version bumps stay frictionless, and a first install of
an id is never reviewed. Secure settings that a removed plugin left behind are
cleared before a first install of the same id loads. A plugin whose directory
is still there but whose manifest can no longer be read is not a removed one:
repair the manifest or explicitly choose **Replace and clear all settings**.
This removes ordinary settings as well as passwords. A credentialed REST client
must send `"clearAllSettings": true` when the conflict reports
`"clearAllSettingsRequired": true`. A password-only choice cannot approve this.
Without a readable manifest, every requested permission and driver grant
needs approval. The reset alone does not grant any of them.

Otherwise somebody allowed to decide has to:

| Caller | Added permissions | Secure settings |
|---|---|---|
| Plugins screen (install over a plugin, **Review** of a pending update) | listed in a dialog; **Replace** or **Approve and update** grants them | the dialog has no plain approve button: the user picks **…, keep passwords** or **…, clear passwords**, or **Cancel** |
| REST client with an `extensions:manage` credential | must be listed in `approvePermissions`, else `409` with `addedPermissions` | `"keepSecureSettings": true` keeps them, `false` clears them; without either, `409` with `"secureSettingsChoiceRequired": true` |
| REST client without a credential (compatibility mode) | `409` with `addedPermissions` and `"credentialRequired": true` | `409` with `"secureSettingsChoiceRequired": true` and `"credentialRequired": true` |
| Update check (scheduled, Plugins screen, `POST /api/v1/plugins/update`) | recorded as a `pendingUpdate` | recorded as a `pendingUpdate` with `handsOverSecureSettings` |

A request without a credential never approves anything, and neither do
`approvePermissions` or `keepSecureSettings` sent without one (`403`). Keeping
or clearing the secrets is always a choice made by whoever approves; an attempt
nobody approved neither hands them to the new code nor clears them.

The choice covers the secrets stored when the new code is swapped in, not only
the ones present when the review started. A password or token saved while the
approval was open is noticed when the approval returns, and the approver is
asked again with the keep/clear choice (the Plugins screen shows the dialog
again; a REST request without a choice gets the `409` above). The check is
repeated under the settings lock at the moment of the swap, so a save that lands
after that still refuses a replacement without a choice before anything is
cleared or installed.

Keeping hands over the secrets the new manifest still declares as secure
settings of a matching type. One it no longer declares, or whose type no longer
fits, cannot be handed over: the swap deletes it and reports that like a clear
(`"secureSettingsCleared": true` on REST). After a successful replacement the
app lists the removed setting names and REST returns them in
`clearedSettingKeys` (an empty array if none). Neither includes the values.
A replacement that would delete a
secret without an explicit keep/clear choice, for example one saved after a
review that found nothing to ask about, is refused before anything changes. A
plaintext secret stored by an older version counts like any other secret, also
when the installed manifest can no longer be read.

A replacement from another source, or a source write, also forgets the
plugin's remembered Decent account decision once it is approved and swapped
in, so the new code is asked again before it can use the account proxy.

Ordinary settings and the auto-load preference are kept either way. A refused
or cancelled replacement changes nothing: the installed code, its permissions
and its stored secrets stay as they were. A replacement that fails to load
restores the previous files, the running plugin and the secure settings
present at the swap, including any saved while the approval was open. The only
path outside the review is the app's own bundled copy, which replaces an older
installed copy at startup because it ships with the app.

What a plugin author sees: a new version can start without the passwords and
tokens the previous one was given. Treat a missing secure setting as "not set
up yet", ask for it, and do not assume an update inherits it. Releases that
keep `plugin.js` byte-for-byte unchanged (for example a manifest-only change)
keep their secure settings, as long as the manifest still declares each of
them as a secure setting of the same type.

What a user sees: an update of a plugin that holds passwords or tokens waits on
the Plugins screen with **Review**, and installing a plugin over an existing
one asks before it adds permissions or hands over stored secrets. Choosing to
clear the passwords means setting the plugin up again; nothing clears them
without that choice.

## Plugin Lifecycle Management (REST API)

Plugins can be managed via REST API. Routes marked **yes** in the Token column
change what is installed or how it runs; the rest stay open. Every **yes** route
is open in compatibility mode and needs a bearer token with the
`extensions:manage` scope only while the native **Settings → Security →
"Require authorization for extension management"** option is ON (it ships
OFF):

| Method | Path | Token | Description |
|--------|------|-------|-------------|
| GET | `/api/v1/plugins` | no | List all plugins (includes `loaded`, `autoLoad`, `source`, `pendingUpdate`, `incompatible`, `incompatibleUpdate`, `blockedBundleUpdate` fields) |
| POST | `/api/v1/plugins/:id/enable` | yes | Load plugin + enable auto-load on startup |
| POST | `/api/v1/plugins/:id/disable` | yes | Unload plugin + disable auto-load |
| PUT | `/api/v1/plugins/:id/source` | yes | Create or overwrite `manifest.json` + `plugin.js` |
| PUT | `/api/v1/plugins/:id/machine-control` | yes | Revoke machine control for the plugin (`{"granted": false}`); granting is native Settings on the device only ([details](#machine-control-grant)) |
| DELETE | `/api/v1/plugins/:id` | yes | Remove plugin (unload + delete files) |
| POST | `/api/v1/plugins/install` | yes | Not supported (501); use the GitHub endpoints below |
| POST | `/api/v1/plugins/install/github-release` | yes | Install from a GitHub release asset |
| POST | `/api/v1/plugins/install/github-branch` | yes | Install from a GitHub branch |
| POST | `/api/v1/plugins/update` | yes | Check every GitHub-backed plugin for updates |
| POST | `/api/v1/plugins/:id/update/approve` | yes | Install an update that requests new permissions |
| GET | `/api/v1/plugins/:id/settings` | no | Get plugin settings |
| POST | `/api/v1/plugins/:id/settings` | yes | Update plugin settings; reloads the plugin if it is loaded so the change applies immediately |

The skin routes that change the installed or default skin or the skin server are
gated the same way; see `doc/Skins.md`. So are `POST /api/v1/settings` when its
body contains `webUiPath`, changes `defaultSkinId` or turns `automaticUpdateCheck`
on (automatic checks install plugin updates), and the same `defaultSkinId` and
`automaticUpdateCheck` changes in a backup import or a pulling sync, which are
skipped with a warning when the request is not authorized. All of these apply
only while protection is ON.

### Authorization

While protection is ON, send the token as `Authorization: Bearer <token>`.
Decaid answers:

| Status | Body | When |
|--------|------|------|
| 401 | `{"error":"Missing or malformed bearer token"}` | No `Authorization: Bearer` header; the response also has `WWW-Authenticate: Bearer` |
| 401 | `{"error":"Invalid token"}` | The token is unknown or was revoked |
| 403 | `{"error":"Token is not scoped for extensions:manage"}` | The token is valid but has another scope, such as an account-proxy token |

Each body also carries a `remedy` string naming the fix (the token to create
under **Settings > Security > API tokens**, or protected mode in **Settings >
Security**); branch on the status and `error`, not on `remedy`.

With protection OFF, those routes ignore the header entirely, so a client that
still sends an expired or revoked token keeps working like any other legacy
client. A malformed or wrong-scope credential is not an error while OFF either.

A browser page is also refused with 403 when its `Origin` is not the device's
own, before any handler work, in both modes and whatever credential it carries:
`{"error":"This API does not accept requests from this browser origin"}`, the
same refusal every API route gives a foreign origin. The routes it covers, the ports and addresses it trusts, the preflights it
refuses and the requests without an `Origin` that are unaffected are described
in
[Browser origins](Api.md#browser-origins).
A plugin page served on the API port and a skin page served on the live skin
port are trusted; `null`, `https`, a hostname, another device's address and a
retired skin port are not. A `localhost` origin is trusted only from a request
whose socket peer is the device itself (loopback or one of its current
addresses), so a page on another machine cannot borrow the name. The refusal is
not the authorization decision: while protection is OFF an admitted request
still needs no credential, and while it is ON a trusted origin still needs the
token.

There is no tokenless loopback or update-check exception in either mode. The
`automaticUpdateCheck` setting governs only the app's scheduled checks; manual
`POST /api/v1/plugins/update` and `POST /api/v1/webui/skins/update` calls answer
without it (and, while protection is ON, need a credential like the rest).

Getting a token, which is needed only while extension management protection is
ON:

- In the app: **Decent Account** page, **API access tokens**, **Create**, turn on
  **Manage plugins and skins**. The token is shown once; copy it then. It is kept
  until revoked on the same page. The section is available whether or not a
  Decent account is linked.
- For development, headless testing and automation: give the app a token when
  it starts, either in the `DECAID_EXTENSIONS_TOKEN` environment variable or
  with `--extensions-token <value>`. The flag wins when both are set. The value
  must be at least 32 characters with no spaces or commas; any other value is
  ignored and logged. Use a random value, such as the output of
  `openssl rand -hex 32`, not a memorable one. It is valid for that process only
  and is not stored. With `scripts/sb-dev.sh`, pass the flag as
  `--app-arg "--extensions-token=$TOKEN"`; `sb-dev restart` reuses it.

```bash
TOKEN="$(openssl rand -hex 32)"
scripts/sb-dev.sh start --app-arg "--extensions-token=$TOKEN"
curl -X POST http://localhost:8080/api/v1/plugins/my.reaplugin/enable \
  -H "Authorization: Bearer $TOKEN"
```

A launch token is for development and automation, not for a device in service.
There, create a named token in the app: it can be revoked without a restart and
is kept in the platform credential store. A command-line argument can be read by
other local users in the process list, and it is recorded in shell history and
launch diagnostics, so prefer the environment variable wherever the value has to
stay private:

```bash
export DECAID_EXTENSIONS_TOKEN="$(openssl rand -hex 32)"
./decaid --no-account &
curl -X POST http://localhost:8080/api/v1/plugins/my.reaplugin/enable \
  -H "Authorization: Bearer $DECAID_EXTENSIONS_TOKEN"
```

Native settings screens call the services in-process and need no token. A plugin
uses [`host.localApi`](#hostlocalapipath-options) instead of a token. Skins and
web pages get no implicit authority; see "Managing plugins and skins from a skin"
in `doc/Skins.md`.

HTTP bearer tokens are not confidential on the LAN: anyone who can watch the
traffic can read them. Use a trusted network until Decaid has an HTTPS listener.

### Replacing plugin source

`PUT /api/v1/plugins/:id/source` writes `manifest.json` and `plugin.js` for
that id, creating the plugin if it is not installed yet:

```bash
curl -X PUT http://tablet:8080/api/v1/plugins/my.reaplugin/source \
  -H "Authorization: Bearer $TOKEN" \
  -H 'content-type: application/json' \
  -d '{"manifest": {"id": "my.reaplugin", "name": "My plugin", "author": "me", "description": "", "version": "1.1.0", "apiVersion": 1, "permissions": ["log"], "settings": {}, "api": []}, "plugin": "function createPlugin() { return { id: \"my.reaplugin\", onLoad() {} }; }"}'
```

Rules:

- The manifest id must match the path id (400 otherwise).
- The update is partial. Only `manifest.json` and `plugin.js` are written; any
  other file in the plugin directory survives. Plugins that need new extra
  files still have to be installed from a directory.
- Downgrades are rejected with 409. The submitted version must be greater than
  or equal to the installed version; installing an older version requires
  removing the plugin first. Versions compare as semantic versions, so
  `1.0.0-rc.1` ranks below `1.0.0`. The same comparison decides whether a
  bundled plugin replaces an installed copy at startup.
- The swap is transactional for a loaded plugin: it is unloaded, replaced, and
  reloaded, and if the new source fails to load the previous manifest, source,
  and running plugin are restored and the request returns 500.
- A plugin that was not loaded stays unloaded, and its new source is not
  executed or validated.
- The plugin's provenance becomes `local_source`: the write replaces any
  GitHub release or branch record and its pending update, so later update
  checks leave the plugin alone until it is installed from GitHub again.
- Ordinary settings and the auto-load preference are preserved. Replacing an
  installed plugin goes through
  [the replacement review](#replacing-an-installed-plugin): a manifest that
  adds permissions needs an `extensions:manage` credential and
  `approvePermissions` (409 otherwise), and a changed `plugin.js` for a plugin
  holding secure settings needs the credential and an explicit
  `keepSecureSettings` (`true` keeps them, `false` clears them; 409 otherwise,
  with nothing changed). The same rules apply in compatibility mode, where the
  route itself needs no token but a request without one cannot approve.
- Overwriting a bundled plugin is not undone by a restart: at the next app
  start the bundled copy replaces it only if the bundled version is higher, so
  an overwrite that declares an equal or higher version stays until it is
  removed or replaced.
- Updates, installs, removals, loads, and unloads for one plugin id are
  serialized against each other.
- Like `/settings`, this path shadows a plugin-declared endpoint named
  `source`.

The endpoint accepts arbitrary JavaScript that Decaid then runs in-process, so
while extension management protection is ON it requires an `extensions:manage`
token like the other management routes. An account-proxy token is refused with
403. Because the token travels in clear text over HTTP, run the API server only
on networks you trust.

Settings updates are patches for every field: an omitted field preserves the
existing value, `null` clears it, and for secure fields a `{ "isSet":
true|false }` marker preserves the stored credential. GET and POST responses
contain only the marker for secure fields, never the submitted or stored
value. Existing cleartext secure fields are moved out of SharedPreferences on
first read.

The bundled **settings plugin** (`settings.reaplugin`) provides a web settings page at `/api/v1/plugins/settings.reaplugin/ui`. Its plugin section lists each plugin with an enable/disable toggle and a remove button. Those controls work while extension management protection is OFF and report that the action needs a token while it is ON. The page is a web
page like any other and has no authority: in protected mode its management
buttons return the 401 the browser gets, which the page turns into a message
pointing at the app's own settings or an API token. It does not ask for a
token, because every plugin's pages share the API origin and one plugin's page
can script another's.

The bundled **Decent shot upload plugin** (`shot-upload.reaplugin`) is fetched
from the pinned [decentespresso/shot-upload](https://github.com/decentespresso/shot-upload)
release; that repository is the source of truth. The plugin keeps the
`shotStored` fast path and also scans the paginated local shot library in bounded
batches, newest first, while the machine is idle, scheduled idle, or sleeping.
De1App history imports emit no per-shot `shotStored`, so those shots rely on
that reconciliation scan.
It uses `annotations.extras.uploaded_to_decent` as the durable success marker and
prefers the capture-time identity in `workflow.machine`. Newly recorded shots set
`workflow.machine.provenanceStatus` to `captured` or `unavailable`. New de1app
imports use `captured` and a string `serialNumber` only for an unambiguous
firmware serial in the legacy shot's `machine.sn`. V2 records can inherit it
from the same shot ID. Saved settings or v2 machine state alone do not prove
capture. Otherwise the importer writes `unavailable` without a serial number.
This describes the source record, not account ownership or upload permission.
Existing shots are not rewritten. Only legacy
records where that field is absent use the currently connected real machine,
matching 0.2.0; unavailable or captured simulated identities are never replaced
by that fallback during automatic reconciliation. An explicit manual upload may
use the currently connected real machine when capture was unavailable. A
shot-specific rejected response is recorded in
`annotations.extras.decent_upload_rejected`, while transient failures are retried
on a later reconciliation pass. If the local annotation write fails, successful
uploads and permanent rejections are suppressed in memory for the rest of the
plugin session; after restart one later idempotent retry is possible. In 0.2.1
backlog reconciliation follows `AutoUpload`; the removed 0.2.0 `DrainHistory`
setting no longer gates it. Consent denial or non-decision pauses reconciliation
without a periodic retry.

The bundled release is pinned to v0.2.4. In that version, a 403 for an
unlinked machine serial pauses uploads for that serial instead of retrying and
uses `host.notify` for an actionable notification. The notification's message,
Support destination, and recovery rules belong in the
[plugin repository](https://github.com/decentespresso/shot-upload), not native
UI.

### Compatibility

Before decaid#1031 the management routes were open to any client. PR #1142 made
them require an `extensions:manage` bearer token for everybody; decaid#1191
restores that open default and puts the #1031 policy behind the native
**Settings → Security** toggle, which ships OFF for new installations and
upgrades. With the toggle ON the routes answer 401 without an `extensions:manage`
bearer token, while the rest of the API stays unauthenticated in both modes. A
plugin whose served pages call them (enable, disable, settings, install, update,
approve, source, remove, or the skin routes) has three options:

- do nothing while the device runs in compatibility mode, which is the default;
- move the call into the plugin's own JavaScript, declare `manage.extensions`
  (which users approve with a warning), and call
  [`host.localApi`](#hostlocalapipath-options), which works in both modes. A
  plugin endpoint is open to every client on the network, so an endpoint that
  performs management for whoever calls it reopens the hole the gate closes: let
  the plugin decide what it does, not the caller;
- send the user to the native Plugins and Skins settings screens.

A page served by a plugin must not ask for or hold a management token. All
plugin pages are served from the API origin, so a page from one plugin can
open, script and read a page from another.

Calls from plugin JavaScript through `fetch` work in compatibility mode only for
the plugin's own settings, enabled state and removal; every other plugin route,
every skin management route and settings writes holding `webUiPath`,
`defaultSkinId` or `automaticUpdateCheck` are refused in both modes
(`plugin_management_forbidden`), and raw `host.transport` connections to the
API port are refused. Backup export, import and sync and another plugin's
`/api/v1/store` namespace are refused too (`plugin_data_forbidden`), with no
replacement. The supported replacement for all of them, plugin and
skin management alike, is `host.localApi` with `manage.extensions`. With
protection ON the remaining calls need a token the plugin must not hold, so
switch them to `host.localApi` too. Reading routes such as
`GET /api/v1/plugins` and `GET /api/v1/plugins/:id/settings` are unchanged in
both modes.

## Next Steps

1. Review the example plugins in `assets/plugins/` and the DYE2 plugin at [decentespresso/dye2](https://github.com/decentespresso/dye2)
2. Start with a simple plugin that logs `stateUpdate` events
3. Add settings and persistent storage
4. Implement HTTP communication with external services
5. Emit custom events for the Flutter UI to display

For questions or issues, refer to the example plugins or check the app logs for error messages.
