# AI API Notes

Read this when changing REST endpoints, WebSocket topics, API specs, auth proxy, or Decent binary protocol handling. Skip it for pure UI, BLE transport, or plugin changes.

## Source Of Truth

- REST spec: `assets/api/rest_v1.yml` (OpenAPI 3.0). Always read before making calls.
- WebSocket spec: `assets/api/websocket_v1.yml` (AsyncAPI 3.1.0).
- Full endpoint reference: `doc/Api.md`.
- Handler implementations: `lib/src/services/webserver/`.
- Router registration: `lib/src/services/webserver/webserver_service.dart` `_init()`.

## Hard Rules

- Update the spec file in the same commit as endpoint changes. The spec is authoritative — stale spec = stale agent knowledge.
- Every handler has `addRoutes()`, registered in `webserver_service.dart` `_init()`.
- Most handlers use `part of webserver_service.dart`. Standalone imports: `shots_handler`, `beans_handler`, `grinders_handler`, `workflow_handler`, `data_export_handler`, `data_sync_handler`, `info_handler`.
- API docs served on port 4001. REST on port 8080.

## REST API Conventions

- Standard response envelope: `{ data, error, status }`.
- Error responses use `jsonBadRequest()` / `jsonError()` / `jsonNotFound()` helpers.
- Content-based hash IDs for profile deduplication (`ProfileController`).
- ETag / `If-None-Match` support on cacheable resources (#203).

### Opaque external route IDs

Sensor IDs supplied by external plugins are opaque strings: clients
percent-encode one path component once, and the sensor route boundary decodes
it once with `decodeOpaquePathComponent` before REST lookup or WebSocket
subscription/rebind matching. Preserve literal `%`, `%ZZ`, trailing `%`,
reserved characters, Unicode, plus signs, and `%252F` decode-once behavior;
invalid UTF-8 is rejected with HTTP 400 at the Shelf boundary.

`Request.url.queryParameters` is already decoded and must not use the path
helper. Plugin HTTP and WebSocket endpoint routes also decode plugin and
endpoint IDs once before lookup or subscription matching; generated device
surface hrefs encode both components once. Surface endpoint validation rejects
unpaired UTF-16 surrogates because URI encoding replaces them with U+FFFD;
valid surrogate pairs, encoded control characters, and whitespace round-trip.
Host-assigned UUID resource IDs,
plugin management/KV/skin/file/command paths, and account-proxy normalization
retain their existing path-encoding contracts. Plugin and skin management
routes additionally require an `extensions:manage` token while the native
extension management protection setting is ON (OFF by default); see Extension
Management Authorization.

### Skin installation identity and exact addressing

Skin manifest ids are not globally unique installation ids. `WebUIStorage`
separates the declared `manifestId`, the normalized distribution `sourceKey`
and the stable installation id exposed as public `id`. A remote installation's
logical identity is source plus manifest id; local installations have
independent local identity. Historical installation ids, directories,
preferences and remembered origins are preserved, while new same-manifest
copies get collision-safe source-qualified ids (remote) or random local ids,
and retired ids stay reserved so another source cannot reuse them.
`skin_installation_identity.dart` owns the id/reservation/plan model;
`skin_installation_transaction.dart` owns the journaled commit/rollback.

- One manifest id and one installation per GitHub distribution source is
  still enforced. GitHub release source identity is case-insensitive
  `owner/repository`; branch identity adds a case-sensitive branch. Release
  and branch sources of one repository are distinct, and recognized aliases
  resolve identically. A same-source package with a mismatched manifest id is
  rejected without mutating the installation; a different source with the
  same manifest id installs an independent copy.
- Each installation owns its files, metadata, version, validators, last-checked
  state and bundled classification. Installing a fork never overwrites,
  reassigns, unprotects, deselects or automatically selects another copy. Do
  not resolve missing or stale public ids through `manifestId`; stale or
  ambiguous requests fail instead of selecting an arbitrary fork.
- Every list/read/default/remove/update result and cross-skin asset request
  addresses the exact installation `id`. Skin payloads also carry `manifestId`.
  The install routes (`/webui/skins/install/github-release`, `.../github-branch`
  and `.../url`) accept optional `adoptInstallationId`; it is not a new route.
  Adoption targets only an exact unprotected local/detached installation with a
  matching declaration and an unclaimed source, commits the association only
  after a successful install, preserves the target id and selection, and
  rejects invalid, stale, mismatched, claimed or racing targets without
  mutation. Normal installs never adopt silently. Preserve the legacy Nova
  detached-recovery proof behavior.
- Removing a selected installation persists a deterministic usable fallback
  (canonical Streamline, then bundled, then other usable installations, with
  stable id order within each rank) when one exists. Extension-management
  authorization is unchanged: all these mutation routes remain in
  `extensionManagementRoutes` with the existing `[{}, extensionsManage]`
  contract, and no public skin id substitutes for the separate shot-publication
  installation credential.
- The native skin selector (`lib/src/skin_selector/skin_selector_page.dart`)
  labels each entry by name, source (GitHub release repository, GitHub branch
  `owner/repository@branch`, redacted URL or Local), Bundled/User-installed
  status and the installation id when names or manifest ids repeat. URL query,
  fragment and credentials never reach display text or logs. The GitHub
  Release/Branch dialogs offer an explicit **Installation target** choice for
  unprotected local/detached installations, defaulting to a new copy. New remote
  copies and new local ZIP copies are not auto-selected; selecting an entry
  persists and serves its exact path, and removing the selected entry switches
  to the persisted fallback (restarting the server if it was serving).
- Browser storage and WebView origins are unchanged. Installation ids map to
  existing stable-origin port assignment; a same-manifest fork is a different
  installation with a separate origin and never inherits, copies or migrates
  the original's browser storage. Legacy folder aliases transfer a remembered
  port only for the same installation.

Focused tests: `test/webui_source_identity_test.dart`,
`test/webui_coexistence_test.dart`, `test/webui_cross_source_rest_test.dart`,
`test/webui_installation_transaction_test.dart`,
`test/webui_service_serving_selection_test.dart`,
`test/skin_selector_install_test.dart`,
`test/skin_selector_go_to_skin_test.dart`,
`test/skin_selector_update_refresh_test.dart`.

### Patch Nullability

`rejectExplicitNulls()` in `json_patch.dart` is the shared helper for refusing an explicit
`null` on a PUT (`profile_handler.dart` keeps its own inline check for `profile`), and the
refusal has to be modelled in a patch-specific schema — `SteamSettingsPatch`,
`WorkflowContextPatch` — because a generated client reads the schema, not the handler.
Keep a patch schema field-for-field with its model and change only the fields the handler
names: `WorkflowContextPatch` drops `nullable` on `targetYield` alone, because that is the
only field `WorkflowHandler` passes to `rejectExplicitNulls`, and every other context field
is genuinely cleared by an explicit `null`. `WorkflowContext` stays nullable throughout,
since a stored shot legitimately has no target and it is the GET and 200 response shape.
`test/webserver/workflow_patch_schema_test.dart` pins the pair against drift.

A cleared shot note is persisted as `''`, not `null`: `ShotAnnotations.toJson` omits a
null field, so a note cleared through `PUT /api/v1/shots/:id` and a note that was never
set reach a client as the same response, and a client that falls back to the pre-shot
`workflow.context.extras.note` (DYE2 does, deliberately, for historical shots whose only
note lives there) shows the old note again — decentespresso/dye2#16.
`ShotsHandler._representClearedNoteAsEmpty` normalises the clear inside the single PUT the
host already serialises, so no plugin event, read-modify-write or tri-state model field is
needed. The same null-versus-absent ambiguity still applies to every other
`ShotAnnotations` field, and `copyWith` cannot clear any of them (`??`); only the note is
normalised, because only the note has a consumer that falls back.

A nested patch object needs the refusal at both levels. `Workflow.fromJson` drops the whole
context when `context` is `null`, so `{"context": null}` used to clear `targetYield` through
the back door and answer `200` while the schema — a bare `$ref`, and bare `$ref` is
non-nullable in OpenAPI 3.0.3 — said it was invalid. `WorkflowHandler` therefore names
`context` alongside `steamSettings` in the top-level `rejectExplicitNulls()` call and rejects
a non-object `context`, mirroring the `steamSettings` arm. A client clears individual context
fields with an explicit `null` and turns stop-at-weight off with `0`; there is no
whole-object clear.

`rejectExplicitNulls()` pairs with `validatePatchFieldTypes()` — the idiom used by
`beans_handler.dart` and `grinders_handler.dart` — because a wrong type is the same hole as a
`null`. `parseOptionalDouble()` returns `null` when a value will not parse, so an unparseable
`targetYield` silently meant no target and `BengleSawBridge` wrote `0` to the firmware, which
is stop-at-weight off. The type check is scoped to `targetYield`: it is the field with the
safety consequence, and widening it to the sibling numeric fields is a separate behaviour
change. One consequence worth knowing before widening it: `validatePatchFieldTypes()` requires
`value is num`, so a numeric *string* such as `"36"` that `parseOptionalDouble()` accepted now
returns `400`. Nothing in this repo sends one and `type: number` never permitted it.
## Device inventory and connected-scale metadata

- `GET /api/v1/devices` and `/ws/v1/devices` are inventory-only surfaces. They must not include connection-scoped metadata such as `deviceInfo`, `firmwareVersion`, or `batteryLevel`.
- Metadata refreshes do not emit inventory updates. Do not add a metadata WebSocket until a concrete live-update need exists.
- `GET /api/v1/scale/info` reports only the currently connected scale. Disconnected requests return `503`; a connected scale with unknown metadata returns `{}`. `firmwareVersion` is optional and opaque. `batteryLevel` is optional/nullable where supported; unknown values are omitted, and `0`/`100` are valid.
- Keep connected-scale metadata separate from remembered-device inventory state; use the scale-info endpoint for it.

### Admission Control

`/api/` requests pass through a process-local gate after authentication and inside
the existing logging/CORS middleware. Defaults are 128 concurrent and 1024 accepted
per second globally, 32 concurrent and 256 accepted per second per client, and 256
tracked clients. Per-client rejection returns `429`; global rejection returns `503`.
Both include `Retry-After: 1`. `OPTIONS`, static/WebUI, and `/ws/` requests bypass
this gate.

WebSocket upgrades use an independent gate: 128 open and 128 upgrades per second
globally, 32 open and 32 upgrades per second per client, and 256 tracked clients.
Every registered WebSocket uses it. A socket holds its slot until the channel sink
finishes; rejected upgrades use the same `429`/`503` and `Retry-After: 1` contract.

The raw firmware upload buffers at most 16 MiB and cancels body reading after 60
seconds. It returns `413` for either a declared or streamed overrun and `408` for a
stalled body. Workflow PUT retains its smaller semantic bounds.

### Firmware upload progress

`POST /api/v1/machine/firmware` sets `shelf.io.buffer_output` to `false` on the
progress response. A whole update can emit less than the default 8 KiB `dart:io`
output buffer. With buffering enabled, clients can see no progress until the
response closes. The regression test reads the `erasing` event over a socket
before allowing the upload to finish; calling the handler directly bypasses the
`shelf_io` adapter where buffering takes effect.

### Backup Import and Sync Invariants

- A successful backup import requires at least one recognized selected payload; metadata alone is not payload.
- `200` means all processed import sections completed without errors. Any section error, including a returned `SectionImportResult.errors` list, means `207`.
- ZIP integrity and structural JSON for every selected section are validated before any section mutates storage. Any failure in that phase returns `400` and imports nothing.
- Semantic record and section errors remain isolated after validation, so other recognized sections may import. Those imports are not transactional and successful sections are not rolled back.
- `DataImportOutcome` (or its equivalent) is the source of import completeness classification; clients must not infer it by reparsing the section response map.
- Data sync preserves complete, partial, and fatal phase states. A remote import `207` is a partial push, not a target failure.
- UI clients must not collapse `207` into complete success.
- Backup export is atomic: a requested section export failure returns an error and never a partial ZIP. Native callers validate HTTP `200` and `application/zip` before opening a save picker.
- Remote sync clients accept legacy flat section maps and structured `sections` responses, but fail closed for missing sections, malformed semantic fields, contradictory declarations, or a hybrid representation.
- In every sync mode, omitted sections mean all locally registered sections; explicit empty, unknown, or malformed section lists are rejected before network activity.

## LED Strip PUT Response Shape

`PUT /api/v1/machine/ledStrip` answers with the stored canonical palette rather
than a write acknowledgement. The request value and the stored value are not the
same thing on this endpoint: the firmware holds 8 bits per RGB channel, so the
app quantizes before writing, and `frontSwitch` has no register of its own and is
derived from the front strip. An acknowledgement therefore could not tell a caller
what the machine actually holds, and a client had to issue a second GET to find
out. The 200 body is now byte-identical to that GET.

The acknowledgement survives as a defensive fallback for a machine implementation
that reports no stored palette after the write, which is why the spec documents the
200 as an `anyOf`. No shipped implementation produces that branch: every
implementation populates the stored palette on the success path of the write, so a
failed hydration is repaired by the write rather than surfaced here. Both branches
are covered in `test/services/webserver/de1handler_led_strip_test.dart`, the
fallback through a test double that reports no state at all.

This is a deliberate divergence from the sibling `PUT /api/v1/machine/cupWarmer`,
which still returns `{"status": "accepted"}`. Only the ledStrip endpoint moved;
there is no repo-wide convention change. Cup-warmer writes are stored as sent, so
an echo would carry no information the caller does not already have.

The canonicalisation itself lives in one place, `LedStripState.canonical()` in
`lib/src/models/device/led_strip.dart`. The real capability, `MockBengle` and
`MockReplayDe1` all route their writes through it, and the replay mock seeds its
starting palette with it too, so a mock cannot hold or store a palette the machine
could not produce.

## Water Levels GET (issue #1028)

`GET /api/v1/machine/waterLevels` answers the latest `De1WaterLevels` from
`De1Interface.waterLevels`, the stream `/ws/v1/machine/waterLevels` forwards.
The BLE connect path subscribes to water-level notifications but never reads the
characteristic, unlike shot settings, so between connect and the machine's first
notification there is no value to answer with. The request waits up to 4 seconds
for that notification, the same budget as the serial latest-frame read, then
answers `504` through `EndpointUnavailableException`. The DE1 notifies whenever
the reading changes, and sensor jitter keeps it changing: on a DE1Pro the
longest measured gap was 1.9 seconds. Keep the timeout: without it a machine that
never reports would hang the request. The timeout sits on the stream, before
`.first`, so a timed-out request cancels its subscription; `Future.timeout` after
`.first` would leave it listening until the next frame.

`UnifiedDe1Transport` exposes cancellation-preserving subject streams, not
`asBroadcastStream()` wrappers. Each wrapper keeps
its source subscription after its last listener cancels, so every `.first` read
left a listener on the subject until disconnect, and a polled GET grew that set
without bound. Cached streams filter internal recovery-reset values before they
reach consumers. Controller shot-settings reads put their timeout before `.first`
so failed reads release their subscription too. Calibration response waits own and cancel their
subscription on completion, timeout, failed dispatch and disconnect.

Raw notification mirroring happens once at BLE/serial ingress, independently of
typed consumers and replay. It covers state info, DE1/Bengle shot samples, shot
settings, water levels and MMR responses. Initial characteristic reads, serial
settings seeds and local settings writes are not notifications. Firmware-map and
calibration notifications retain their existing typed-only delivery. Raw command
read/write receipts keep their existing operation types and payload shape.

## WebSocket Conventions

- WebSocket topics are path-based: `/ws/v1/machine/state`, `/ws/v1/machine/shotState`, `/ws/v1/scale/snapshot`, etc.

Scale paths are split by compatibility boundary: singular `/scale/*` routes
remain primary-only, while `/scales/{id}/tare` and
`/ws/v1/scales/{id}/snapshot` address a connected primary or auxiliary scale.
Scale IDs are opaque URI path components: clients encode once and handlers use
the shared one-decode helper. Auxiliary sessions are runtime-only and never
enter shot sequencing or persisted preferences.
The addressed snapshot stream uses the raw `ScaleSnapshot.toJson()` payload
for both roles (`timestamp`, `weight`, `batteryLevel`, `timerValue`, `flow`);
the legacy singular stream retains its existing `WeightSnapshot` payload.
- `ShotSequencer` emits structured `ShotDecision`s (why a step advanced, why the shot stopped).
- `SteamSequencer` manages steam session lifecycle (start on entry, finalize on exit).
- Presence tracking via `PresenceController` — client keep-alive.

## Auth Proxy

**Design (PR #296):** Rea acts as an auth-enriching reverse proxy. Clients call Rea endpoints (e.g., `GET /api/v1/account/proxy/support/api/...`), Rea attaches Basic Auth from the secure store, forwards to `decentespresso.com`, returns response body + status as-is.

**Who is calling:** Every proxied request carries client identity (skin id, plugin id, API client token). Rea logs per-request for auditability.

**Scope:**
- Phase 1 (shipped): Read-only proxy (`GET` only).
- Phase 2 (shipped PR #366): Write proxy (`POST`/`PUT`) for shot upload, profile push.

**Permissions:**
- Skins (same-origin webview): implicit access.
- Cross-origin API clients: bearer token scoped to `account:proxy`.
- Plugins: must declare `proxy.decent_api` permission.
- Consent prompt (#300): pending, client consent over active view.

**Skin token bridge:** HTML served on port 3000 receives the account-proxy token only when the request host is loopback or an IP currently assigned to a local network interface. The live interface list is authoritative to avoid retaining stale DHCP addresses in the allowlist and to support Ethernet or multiple adapters. The WiFi IP cached for display is accepted only when interface enumeration fails. Hostnames never receive the token, which is what preserves the DNS-rebinding boundary: a rebound name resolves to a device address by construction, so honouring one for the token would hand it to the attacker's origin.

A hostname that resolves to a device address does pass the port-3000 entry redirect and receive the tokenless script tag (issue #699). The redirect only echoes the requested host on the current generation's port, and before 0.8.2 the entry served those requests as static files anyway; `window.decentApp` carries no secret and no-ops outside the embedded webview. Resolutions are cached per served generation under a short TTL and re-checked against the live interface list on every request, so a lookup that recovers, an address that moves, or an interface that disappears reclassifies without waiting for a restart. The cache is bounded so spoofed Host headers cannot grow it without limit or force a lookup per request.

## Extension Management Authorization

### Problem

Plugin and skin management routes were open to any LAN client and to any
plugin that can reach the local API (issue #1031). PR #1142 closed that by
gating every route on an `extensions:manage` token for everybody, which broke
Home Assistant, MCP clients, Streamline, DYE2 (#1187) and the bundled settings
plugin. Issue #1191 restores the open default and makes the gate opt-in.

### Solution

`lib/src/services/webserver/extension_management_auth.dart` holds the whole
policy: `extensionManagementRoutes` (18 method + `shelf_router` patterns) and
`extensionManagementAuthMiddleware`, installed in `buildWebServerHandler` right
after `proxyAuthMiddleware`. One persisted, native-only setting decides the
mode, read fresh for every request that is classified as relevant through the
`requireExtensionManagementAuthorization` callback wired to
`SettingsController.currentRequireExtensionManagementAuthorization()`, which
returns a new storage-backed future per call, and is resolved lazily at most
once per request by the middleware's snapshot:

- **OFF (compatibility, the shipped default)**: every route in the table and
every body-dependent gate is authorized without consulting a credential, with
no loopback, update or `automaticUpdateCheck` condition. A stale, revoked or
wrong-scope `Authorization` header changes nothing.
- **ON (protected)**: the #1031 decision applies unchanged, 401 for a missing,
  malformed, unknown or revoked bearer, 403 for a known token without the
  scope, plus the in-process `manage.extensions` grant.

An omitted callback resolves to **protected** (fail closed), as does a throwing
read; the persisted key itself resolves to OFF when absent, so new installs and
upgrades run in compatibility mode. Tokens come from the native API tokens
section, or for development and automation from `--extensions-token` or the
`DECAID_EXTENSIONS_TOKEN` environment variable at launch.

### Design Choices

- Matching builds a real `shelf_router` `Router` from the table, so encoding,
  case and trailing slashes are judged as the handlers' router judges them and
  method-specific entries leave plugin endpoints with reserved names alone.
- The mode is one lazy, memoized `_ExtensionManagementModeSnapshot` per request,
  created by the middleware and stored in the shelf request context (the
  existing `_authorizationContextKey` slot). The stored read is resolved at most
  once and reused by the route gate and the body-dependent handlers, so the two
  can never disagree and a settings write that flips the toggle cannot land
  between them. Handlers never read storage, and an active in-process grant is
  decided before the read is ever started. The reader is only touched when the
  outcome can depend on the mode: the 18 management routes, a
  `POST /api/v1/settings` body with a gated key, an import, and a pull/two-way
  sync that includes `settings`. Machine, state, polling, account, read-only,
  plugin-defined routes, ordinary settings bodies, `automaticUpdateCheck: false`
  and a push or non-settings sync never resolve it, so they do not queue behind
  storage. Import reads it once after its bounded stream because the gated keys
  are only known after ZIP parsing; an origin refusal short-circuits before any
  read.
- The middleware is installed even without a `ProxyTokenService`; in protected
  mode only in-process grants pass then, so the routes fail closed.
- Body-dependent gates (`POST /api/v1/settings` with `webUiPath`, a changed
  `defaultSkinId` or `automaticUpdateCheck` turned on; import and pull-sync of a
  changed `defaultSkinId` or `automaticUpdateCheck: true`) read the middleware's
  recorded decision through `requireExtensionManagement` /
  `mayManageExtensions`. A handler reached without the middleware is refused.
- Plugins with `manage.extensions` get an in-process `ExtensionManagementGrant`
  in the shelf request context via `host.localApi`, never a bearer. A network
  caller cannot populate the context, and the grant's `isActive` is checked on
  every request.
- `host.localApi` is an allowlist, not a path prefix. `PluginLocalApiBridge`
  dispatches only `extensionManagementRoutes`, `extensionManagementReadRoutes`
  (the plugin, skin and skin-server `GET` routes) and `POST /api/v1/settings`
  with a body of only `extensionManagementSettingsKeys`, matched with the same
  `shelf_router` matcher as the middleware. Everything else is rejected before
  dispatch, so the bridge does not stand in for `api`: it never dispatches to
  machine control or plugin-defined endpoints, and `fetch` never carries a
  grant. `webUiPath` is gated for token holders but is not one of the
  bridge's keys, because it serves an arbitrary folder on the skin port. A new
  management route must be added to one of those lists to be reachable from a
  plugin. This bounds the plugin's own calls only: a plugin that can write
  plugin source and approve updates can install one holding `api`, or add
  `api` to itself with one source write, which issue #1031 accepts as the
  delegated authority of the permission.
- The server cannot tell a plugin's `fetch` from any other client on loopback or
  the LAN, so a plugin managing another plugin, rewriting its own code or
  permissions to gain `manage.extensions`, or installing, picking or serving a
  skin (whose trusted page origin would then manage plugins for it, including
  through `webUiPath`, `defaultSkinId` and `automaticUpdateCheck` in
  `POST /api/v1/settings`) is refused in the runtime:
  `PluginManager._hostApiFetchRefusal` checks the request after it connects and
  before any header is sent, against `request.connectionInfo`, so a host name
  cannot resolve one way for the check and another for the connection. Raw
  `tcp`/`tls` to the API port is refused for the same reason: raw bytes cannot
  be attributed to a route. The API port these checks compare with is
  `PluginManager.hostApiPort`, which `startWebServer` wires to the
  `ApiListener`'s bound port; do not give it a port of its own. Pages a plugin
  serves are browser requests and stay under the browser-origin and credential
  rules.
- A bearer the token service recognises is removed from the request before
  handlers run, so plugin-defined endpoints never see it.
- The scope is independent of `account:proxy`; each middleware checks its own.
- The toggle is native-only by construction: `extensionManagementSettingsKeys`
  stays `{defaultSkinId, automaticUpdateCheck}`, `SettingsExportSection` neither
  exports nor imports the key, `POST /api/v1/settings` ignores it as an unknown
  key, and `GET /api/v1/settings` does not expose it.
- The retired #1163 loopback update exception is gone, not merely disabled:
  `_TokenlessUpdateCheckPolicy`, its 30-second throttle, its per-route CORS echo
  and the middleware's `automaticUpdateCheckEnabled`/`localOrigins`/`clock`
  parameters were deleted. Background scheduling still reads
  `automaticUpdateCheck` inside the update services.
- The browser boundary is `browserAdmissionMiddleware`
  (`webserver/browser_admission.dart`), the only browser-origin middleware in
  `buildWebServerHandler`. It runs directly after the built-in page redirect and
  before `accountProxyCorsMiddleware`, the CORS allowlist, authentication and
  body reading, on every route. `buildWebServerHandler` requires
  `browserOrigins`, so the pipeline cannot be built without it. The former
  `extensionManagementBrowserOriginMiddleware` and the handler-level
  `requireTrustedBrowserOrigin`/`isUntrustedBrowserOrigin` checks in the
  settings, import and sync handlers were removed: an untrusted origin never
  reaches a handler, so they were unreachable, and every refusal now has the
  same body.
- It classifies `Origin` through `ExtensionManagementBrowserOrigins`: trusted
  means scheme `http`, a literal local host (`localhost`, `127.0.0.1`, `::1` or
  a numeric local-interface address) and a port that is either the live skin
  page port (`WebUIService.browserOriginPorts`, which follows the active
  server, restart and dynamic allocation), the actual API listener port, or the
  built-in API docs viewer port while `startApiDocsServer`'s bind succeeded
  (`docsListenerPort` callback, null after `WebServerPortInUse`); every other
  value is untrusted. A literal loopback host additionally needs socket peer
  provenance: `classify` takes the `shelf.io.connection_info` context value,
  and a loopback origin is trusted only when `remoteAddress` is loopback or
  equals an address from the fresh interface listing, so another machine's
  browser cannot borrow `localhost`. The address listing is
  `WebUIService.currentBrowserOriginAddresses()`; the middleware takes one
  `snapshot()` per request, so a request enumerates the interfaces at most
  once however many checks it needs, and an enumeration failure is a
  fail-closed refusal.
- Before any of that, `admittedHostMiddleware` (`webserver/request_host.dart`)
  is the first middleware of `buildWebServerHandler` and wraps every skin
  listener (skin port, port 3000 entry, alias ports). It reads the raw `Host`
  through `rawRequestHost` (forwarding headers ignored; no `Host` falls back to
  the listener address, `0.0.0.0` on a wildcard bind, which is refused) and
  admits only `isAdmittedHost`: numeric addresses except the unspecified ones,
  `localhost`/`*.localhost`, `*.local`, `Platform.localHostname` and the
  `allowedHostNames` setting (`hostNameAllowlist`, fed through
  `WebUIService.allowedHostNamesProvider` from `SettingsController`). It runs
  for every request, browser or not, because over plain HTTP browsers send no
  Fetch Metadata and a rebound `fetch(..., {referrerPolicy: 'no-referrer'})`
  carries no browser signal at all. Changing `allowedHostNames` over
  `POST /api/v1/settings` goes through `requireExtensionManagement`; it is not
  in `extensionManagementSettingsKeys`, so `host.localApi` cannot change it.
- A request is a browser request when it carries `Origin`, `Referer` or any
  `Sec-Fetch-*` header; everything else passes on. For a browser
  request the middleware refuses `Forwarded` and `X-Forwarded-*` headers and
  validates the raw `Host` header with `directRequestHost`
  (`webserver/request_host.dart`), never `requestedUri.host`: `dart:io`
  builds `requestedUri` from `X-Forwarded-Host` and `X-Forwarded-Proto` when
  they are present, so a rebound same-origin page could otherwise name the
  device address in a header. `admitsBrowserHost` requires a numeric host to
  be loopback or in the same listing (`isDeviceHost`) and a name to pass
  `isAdmittedHost`; a name is still never a trusted origin.
- With `Origin` it refuses every method from an untrusted origin, `GET`
  included: `GET /api/v1/devices/scan` scans and connects, so "safe" methods
  are not assumed to be side-effect free. Without `Origin` it reads
  `Sec-Fetch-Site`: `none` and `same-origin` pass, `same-site` and a missing
  value (a `Referer` without Fetch Metadata) pass only with a `Referer` whose
  origin `classify` trusts (the device's other ports share its site), and
  `cross-site` or an unknown value is refused. That closes navigation,
  prefetch and `<img>`-triggered GETs to loopback, the only potentially
  trustworthy URL a browser reaches the API on. To a plain-HTTP LAN address
  browsers send no Fetch Metadata, and the default referrer policy drops the
  `Referer` from an HTTPS page, so those arrive header-less and pass as
  non-browser clients under the host name rule alone. A request the
  rule admits is marked with `admittedBrowserRequestContextKey`; in protected
  mode `extensionManagementAuthMiddleware` asks a request to a
  `sideEffectGetRoutes` entry (`GET /api/v1/devices/scan`) for an
  `extensions:manage` credential unless it carries that mark, which closes the
  header-less navigation or `<img>` GET over plain HTTP. Each such route has a
  `POST` form.
- `classify` gets the raw `Host` address as `requestHost` and trusts a
  non-loopback Origin or Referer only when its host equals it. Membership in
  the device's addresses alone is not enough: on a network that reuses one of
  them (overlapping private ranges, a VPN or second interface), a page at that
  address belongs to another host and would otherwise get a CORS grant for the
  device's other address.
- `frameAncestorsMiddleware` (`request_host.dart`) stamps
  `frame-ancestors` on every response of the API, skin and docs listeners,
  appending to a route's own CSP rather than replacing it. The API lists
  `'self'` plus `http://<raw Host>:<port>` for every trusted page port because
  bundled skins (Insight, Streamline) embed `/api/v1/plugins/<id>/ui` from the
  skin port; skin and docs pages get `'self'`. CSP host sources cannot spell an
  IPv6 literal, so an IPv6 `Host` (or a forwarded request) gets `'self'` only.
  The in-app WebView loads skins top level, so it is unaffected.
- An admitted origin is recorded in the request context.
  `browserCorsMiddleware`, which replaced the reflecting `shelf_cors_headers`
  middleware at the same pipeline position, emits CORS headers only for that
  recorded origin and adds `Vary: Origin` to every response.
  `admittedWebSocketHandler` refuses an upgrade whose `Origin` is not the
  recorded one, so a socket reached without the pipeline still fails closed.
- Origin is not authentication: an originless or forged-origin LAN client is
  unaffected, which is why originless LAN compatibility and the protected-mode
  recommendation for shared deployments both stay explicit in `doc/Api.md`.
  The privileged machine routes (`privilegedMachineRoutes`) share the
  extension-management credential gate in `extensionManagementAuthMiddleware`,
  so they read the protection mode and need `extensions:manage` only while it
  is ON; a `push` or `two_way` sync is gated in `DataSyncHandler` through
  `requireExtensionManagement` because the mode is in the body.
- The skin server reads the same raw `Host` through `directRequestHost`: a
  request with forwarding headers gets neither the skin API script nor the
  account-proxy token, and the port 3000 entry and alias redirects send a name
  that resolves to the device to a numeric address: `canonicalPageHost` over
  the device addresses the name resolves to, and when that is ambiguous
  `onLinkPageHost`, the candidate sharing the longest prefix with the peer
  (at least /16 IPv4, /64 IPv6; dart:io exposes neither netmasks nor the
  socket's local address). Only when nothing fits is the name kept. The
  built-in pages keep `canonicalPageHost`'s fail-closed tie handling.
- A name is still never authority, but a browser that reached a built-in page
  through one would load a page whose every management request is then refused.
  `builtinBrowserCanonicalRedirect` therefore canonicalises the *page entry*
  only: `GET /` and `GET /index.html` on the docs listener
  (`createApiDocsHandler` + `builtinApiDocsViewerPaths`) and
  `GET /api/v1/plugins/settings.reaplugin/ui` on the API pipeline
  (`builtinSettingsPagePath`), which is where `buildWebServerHandler` adds the
  middleware - ahead of the origin middleware, authentication, body reading and
  the plugin dispatch that would generate the page. The incoming `Host` decides
  only whether a redirect is needed (`_requiresCanonicalPageHost` is false for a
  numeric host or `localhost`, so a working numeric or localhost entry is never
  redirected); an absent or unclassifiable `Host` on a page path answers `403`
  from `_pageHostName` instead of serving the alias page, and `_pageHostName`
  validates the whole value rather than accepting anything colon-free: a
  bracketed host has to parse as an IPv6 literal with no zone id, a plain host
  has to be dot-separated DNS labels of `A-Z`, `a-z`, `0-9`, `_` and `-` with an
  optional trailing dot, and the optional port has to be `1`-`65535`. `/`, `?`,
  `#`, `,`, `;`, `@`, internal whitespace or control characters, `[localhost]`,
  a bracketed IPv4 address, port `0`, a port above `65535` and two ports are
  refused, not treated as names. Nothing is built from the value either way.
  The destination is
  `canonicalPageHost`: a loopback peer keeps `127.0.0.1`/`::1`; otherwise the
  listener's concrete bound address wins when it has one, and the fallback is
  the peer's address family (IPv4-mapped peers are unmapped first) filtered to
  usable addresses and deduplicated by raw address, with `null` unless exactly
  one candidate remains. Unspecified, multicast and broadcast addresses, plus
  link-local or scoped IPv6 addresses, are never destinations; no subnet, `/24` or `/64`
  match is used to break a tie; `builtinPageLocation` brackets IPv6. This is an
  interface-derived destination, not the accepted socket's own local address,
  so a device with two current addresses of one family fails closed on a
  hostname entry (open the numeric address instead) even though one of them
  would have worked; `BuiltinPageListener.listenerAddress` only supplies the
  bound address, and both `startWebServer` and `startApiDocsServer` bind
  `0.0.0.0`, so in production that callback resolves to the wildcard and the
  interface fallback is what runs. The
  listener port comes from the same closures the origin policy uses, so an
  unbound listener trusts nothing. Anything unreliable - no
  `shelf.io.connection_info`, an unreadable peer, an unusable or ambiguous local
  address, a throwing enumeration - answers `403`
  `{"error":"This page is only served from the device address"}` rather than
  guessing. The redirect carries only `http`, the numeric host, the bound port
  and the requested page path: the incoming query string and credentials are
  never copied, and the `Location` ends in an explicitly empty fragment, so the
  answer reads `http://127.0.0.1:8080/api/v1/plugins/settings.reaplugin/ui#`
  rather than the same URL without a fragment component. Omitting the fragment
  is not enough: a browser reattaches the fragment of the page it entered
  through whenever the redirect target has none, and that fragment never
  appears in the HTTP request, so the redirect is the only place it can be
  cleared. Both page surfaces (`createApiDocsHandler` and
  `buildWebServerHandler`) go through `builtinPageLocation`, which supplies the
  empty fragment. The answer carries `Cache-Control: no-store` plus
  `Referrer-Policy: no-referrer`. It adds no trusted origin, so a direct
  name-origin `POST`/`OPTIONS` stays `403` in both modes even with a valid
  `extensions:manage` bearer; the browser simply ends up on the numeric origin
  the existing policy already trusts. Nothing else is redirected: spec files,
  `/api/v1/manifest`, third-party plugin pages and every mutation keep their
  behaviour.
- `assets/api/index.html` never trusts the shipped spec's `localhost` default
  either: its inline script fetches `rest_v1.yml`/`websocket_v1.yml`, rewrites
  only each server's `tablet-ip` `default` to `window.location.hostname` (the
  numeric host after the redirect; no other variable or default is touched) and
  hands the parsed spec to
  `SwaggerUIBundle` as `spec`, falling back to `url: 'rest_v1.yml'` only when
  the fetch or parse fails. The page fetches nothing but its own relative
  specs, so it is not an open proxy. Keep the full spec compatible with the
  shipped browser YAML parser: a parse failure takes the fallback and restores
  Swagger's shipped `localhost` target. The multiline capability and calibration
  lists use block style because js-yaml 5 rejects their former closing-bracket
  indentation. `test/api/browser_spec_yaml_test.dart` guards that indentation
  pitfall in both shipped specs.
  `test/plugins/builtin_browser_requests.cjs` executes the inline script in a
  Node VM but parses only the `servers:` blocks, not the whole YAML document.
  Use a real browser to verify complete spec parsing and the resulting Execute
  request destination.

When adding a plugin or skin mutation route, add it to
`extensionManagementRoutes` and declare `security: [{}, extensionsManage]` with
401/403 responses in `rest_v1.yml`. The empty alternative is what tells a
generated client the credential is optional; the descriptions state the
protection-conditional requirement. `test/api/extension_management_spec_test.dart`
fails until both agree or the route is listed as reviewed-open there, and
`test/webserver/extension_management_route_coverage_test.dart` fails for any
mutating route `PluginsHandler` or `WebUIHandler` registers that is in neither
list, whether or not the spec mentions it.

### Focused Tests

```sh
flutter test test/webserver/extension_management_auth_test.dart test/webserver/extension_management_route_coverage_test.dart test/api/extension_management_spec_test.dart test/api/browser_spec_yaml_test.dart test/webserver/builtin_browser_compatibility_test.dart
node --test test/plugins/builtin_browser_requests.cjs
```

## Decent Binary Protocol

The protocol is DE1-specific. See
[`device-notes/de1.md`](device-notes/de1.md#protocol-source-of-truth).

MMR (Memory-Mapped Register) reads serve DE1 debug logs, firmware settings, and
advanced machine state. Use the profile and workflow APIs for general profile
or workflow operations, not raw MMR access.

## Workflow Dual Representation

Workflow JSON has both `context` (new: `WorkflowContext` with `grinderModel`, `coffeeName`, etc.) and legacy fields (`grinderData`, `coffeeData`, `doseData`). `Workflow.fromJson()` backfills context from legacy fields. UI reads from `context`; API clients can write to either. Always keep both in sync when modifying serialization.

## Adding An Endpoint (Checklist)

1. Create/modify handler in `lib/src/services/webserver/`.
2. Add route in handler's `addRoutes()`.
3. Register in `webserver_service.dart` `_init()`.
4. Update `assets/api/rest_v1.yml` (or `websocket_v1.yml`) in the same commit.
5. Update `doc/Api.md` if user-facing.
6. A route that installs, configures or removes plugins or skins goes in `extensionManagementRoutes` and gets the `[{}, extensionsManage]` security alternatives in the spec (enforced by `test/api/extension_management_spec_test.dart`).
7. Smoke-test via `scripts/sb-dev.sh` + `curl`/`websocat`.

## Focused Tests

```sh
flutter test test/services/webserver/
```

Device smoke tests:
```sh
scripts/sb-dev.sh start
curl http://localhost:8080/api/v1/info
websocat ws://localhost:8080/ws/v1/machine/state
```

## Machine WebSocket Re-bind (PR #453)

### Problem

A machine power-cycle drops the De1 object and builds a new one under the same device id (the USB stable id is derived from the SAMD21 factory serial, so it is byte-identical across a power-cycle). Machine sockets used to bind to one De1 instance at open and never re-bind, so a client that connected before the power-cycle sat on an open-but-silent socket forever (bench bug i14).

### Solution

`De1Handler._withDe1Ws` watches `De1Controller.de1` and re-attaches the payload subscription when the controller publishes a new instance. The socket stays open during the disconnect gap and frames resume automatically.

### Design Choices

- **Instance identity (`identical()`), not deviceId, is the swap signal.** The USB stable id is byte-identical across a power-cycle, so an id comparison would see "same machine" and never re-bind. `identical()` also keeps a duplicate emission of the same De1 from double-subscribing (which would double the frame rate).

- **No `{"status": ...}` frames.** Unlike the scale socket, the machine sockets carry a single typed payload per frame and existing clients parse every frame as that type; injecting a status frame would be a breaking change to the wire contract. Link state is already published, instance-independently, on `/ws/v1/devices`.

- **Initial attachment is deterministic.** When `connectedDe1OrNull` returns a machine, it is subscribed immediately before subscribing to the controller stream. When no machine exists, the socket starts detached and waits for the first non-null `De1Controller.de1` event. Telemetry sockets emit nothing until attachment, while raw commands still return the documented detached-command error.

- **Commands during disconnect produce an error frame.** `/ws/v1/machine/raw` commands sent while no machine is attached get a `{"error": "No machine connected"}` response rather than being silently dropped. The socket stays open. Raw commands are never queued for later delivery — a delayed raw read/write could be stale or unsafe.

- **Controller stream has explicit `onDone`/`onError`.** On controller shutdown the payload subscription is cleaned up and the socket is closed, rather than leaking subscriptions.

### Clients Affected

All four machine sockets: `/ws/v1/machine/snapshot`, `/ws/v1/machine/shotSettings`, `/ws/v1/machine/waterLevels`, `/ws/v1/machine/raw`.

## Tare Lockout During Shot (issue #499)

`PUT /api/v1/scale/tare` rejects with `400` (`type: "block_tare_during_shot"`) when the `blockTareDuringShot` setting is on and `De1Controller.currentShotState.state` is not `idle`/`finished`. The gate lives in `ScaleHandler`, not `ScaleController.tare()` — `ShotSequencer`/`HotWaterSequencer` call the controller method directly for legitimate in-app tares (arm-before-pour, stop-at-weight), and gating the controller method would break the shot itself.

**Full gateway mode is explicitly exempt**, checked via `settingsController.gatewayMode == GatewayMode.full` alongside the shot-state check — not left implicit. In `full` mode the skin owns the shot and `De1StateManager` normally never starts its own `ShotSequencer` for it, so `currentShotState` would usually stay idle anyway; but the launcher/home-screen path in `De1StateManager._handleEspressoState` starts an app-owned `ShotSequencer` "regardless of mode" whenever the app's own home screen is foregrounded, even under `full` gateway mode. Relying on ShotSequencer-absence alone would make the lockout accidentally engage in that edge case, which is out of scope for the setting's intent (it exists to protect app-tracked shots, not skin-owned ones) — hence the explicit gateway-mode check rather than an inferred one.

## Fixed Port Already Bound

### Problem

`startWebServer` binds two fixed ports: 8080 for the REST and WebSocket API, and
4001 for the API docs. `main()` wrapped the call in a bare `catch` that logged
`failed to start web server` and carried on, so a bind failure left the app
running with no API at all.

That failure was close to invisible. The WebUI binds an ephemeral port and is
unaffected, so the skin still loaded and the app looked normal; only every REST
call and every WebSocket behind it was gone. `BootTiming.mark('webserver_up')`
fired either way. The user saw an app that opened correctly and then misbehaved,
with the reason only in the log.

Two Decaid-family apps installed on one device share those fixed ports, so the
common cause is that the other one is already running.

### Solution

`lib/src/services/webserver/port_binding.dart` wraps both binds.
`serveOrReportPortInUse` raises a typed `WebServerPortInUse`; `main()` catches it
and runs `WebServerPortConflictApp` instead of the app.

Only the 8080 API bind reaches `main()`. `startApiDocsServer` catches the same
exception for 4001, logs it, and returns null, so the docs port is best effort.

### Design Choices

- **Only EADDRINUSE is a port clash.** Every other `SocketException` is
  rethrown unchanged so it keeps its own error path. A check that treated all of
  them as a clash would tell the user to close an app that is not running.
- **The errno set is per platform.** Dart reports the raw OS code and does not
  normalise it: 98 on Linux and Android, 48 on macOS and iOS, 10048 on Windows.
- **A same-process double bind carries no errno.** Dart refuses it before the OS
  sees it and raises its own message, "The shared flag to bind() needs to be
  `true` ...". That is the same condition for the user, so `isAddressInUse`
  matches on `sameProcessBindClashMessage` as well. Matching a message is
  brittle, so a test pins the wording: a Dart change fails that test rather than
  letting the check fall through to the unknown-failure path. This is also why
  an in-process test can exercise `serveOrReportPortInUse` at all.
- **The boot stops for 8080, not for 4001.** Continuing without the API would
  present a working-looking app with nothing behind it, which is the defect this
  replaces. 4001 serves only the API docs, and it binds after 8080 has already
  succeeded. Treating a docs conflict as fatal would abort a boot whose API was
  running, and would leave that 8080 server open behind the conflict screen,
  because `startWebServer` holds the only reference to it.
- **The screen does not close the other app.** Android does not let one app stop
  another; `killBackgroundProcesses` needs its own permission and only ever
  touches background processes. The screen offers "Check again", which re-probes
  the port, and "Close this app".
- **`probePortIsFree` is injected into the screen.** A widget test drives a fake
  clock and real socket I/O never settles under it, so the widget takes a
  `PortProbe`. The real probe is covered separately in a plain test.

### Focused Tests

```
flutter test test/unit/services/webserver/port_binding_test.dart
flutter test test/unit/services/webserver/api_docs_server_port_test.dart
flutter test test/unit/ui/webserver_port_conflict_app_test.dart
```

## Skin In-App Browser Links (PR #1437)

`classifySkinNavigation` sends `https://decentespresso.com` and
`https://www.decentespresso.com` (port 443, no user info) to
`launchInAppBrowser` in `lib/src/skin_feature/skin_view.dart`. It falls back
to the system browser only when `supportsLaunchMode(inAppBrowserView)` is
false or `launchUrl` throws. A `false` result is not a failure:

- `url_launcher_ios` 6.4.1 returns `false` only for `InAppLoadResult.dismissed`
  (the user closed the Safari view before the first load finished); load,
  presentation and invalid-URL failures throw. Falling back on `false` would
  open Safari after the user had already closed the page.
- `url_launcher_android` 6.3.32 throws `ACTIVITY_NOT_FOUND` instead of
  returning `false`. If the Custom Tab launch fails after the capability
  check, `openUrlInApp` opens the plugin's own `WebViewActivity` and reports
  success, so Decaid's system-browser fallback does not run on that path.
  This is accepted; no native handling is added for it.
- Desktop platforms report `inAppBrowserView` unsupported and go straight to
  the system browser.

Focused test: `test/unit/skin_feature/skin_in_app_browser_test.dart`.

## Keeping Notes Fresh

Add protocol compatibility rules, API versioning decisions, and endpoint design rationale. Prune when specs are updated.

## Data Sync Invariants

- Sync phase success is derived from requested section semantics, not transport status alone.
- Existing direct `pull.<section>` and `push.<section>` paths are compatibility surfaces; semantic phase data is additive under `phases`.
- Pull, push, and two-way may omit sections; omission means all locally registered sections. Explicit empty lists are invalid in every mode. Missing requested archive or import sections prevent completion.
- Legacy HTTP `200` import bodies with embedded errors are partial or failed according to section progress.
- Two-way push requires a complete pull unless `continueOnPullFailure: true` is explicitly requested.
- Skipped push is represented as a `skipped` phase, and partial section processing is not transactional.

## Bounded Backup Streaming (issue #555)

The backup pipeline streams data end to end; peak memory scales with one page
of records and one JSON record, never with backup size. Rationale and traps:

- **ZIP export keeps the custom streaming writer because `archive`'s encoder
  buffers compressed entries.** Import uses `archive`'s file-backed
  `InputFileStream` / `ZipDecoder` path. Each selected `ArchiveFile` writes to
  one bounded temporary JSON file through `OutputFileStream`; size and CRC are
  verified before incremental parsing, and the file is deleted before the next
  entry. New exports remain byte-compatible with `ZipDecoder`, and old
  `ZipEncoder` backups still import.
- **JSON is parsed with a real incremental parser**
  (`util/incremental_json_parser.dart`): a token-level state machine that
  yields complete values at a configured depth (1 for array sections, 3 for
  the KV `namespaces` map, 0 for singletons), handles strings/escapes/UTF-8
  boundaries, and throws on truncation, trailing garbage, and bad tokens.
  Import first validates every selected section without mutation, then runs
  the record imports. Malformed JSON returns `400` without importing any
  section; valid JSON with individually invalid records keeps per-record error
  accounting.
- **Sections stream records** via injected page functions (keyset cursors for
  shots/steams on `(timestamp, id)`, beans/grinders on `(createdAt, id)`;
  profile ids and KV keys are small, documented exceptions). Storage
  interfaces are unchanged; `BackupDataSources` carries the DB-backed page
  functions from `main.dart`, and tests inject instrumented paging seams.
- **Shots are mapped, encoded and compressed on a worker isolate**
  (`encodeShotRows` in `services/database/shot_export_encoder.dart`), 20 rows
  at a time with two pages in progress. Pages are read and written in order,
  so only the encoding overlaps. More workers gained little on a Mac and would
  compete with the UI, Bluetooth and plugins on a tablet. A shot is roughly 340 KB of JSON, so doing this for a 200-shot
  page on the main isolate blocked it for 12 to 18 seconds on a Teclast tablet
  and dropped the Bluetooth connections. Send the database rows to the worker,
  not mapped `ShotRecord`s: strings are shared between isolates, while a mapped
  shot's snapshots would be copied on the main isolate.
- **Each shot is a `DeflatedSegment`**: raw deflate data that ends with a sync
  flush instead of a final block, so segments can be appended to one ZIP entry.
  `ZipEntrySink.writeDeflated` flushes and drops its own compressor first,
  because later data must not refer back across an inserted segment, and
  combines the CRCs without reading the data again. The result is an ordinary
  deflate entry.
- **Limits** are centralized in `data_transfer_limits.dart` and injectable
  for tests: request body 2 GiB, entry count 4096, per-entry uncompressed
  1 GiB, total uncompressed 2 GiB, metadata 64 KiB, per-record 64 MiB, ZIP
  header fields 256 B/64 KiB/64 KiB, sync request 1 MiB, target response
  8 MiB; import request bodies have a 30 s idle timeout and sync command bodies
  have a 30 s read deadline; transfer timeouts are 10 s connection (TCP
  establishment only) / 30 s idle /
  10 min deadline per phase covering the NETWORK stages only (upload/
  download + response); local export and the pull-side import run to
  completion and report their actual results. Timeouts abort the request
  at the transport level via `http.AbortableRequest` /
  `AbortableStreamedRequest`: a timed-out pull is cut off even before
  headers (while the target is still generating its export) and never
  starts its import; a timed-out push aborts its upload so a push still
  uploading cannot complete remotely. The push body is fed with
  `sink.addStream`, which pauses the file read while the transport is
  backpressured (the archive is never read ahead of the network); the
  sink closes only after the file is fully read (`addStream` does not
  forward the source's done event). Once the archive is fully uploaded
  the remote outcome is unknowable and the phase reports reason
  `timeout_unknown` rather than claiming the push did not happen. The
  completed export archive is also bounded by the 2 GiB import request
  limit, and per-record caps are measured in UTF-8 bytes. All are below
  ZIP64 thresholds so Zip64 can be rejected outright.
- **Temp files**: every operation owns one unique temp directory
  (`util/temp_archive_files.dart`), deleted in `finally` or on stream
  cancel/done. Native export defers cleanup (grace timer) because the OS
  share sheet reads the file asynchronously.
- **Native share anchors**: full backup, recovery package, and import Share
  Report resolve their initiating widget's bounds immediately before the mobile
  share call, not before asynchronous file preparation. Desktop save dialogs do
  not resolve geometry. An unmounted or offscreen action fails without a fallback
  anchor: archive delivery cleans up and propagates to the existing UI error
  handler; Share Report uses its existing error handler. Mounted views show the
  error; disposed views suppress UI updates. Native iPad presentation still
  requires hardware verification, including resize during preparation.
- **Legacy compatibility**: entry names, JSON shapes (including
  `store.json`'s `namespaces` wrapper and beans' embedded `batches`),
  `metadata.json` semantics, conflict strategies, selected-section behavior,
  platform warnings, atomic export, non-transactional section isolation, and
  `200`/`207`/`400` + sync phase semantics are unchanged.

## Workflow PUT Queue

`PUT /api/v1/workflow` operations are serialized through one queue owned by
`WorkflowHandler`. One HTTP request is exactly one handler queue entry. The handler
reads the workflow base when that entry reaches execution, then applies only that
request's deep merge. Machine side effects from workflow PUTs, profile sync, Bengle
workflow bridges, and other callers share the `De1Controller` governor: one active
DE1 operation plus at most 32 pending operations. Pending rinse, steam, and hot-water
workflow setting writes coalesce by setting group; the displaced caller receives
`409 Conflict`, while unrelated and imperative writes remain FIFO. A failure must
not poison either queue tail.
Request bodies are read with a 30-second timeout before their queued operation
executes; body-read failures are observed immediately and do not poison the queue.
The body stream subscription is cancelled on completion, error, size rejection, or
timeout so expired readers cannot outlive admission accounting.
Admission is limited to 1 MiB per body and eight active or queued requests. A request
that waits 30 seconds for execution returns `503` and its queued mutation is skipped.

Direct machine writes complete before controller workflow state is committed. The
handler commits with a controller revision check; if another workflow source changes
the controller during device I/O, the request rebases its merge and repeats the
required writes before retrying the commit. A machine-write failure returns `500` and
leaves controller workflow state unchanged; multi-step device writes may still be
partially applied, so a retry re-attempts the requested settings. `WorkflowDeviceSync`
remains the owner of asynchronous profile upload after controller changes.

### Device-Write Retry and Machine Replacement

`De1Controller.runDeviceWrite()` is the single serialized boundary for imperative
DE1 operations. It captures the connection generation and physical-machine identity
when admitted. Imperative operations never replay: a generation change before or
during execution fails the operation after any in-flight native write settles.

Only `runReplaceableDeviceWrite()` operations for rinse, steam, and hot-water
workflow settings may reconcile once after a disconnect. Reconciliation waits up to
`ConnectionTimings.machineReplacementTimeout` (10 s), then requires the replacement
to have the same physical identity and its startup initialization to settle. Identity
uses the machine serial number when available and otherwise the device ID. A different
machine is rejected rather than receiving stale work. If the same machine does not
return within the bound, the handler returns `503 Machine unavailable`.

Caller cancellation or timeout does not release an active physical operation. The
governor advances only after that operation actually settles. Firmware upload uses
the same serialized boundary for its full duration; firmware cancellation remains a
direct command.

### REST Route Serialization Audit

Mutating machine routes in `de1handler.dart` route physical writes through the DE1
governor. Ordinary REST machine mutations enter as imperative operations; workflow
updates use replaceable setting groups. Bodies are parsed before admission and
controller streams are published only after the grouped write succeeds. The idle
safety path is the exception documented below:

- `PUT /api/v1/workflow` (workflow handler, device writes via `updateWorkflowSettings`)
- `POST /api/v1/machine/profile`
- `POST /api/v1/machine/shotSettings`
- `POST /api/v1/machine/settings` (all fields, one entry)
- `POST /api/v1/machine/settings/advanced`
- `DELETE /api/v1/machine/settings/reset` (complete reset, one entry)
- `POST /api/v1/machine/calibration`
- `POST /api/v1/machine/waterLevels`
- `PUT /api/v1/machine/cupWarmer`, `PUT /api/v1/machine/ledStrip`,
  `POST /api/v1/machine/ledStrip/preview`,
  `POST /api/v1/machine/ledStrip/preview/clear`,
  `POST /api/v1/machine/ledStrip/commit`, `POST /api/v1/machine/ledStrip/reset`

Every endpoint above can return `503` when the 32-entry pending queue is full and
`400` for malformed JSON bodies
(machine settings, advanced, calibration, waterLevels, cupWarmer, ledStrip,
preview, profile, and shot settings parse their complete body before reserving a queue entry).
Machine-write failures otherwise map to `500`.

Documented bypasses:

- `PUT /api/v1/machine/state/<newState>` routes non-idle requests through the governor.
  Only `idle` bypasses it so stop remains serviceable behind saturated or stalled work.
- Raw low-level MMR commands via `/ws/v1/machine/raw`: intentionally unqueued (see
  the machine WebSocket re-bind section); a delayed raw read/write could be stale.
- Diagnostic UI commands remain intentionally unqueued.

### Machine Disconnect Simulation (debug only)

`MockDe1.simulateDisconnect()` emits a disconnected connection state explicitly; it
does not schedule a reconnect. It is exposed only through the simulate-mode
`POST /api/v1/debug/machine/disconnect` route (via `DebugHandler`), mirroring the
scale debug commands. Writing `heaterPh2Timeout` is an ordinary MMR write on
`MockDe1`; on real hardware Decaid treats it as an ordinary MMR write — no reset
behavior is documented.

### Status Codes

| Code | Meaning |
|------|---------|
| 200 | Workflow updated and committed |
| 400 | Malformed or invalid JSON |
| 408 | Client did not finish sending the body within the timeout |
| 409 | A pending replaceable workflow setting write was superseded by a newer value |
| 413 | Body exceeds 1 MiB limit |
| 429 | Admission capacity full (8 active or queued requests) |
| 500 | A required direct machine write failed, or no machine was ever connected |
| 503 | Mutation timed out waiting for its execution turn, the 32-entry DE1 pending queue is full, or the same machine did not return within the bounded wait for a replaceable workflow write |

## Device inventory and connected-scale metadata

- `GET /api/v1/devices` and `/ws/v1/devices` are inventory-only surfaces. They must not include connection-scoped metadata such as `deviceInfo`, `firmwareVersion`, or `batteryLevel`.
- Metadata refreshes do not emit inventory updates. Do not add a metadata WebSocket until a concrete live-update need exists.
- `GET /api/v1/scale/info` reports only the currently connected scale. Disconnected requests return `503`; a connected scale with unknown metadata returns `{}`. `firmwareVersion` is optional and opaque.
- Keep connected-scale metadata separate from remembered-device inventory state; use the scale-info endpoint for it.

## Skin Shot Publication (issue #1351)

`POST /api/v1/account/shots/share` replaces the rejected #1352 design, which
gave skin tokens `account:proxy:write`. Remembered consent is keyed by caller,
not by operation, so widening the skin token would have turned every past
"Allow" into silent permission to publish. The skin proxy stays read-only.

- `ShotPublicationService` is the single fixed execution path for both the
  HTTP handler and the embedded host bridge. `DecentProxyService.publishShot`
  builds the fixed `support/api/shot_share?action=share&sn=&id=` request and
  sends it through the same linked, auth-valid and generation-fenced path as
  the proxy, skipping `_requireConsent` (publication authorization is the
  operation-specific consent). One attempt, no retry. A 200 requires a
  validated non-null `https://decentespresso.com/shot/<serial>/<shot id>` URL
  with no dot or consecutive-dot path segments and valid serial/shot-id
  bounds; an upstream 2xx with a missing, null, malformed or untrusted link is
  `502 outcome_unknown` explaining the shot may already be public. Neither the
  untrusted value nor the link is echoed or logged. The plain-text and
  `{"url": ...}` upstream encodings remain accepted.
- The HTTP route is confirmation-only. It never consults or stores a
  persistent grant and trusts no page-supplied header or nonce;
  `X-Decent-Skin-Context` and its CORS entry were removed. The previous
  design's switch nonce was page-readable JavaScript, so it could not prove
  the request came from the live embedded frame. The handler rejects
  malformed UTF-8 JSON bodies as `400 invalid_request` while the shared
  `RequestBodyReadException` paths still escape to the common 408/413
  middleware. The `shareShot` helper keeps the HTTP status when an old or
  unsupported endpoint answers without JSON, so the example can distinguish
  unsupported 404/405 from `404 shot_not_found` without retrying or falling
  back.
- Persistent permission is only offered through the native WebView message
  bridge (`SkinPublicationBridge`), which must supply native origin and
  main-frame provenance. Pinned plugin facts: Android uses
  `androidx.webkit.WebViewCompat.WebMessageListener.onPostMessage` with native
  `sourceOrigin`/`isMainFrame` and needs the runtime
  `WebViewFeature.WEB_MESSAGE_LISTENER` guard; iOS/macOS in the pinned
  `flutter_inappwebview` fork build `onPostMessage` from
  `WKScriptMessage.frameInfo`; Windows implements the listener in JavaScript
  and the Linux package is a no-op stub, so both are treated as unavailable
  (confirmation-only). The plugin's JavaScript `callHandler` bridge is not
  used: Android computes its origin/frame metadata in page JavaScript.
- The bridge requires `isMainFrame == true`, exactly
  `http://localhost:<skin port>` as native origin, a live `SkinView` session
  (mounted view, current controller attempt, current document/navigation
  generation and trusted main-frame URI), and an active serving view whose
  port, serving generation and hosted installation match. `SkinView` does not
  force plugin scripts main-frame only: that global setting also governs
  unrelated plugin scripts, and provenance comes from the native listener's
  own `sourceOrigin` and `isMainFrame` metadata plus the native message codec.
  For publication-enabled views on provenance-capable platforms, the plugin's
  initial URL request is withheld until the native listener registration
  settles and the skin document is loaded explicitly only while that
  controller attempt is still current; a registration failure still loads the
  skin once so the confirmation-only HTTP path remains available, and no-host
  or unsupported views keep the plugin's initial request.
  `onLoadStart` captures the document generation and a synchronous host
  snapshot (skin key, port, serving generation, installation id) before any
  async host setup; the `onLoadStop` commit binds only when that generation and
  served installation are unchanged at completion, so a same-URL reload,
  content-process termination or installation replacement while the commit is
  awaiting cannot reauthorize the old bytes. The page supplies only
  `{serial, shotId}` (plus a correlation id); the reply carries the same
  `{status, body}` shape as HTTP.
- `ShotPublicationAuthorizer` accepts only `skin:` callers and ignores
  `--trust-consent` / `--trust-all-consent`. It returns a single-use
  `ShotPublicationAuthorization` recording the operation, account id and
  generation, HTTP token or live host view/session, installation and grant
  generation. The proxy claims it once and re-checks it synchronously
  immediately before the upstream send, after any credential read or OAuth
  renewal awaits (`stillAllowed` plus the new `beforeDispatch`/`onDispatch`
  hooks in `DecentAccountService` and `DecentOAuthSessionProvider`). The
  minted authorization records the account and grant generations that the
  awaited `_requireUnchanged` check verified, not freshly read values, and
  that check re-reads the grant generation after its awaits, so a revocation
  that lands while a required future is pending refuses instead of being
  absorbed into a new approval. Invalidated pre-send gives
  `409 authorization_changed` with zero upstream calls and no retry or HTTP
  fallback. Once dispatch starts the guard no longer changes the outcome; a
  lost post-send result is `502 outcome_unknown`.
- `ShotPublicationGrantStore` keeps grants under its own credential-store key
  (`shot_publication_grants`), keyed by skin key, host installation id and
  `DecentAccountService.currentAccountId` (OAuth `accountId` or normalized
  legacy email). Records without an installation id are dropped, so upgrades
  (including `account_proxy_consent` and pre-fix grant shapes) start with no
  grants and no consent reset. The installation id lives in the host-owned
  hidden file `.rea_installation_id` inside the installed skin directory
  (never in public skin JSON or `.rea_metadata.json`, and never accepted from
  an install source): the host strips that reserved name at any depth from a
  staged package, regular file or symlink, even when no new identity is
  allocated, and the main skin server answers `404` for it on any path case
  or nesting (redirect-only alias and entry listeners never serve files). It
  is removed and persisted before a replacement becomes visible and rotated on
  every successful install/replace/repair; existing managed installs receive
  one on first host need after upgrade. Removal drops the id and prunes
  grants. Detached/local packages without host metadata stay
  confirmation-only. The main skin server and the cross-skin asset API answer
  `404` for the marker at any path case or nesting; redirect-only alias and
  entry listeners never serve files.
  `DecentAccountService.accountBindingChanges`
  emits synchronously on login/link, unlink, replacement, return and rejected
  sessions, and revocation disables the affected grants in-process before
  awaiting persistence. A failed revoke keeps the row visible with a retry
  warning; until retry succeeds, a restart is not guaranteed to observe the
  revoke, but no current request can use the disabled grant.
  Account-binding clearing confirms the durable result in both directions:
  after `delete` the record is read back, and a delete that returns normally
  while leaving the record is treated as unconfirmed and replaced with an
  empty list whose read-back is also confirmed. `clear()` returns `confirmed`
  together with the affected grant records read from the stored record, or
  the pre-clear in-memory snapshot flagged `affectedUnknown` when the record
  itself cannot be read. The in-memory cache is emptied synchronously before
  the await, and no durable success is reported when delete, overwrite or
  read-back cannot be confirmed. A transient failure is recovered by normal
  sign-in cleanup.
  `bindShotPublicationGrantLifecycle` in `lib/main.dart` is the shared
  account-binding and installation-reconciliation hookup used by production
  and the lifecycle test; it handles every outcome without an uncaught async
  error. A confirmed clear leaves the ordinary skin installation markers
  untouched. If and only if a durable clear cannot be confirmed and affected
  grant records are known, it revokes the existing host-owned
  `.rea_installation_id` marker of every affected managed skin (active or
  inactive) through `WebUIStorage.revokePublicationInstallationIdentity`.
  That runs under the existing `_serializeSkinDestination` lock, reads the raw
  on-disk marker rather than the suspended publication map, deletes it only
  when it still equals the granted installation id, and leaves ungranted or
  already-replaced markers alone. The next publication preparation lazily
  assigns a fresh identity, so surviving stale grant bytes no longer match;
  assets, paths, read consent, login/unlink and ordinary identity are
  unchanged. The real managed-installation lifecycle test (two granted skins,
  one inactive, plus an ungranted control; unlink, restart, normal OAuth
  return and restart on the same account) shows the unconfirmed clear revoking
  both granted markers while keeping the control, stale grant bytes still
  present, the returned bridge request denied with a new prompt and zero
  additional share POSTs, and renewed opt-in plus later restarts publishing
  with the fresh identity while read consent and assets stay unchanged. An
  unreadable grant record fails closed for the affected scope without a broad
  marker reset. Marker revocation failures and grant reconciliation errors
  are caught and logged; an unconfirmed clear whose marker deletion also fails
  (both backings unavailable) is logged as unconfirmed, never as success, and
  leaves the stale marker for a later retry that re-checks the raw marker. The
  replacement control passes: replacing the account under the same failure
  prompts and answers 403 with no new share request. Reconciliation runs only
  when the active installation map is non-empty, so the startup subscription
  made before `WebUIStorage` finishes scanning cannot prune persisted grants
  against an empty map.
- `extensionManagementAuthMiddleware` strips any `Authorization` header that
  carries a host token before handlers run, so the share route resolves its
  bearer in `shotPublicationAuthMiddleware`, which sits before it in
  `buildWebServerHandler` and stores the token and caller in the request
  context. A handler that reads the header itself always sees none.
- Upstream facts verified in the original PR on 2026-12-18 (to re-verify
  live with an authorized disposable shot): success is 200 with `url`
  (`https://decentespresso.com/shot/<serial>/<server ts>`), sharing an
  already-shared shot answers 200 with the same URL, and an unknown id
  answers 404. Decaid validates and relays the upstream URL rather than
  building one.

Focused tests: `test/api/shot_publication_spec_test.dart`,
`test/services/account/shot_publication_*_test.dart`,
`test/services/account/decent_proxy_publish_shot_test.dart`,
`test/unit/skin_feature/skin_publication_bridge_test.dart`,
`test/webserver/shot_publication_handler_test.dart`,
`test/webui_support/shot_publication_installation_test.dart`,
`test/account/shot_publication_*_test.dart`.
