# API Reference

Scale REST command failures preserve the existing HTTP 500 response and `error`
message. Plugin Scale failures additionally include `code`; unsupported optional
operations use `unsupported_operation`. Native timer no-op behavior is unchanged.
The four tare/timer 500 responses share the OpenAPI `ScaleCommandError` schema.

Decaid exposes REST and WebSocket APIs on port 8080. Full OpenAPI specs are in [`assets/api/rest_v1.yml`](../assets/api/rest_v1.yml) and [`assets/api/websocket_v1.yml`](../assets/api/websocket_v1.yml). Interactive docs are available at port 4001 when the app is running.

`GET /api/v1/manifest` returns this compact documentation discovery manifest:

```json
{"api":"v1","docs":{"port":4001,"viewer":"/","openapi":"/rest_v1.yml","asyncapi":"/websocket_v1.yml"}}
```

The `viewer`, `openapi`, and `asyncapi` paths use the same host as the API request with the manifest's `docs.port` (4001), not port 8080; the manifest does not guarantee that the separate docs listener is available. For example, reconstruct `http://decaid.local:4001/rest_v1.yml` or `http://decaid.local:4001/websocket_v1.yml` from the manifest. The viewer then sends its own API calls to the host it was served from rather than to the `localhost` default the shipped spec carries, so a browser on another machine addresses the device. An unmatched API route returns JSON with `error: "Route not found"` and a `hint` naming the same-host docs port and the viewer/OpenAPI/AsyncAPI paths.

For skin development, see [`doc/Skins.md`](Skins.md). For plugin development, see [`doc/Plugins.md`](Plugins.md).

GitHub personal access tokens are stored in platform secure storage and are not
part of the REST API or data exports. Android uses a dedicated secure-storage
preferences file excluded from both cloud backup and device transfer; other
application preferences remain eligible for backup. iOS uses a non-synchronizing,
this-device-only keychain item. macOS stores the token in an encrypted file named
`github_pat_secure_storage_v1.dat` in Application Support, using a device- and
purpose-separated key; temporary and final files have mode 0600 from creation.
An absent file means no PAT is configured. A corrupt or unreadable file blocks
GitHub requests rather than falling back to another identity; native Advanced
Settings offers explicit replacement or removal. No macOS keychain entitlement
is required.

External sensor IDs in REST and WebSocket paths are opaque URI path
components. Clients percent-encode them once; the host decodes them once at
the sensor route boundary. This preserves literal reserved characters,
Unicode, plus signs, and percent-bearing IDs. Invalid UTF-8 receives `400` at
the HTTP boundary. Host-assigned UUID resource IDs keep their existing route
contracts.

The #809 work-in-progress manifest schema includes `transport.ble`, Scale
capabilities, and BLE matchers. Public non-BLE Scale registration is implemented;
runtime BLE binding and full API acceptance remain incomplete. See
[the active design](plans/issue-809-design.md). This stage
adds no routes or WebSocket messages.

---

## Admission control

Decaid rejects excess local API work rather than queueing it. `/api/` requests
allow 128 concurrent globally and 32 per client, with fixed one-second accepted
request limits of 1024 globally and 256 per client. Per-client rejection is `429`;
global rejection is `503`. Both include `Retry-After: 1`. `OPTIONS`, static/WebUI,
and `/ws/` requests do not use these API slots.

WebSocket admission is separate: 128 open connections globally, 32 per client,
and one-second upgrade limits of 128 globally and 32 per client. Rejected upgrades
use the same `429`/`503` and `Retry-After: 1` contract. Closing a socket releases its
connection slot.

Endpoints that buffer request bodies enforce byte and read-time limits. Small
control payloads use 64 KiB and 10 seconds, ordinary JSON payloads use 1 MiB and
30 seconds. Oversized bodies return `413`; bodies that miss their read deadline
return `408`. Firmware, workflow, and data-transfer endpoints retain their
documented limits.

---

## Decent account authentication

The Decent account is linked through browser sign-in: Authorization Code with
PKCE S256 in the system browser, `client_id` `decaid`, and an exact registered
callback. Decaid never receives the account password. Mobile uses the
reverse-domain scheme `com.decentespresso.decaid:/oauth2redirect`; interactive
desktop uses a dedicated IPv4 loopback listener on
`http://127.0.0.1:8721/callback`, which is closed on completion, cancellation,
timeout or disposal and is not the LAN REST/WebSocket server. An occupied port
fails with retry guidance instead of changing the registered port.

Three credentials exist and must not be conflated:

| Credential | Used for | Visible to clients |
|---|---|---|
| Local `extensions:manage` bearer | Decaid's own REST/WebSocket API on port 8080 | Yes, as documented per operation |
| Decent session access/refresh token | Decaid's outbound HTTPS calls to `decentespresso.com` | Never |
| Legacy Basic credential | Outbound calls for an account not yet migrated | Never |

Outbound account calls use `Authorization: Bearer` with the stored access
token, refreshed proactively and on a coordinated 401; an account not yet
migrated keeps using its stored legacy credential until an explicit and
successful migration. Credentials are restricted to the approved HTTPS origin
and are not forwarded across redirects. Session tokens, codes and PKCE
verifiers are never sent to skins, plugins, local REST routes, Decaid data
exports, logs, diagnostics or telemetry.

On macOS, OAuth uses an isolated AES-GCM encrypted file,
`decaid_account_oauth_v1.dat`, in Application Support, following the existing
macOS credential-storage approach. Its machine- and purpose-separated key and
mode-0600 atomic writes keep it separate from legacy credentials and GitHub
PATs; no Keychain capability or signing profile is required. This is not
Keychain-equivalent protection: machine identifiers are not secrets, and OS
backups may contain the encrypted file. Previous macOS Keychain OAuth sessions
must be linked again; those Keychain items are neither imported nor deleted.
Other platforms retain their existing OAuth storage. If session persistence
fails, the UI reports that Decaid could not securely save the sign-in; logs
contain only the session error category, not credentials or exception payloads.

Browser sign-in is this build's account link flow, enabled by a source-level
switch that no dart-define, environment override or runtime setting can flip.
The switch does not make the feature a published release. Earlier candidates
have operator-observed Android sign-in, unlink and a fresh prompt, and macOS
legacy-account migration, website logout and passkey sign-in. These observations
do not verify later UI changes, every platform, refresh-enabled redirect
registrations or the #1351 combined integration. Candidate-specific verification
and independent review remain required; local redirect declarations alone do
not prove server registration.

Session management is not exposed locally. There is no REST or WebSocket route
to read a token, start or complete a browser authorization, or revoke a
session, so no auth redirect reaches a client: callbacks are handled only by
the OS authentication session or the dedicated loopback listener. Unlink and
reauthentication are native UI actions; unlink clears local state even while
offline and never depends on a server reply. Verified feedback and app-log
sharing re-check the live account identity immediately before dispatch, so an
unlinked, superseded or switched account cannot inherit the previous identity.

Unlink does not automatically open a browser or change the website session.
After successful unlink, the account page offers **Sign out of Decent website**
as a separate, optional action. It opens the site's logout page; Decaid cannot
confirm the browser's cookie state. A failed unlink offers retry instead. The
next Decaid link still requires fresh authentication through the existing website
reset/login flow, so leaving the website signed in at unlink does not permit
silent reuse of that session on the next link.

Existing signed-in password-based accounts receive one native notification with
an **Update sign-in** action opening the account page's migration card. The
notification never starts authentication itself. Reading it preserves read
status across restarts; migration or unlink removes it. OAuth accounts and
accounts that are not signed in do not receive the nudge.

### Publishing a shot

`POST /api/v1/account/shots/share` with `{"serial": "...", "shotId": "..."}`
makes one shot that is already uploaded to the linked account public on
decentespresso.com and answers `{"shared": true, "url": ...}`. A 200 carries
a validated, non-null public Decent shot URL on `https://decentespresso.com`
under `/shot/<serial>/<shot id>`; if the upstream 2xx response has a missing,
malformed or untrusted link, the result is `502 outcome_unknown` explaining
that the shot may already be public, never a null link and never an automatic
retry or fallback. Decaid builds the upstream request itself; the caller
cannot choose a path, method, action or body, and unsharing and chart images
are not exposed. The body is limited to 1,024 bytes with a 10-second read
timeout (shared 413/408 responses). Only the skin token injected into served
skin pages may call it. API-client and plugin tokens get 403 `not_permitted`.

Publication has its own authorization, separate from account access consent:
remembered consent and `--trust-consent` / `--trust-all-consent` never
authorize it. Every request to this HTTP route shows a native confirmation
that names the skin and the shot and warns that the shot becomes public; the
route is confirmation-only and never accepts a page-supplied header as host
authority. Inside the embedded skin view, `window.decentApp.shareShot` posts
the request through the native WebView message bridge instead; only there can
the user choose **Always allow**, a persistent grant bound to the host-owned
skin installation identity and the linked account. Grants are listed and
revoked on the account page under **Shot publishing**, are cleared on unlink
and account changes, are pruned when the skin is removed or replaced, and
never move to another installation, skin or account. Persistent permission is
unavailable on platforms where the WebView cannot prove native main-frame
origin (Windows, Linux, Android WebViews without `WEB_MESSAGE_LISTENER`) and
for local packages without host metadata; those stay confirmation-only. One
confirmation may be pending at a time (`429 busy`), a denial starts a 10-second
cooldown, a headless install answers `503 confirmation_unavailable`, and an
account, token, serving-view, installation or grant change before dispatch
answers `409 authorization_changed` with no upstream call. A failed upstream
request is never retried: `502 outcome_unknown` means the shot may already be
public. See `assets/api/rest_v1.yml` for every status.

---

## Extension management authorization

Routes that install, update, configure, enable, disable or remove plugins and
skins, choose the default skin, or start and stop the skin server are open to
any client that can reach the API, by default. Decaid ships with **Settings →
Security → "Require authorization for extension management" OFF**, which is
compatibility mode: those operations behave as they did before decaid#1031,
including requests from other devices on the LAN (Home Assistant, MCP
clients), skins such as Streamline, and plugins calling the API with `fetch` for
their own settings, enabled state or removal. Every other plugin route, every
skin route above, and a `POST /api/v1/settings` body holding `webUiPath`,
`defaultSkinId` or `automaticUpdateCheck` are refused to a plugin's `fetch` in
both modes, and `host.transport` cannot open raw `tcp` or `tls` to the API port
(see `doc/Plugins.md#http-requests`). A stale, revoked or wrong-scope
`Authorization` header makes no difference there either.

Turning the setting ON puts the decaid#1031 scoped-token policy in front of the
same operations: each then needs `Authorization: Bearer <token>` with the scope
`extensions:manage`, or an approved `manage.extensions` plugin calling
`host.localApi` in process. There is no loopback, update-check or
`automaticUpdateCheck` exception in either mode.

While protection is ON the same token is also required for the
[privileged machine routes](#privileged-machine-routes) (raw machine access,
firmware, calibration and advanced machine settings). The rest of the API is
unchanged (general API authentication is tracked in #1135). Both modes run the same
handlers with the same validation, manifest checks, pending-update rules,
rollback and secure-value handling, so the setting changes authorization only.
Replacing an installed plugin is the one place where holding the credential
changes the outcome in both modes; see
[Replacing an installed plugin](#replacing-an-installed-plugin).

The OpenAPI spec lists both security alternatives on each of these operations
(`{}` and `extensionsManage`), so a generated client treats the token as
optional, and each operation describes the requirement as conditional on
protection being ON. The WebUI & Skins and Plugins route tables below mark them
in a Token column.

| Method | Route |
|---|---|
| POST | `/api/v1/plugins/install` |
| POST | `/api/v1/plugins/install/github-release` |
| POST | `/api/v1/plugins/install/github-branch` |
| POST | `/api/v1/plugins/update` |
| POST | `/api/v1/plugins/:id/settings` |
| PUT | `/api/v1/plugins/:id/source` |
| PUT | `/api/v1/plugins/:id/machine-control` |
| POST | `/api/v1/plugins/:id/enable` |
| POST | `/api/v1/plugins/:id/disable` |
| POST | `/api/v1/plugins/:id/update/approve` |
| DELETE | `/api/v1/plugins/:id` |
| PUT | `/api/v1/webui/skins/default` |
| POST | `/api/v1/webui/skins/install/github-release` |
| POST | `/api/v1/webui/skins/install/github-branch` |
| POST | `/api/v1/webui/skins/install/url` |
| POST | `/api/v1/webui/skins/update` |
| DELETE | `/api/v1/webui/skins/:id` |
| POST | `/api/v1/webui/server/start` |
| POST | `/api/v1/webui/server/stop` |

### Privileged machine routes

These routes can rewrite machine firmware, calibration or low-level settings, or
send arbitrary bytes to the machine. While protection is ON each needs the same
`extensions:manage` bearer as the routes above and answers 401/403 like them;
while protection is OFF they need no credential, so existing LAN clients keep
working:

| Method | Route |
|---|---|
| GET (WebSocket upgrade) | `/ws/v1/machine/raw` |
| POST | `/api/v1/machine/firmware` |
| POST | `/api/v1/machine/firmware/apply` |
| DELETE | `/api/v1/machine/firmware` |
| POST | `/api/v1/machine/calibration` |
| PUT | `/api/v1/machine/calibration/:target` |
| PUT | `/api/v1/machine/scaleCalibration` |
| POST | `/api/v1/machine/settings/advanced` |
| DELETE | `/api/v1/machine/settings/reset` |

A skin page has no `extensions:manage` token, so with protection ON a skin's
calibration, advanced-settings and firmware screens answer 401; use the native
settings or a client holding a token. Browsers cannot send a bearer on a
WebSocket upgrade, so with protection ON the raw socket is for native clients
only.

`POST /api/v1/data/sync` with `mode` `push` or `two_way` sends this device's
data to the `target` the request names, so while protection is ON it needs the
same token and is refused with 401/403 before any network request; a `pull`
keeps the body rules below. The rest of the API stays open to LAN clients in
both modes; general REST and WebSocket authentication is tracked in #1135.

Two more routes are gated by what the body contains, and only while protection
is ON:

- `POST /api/v1/settings` needs the token when the body contains `webUiPath`,
  sets `defaultSkinId` to a skin other than the current default, or sets
  `automaticUpdateCheck` to `true` while it is off (automatic checks install
  plugin and skin updates, like `POST /api/v1/plugins/update` and
  `POST /api/v1/webui/skins/update`). Such a body is refused with 401 or 403
  before any key is applied. In compatibility mode no token is needed for any
  of them, and in both modes values already in effect, turning
  `automaticUpdateCheck` off, and every other key need none.
- `POST /api/v1/data/import` and a pulling `POST /api/v1/data/sync` (`pull`, or
  the pull phase of `two_way`) import everything else without a token, but skip
  a `defaultSkinId` that differs from the current one and an
  `automaticUpdateCheck: true` while automatic updates are off, reporting each
  as a warning in the `settings` section result. Restoring a backup or syncing
  therefore cannot change the default skin or turn on automatic updates while
  protection is ON unless the request is authorized; with protection OFF both
  apply without a token.

Read routes (`GET`), plugin-defined endpoints (`/api/v1/plugins/:id/:endpoint`,
`/ws/v1/plugins/:id/:endpoint`) and `OPTIONS` are not gated in either mode; that
is the credential gate only, and [browser origins](#browser-origins) still
refuses an untrusted preflight for a guarded path.

While protection is ON, a protected route (including a gated settings body)
answers:

| Status | When | Body |
|---|---|---|
| 401 | No `Authorization` header, or not a bearer (also sends `WWW-Authenticate: Bearer`) | `{"error":"Missing or malformed bearer token"}` |
| 401 | Unknown or revoked token | `{"error":"Invalid token"}` |
| 403 | Known token without `extensions:manage` (for example an `account:proxy` token) | `{"error":"Token is not scoped for extensions:manage"}` |

Each of these bodies also carries a `remedy` string naming the fix: send
`Authorization: Bearer <token>` with an `extensions:manage` token created under
**Settings > Security > API tokens** (**Manage plugins and skins**), or turn
protected mode off in **Settings > Security** on the device. On the deprecated
`GET /api/v1/devices/scan` it names the `POST` form first, which needs no token.
Clients should branch on the status and `error`; the `remedy` text is for
people and may be reworded.

The scope is independent of the account-proxy scopes: an `extensions:manage`
token cannot use `/api/v1/account/proxy/`, and an `account:proxy` token
(including the skin token injected into served skin pages) gets 403 here while
protection is ON. The account proxy keeps its own scopes in both modes.

### Replacing an installed plugin

The `machineControl` grant is independent of permission and secure-setting
approval. Removing the plugin or changing its `plugin.js` **or installation
source** clears the grant, even when the new code is identical or the user
keeps passwords. A version-only update from the same source retains it.
A successful rollback restores the previous grant. Only native Settings
can grant it again. See [Machine control grant](Plugins.md#machine-control-grant).

`PUT /api/v1/plugins/:id/source`, `POST /api/v1/plugins/install/github-release`
and `POST /api/v1/plugins/install/github-branch` can target a plugin that is
already installed: the source write by its path id, the GitHub installs when the
package declares an installed id. Every such replacement, and every update
installed by `POST /api/v1/plugins/update` or
`POST /api/v1/plugins/:id/update/approve`, goes through one review in both
modes:

- **Added permissions** are never granted silently. The request has to carry an
  `extensions:manage` credential (a bearer with that scope or a
  `manage.extensions` plugin via `host.localApi`) and list every added
  permission in `approvePermissions`. A device driver that is new or whose
  type or BLE matcher changed is listed as `driver:<id>` and approved the same
  way. Otherwise it is refused with `409` before anything changes:

  ```json
  {
    "error": "Replacing my.reaplugin adds permissions that need approval: api. Nothing was changed; retry with an extensions:manage credential, or install it from the app's Plugins screen",
    "id": "my.reaplugin",
    "addedPermissions": ["api"],
    "secureSettingsChoiceRequired": false,
    "credentialRequired": true
  }
  ```

  `credentialRequired` is `true` when the request had no credential, so
  resending with `approvePermissions` cannot help; a credentialed client resends
  the same request with `"approvePermissions": ["api"]`. The error names the
  ways that can approve it: a REST install can also be repeated from the app's
  Plugins screen, a source write only with a credential, and an update approval
  also in the Plugins screen.
- **Stored secure settings** stay with the code they were configured for. When
  a plugin holding them gets a different `plugin.js`, or a package from another
  source than the installed copy (another repository or branch, or a release
  install replaced by a branch install or the reverse), the replacement waits
  for an approval that decides what happens to them: the request carries the
  credential and sets `"keepSecureSettings": true` (the new code gets them) or
  `false` (they are cleared before it loads). Without that choice, or without
  the credential, it is refused with `409` and
  `"secureSettingsChoiceRequired": true`; the installed code and its secrets
  stay as they were. Secure settings saved while
  the request waited count too: they are checked again when the files are
  swapped, and a request without a choice is then refused the same way. The
  `200` response reports `"secureSettingsCleared": true` when the swap deleted
  stored secure settings under the approval, whenever they were saved. Keeping
  hands over only the secrets the new manifest still declares as secure
  settings of a matching type; the swap deletes the others and reports them
  the same way.
  Ordinary settings are kept. A manifest that keeps `plugin.js` but no longer
  declares a stored secret as a secure setting of the same type needs the same
  choice. Successful responses include `clearedSettingKeys`, the sorted names
  of removed settings, never their values. An empty array means none were removed.
  If the installed manifest is unreadable, a `409` reports
  `"clearAllSettingsRequired": true`. Repair the manifest or explicitly approve
  deleting **all** settings, including ordinary ones, with an `extensions:manage`
  credential and `"clearAllSettings": true`. A password-only choice is insufficient.
  Also list every requested permission and driver grant in `approvePermissions`
  because the previous grants cannot be verified. Combining a reset with
  `"keepSecureSettings": true` returns `400`.
- `approvePermissions` or `keepSecureSettings` sent without a credential is
  refused with `403`.
- `POST /api/v1/plugins/:id/update/approve` approves the recorded
  `pendingUpdate` and takes a `{"keepSecureSettings": true}` or `false` body,
  which an update with `handsOverSecureSettings` requires (`409` without it).
  Without a credential it is refused with `403` when the update adds
  permissions or the plugin has stored secure settings. Managed approval cannot
  clear all settings. A credentialed request for that reset gets `400`; an
  unreadable manifest requires manual recovery (`409`). Repair the manifest
  or reinstall directly with the approvals described above. If the plugin was
  reinstalled, source-written or removed while the update was being fetched,
  it gets `409` and nothing is installed.
- Update checks never decide on their own: an update that adds permissions or
  would hand stored secure settings to new code is recorded as a
  `pendingUpdate` (`handsOverSecureSettings: true` for the latter).

A write that leaves `plugin.js` and the stored secrets unchanged from the same
source, and a first install of a plugin id, need no review. An id that only
reaches an installed plugin's directory through case or Unicode folding is
refused with `400`, and a new plugin id must use ASCII letters, digits, `.`,
`_` and `-`. A replacement from another source and every source write forget
the plugin's remembered Decent account decision when they are swapped in;
removing the plugin forgets it too. A source write also records the
plugin's provenance as `local_source`, replacing any GitHub record, so update
checks stop tracking the previous repository. See doc/Plugins.md,
"Replacing an installed plugin", for the full lifecycle.

### Browser origins

**Host names (every request).** DNS rebinding needs a DNS name the attacker
controls, so the API port and every skin port (the live skin port, the port 3000
entry point and the alias ports) answer a request only when its raw `Host`
header is one of:

- a numeric IPv4 or IPv6 address (any address, so clients and browsers that use
  an IP keep working), except the unspecified `0.0.0.0` and `::`;
- `localhost` or a name under `.localhost`;
- an mDNS name under `.local`;
- this device's own host name as the operating system reports it
  (`Platform.localHostname`; on Android this is `localhost`, so the name a
  router registers for the tablet, such as `android-xxxx.fritz.box`, is not
  admitted and needs `allowedHostNames`);
- a name in the `allowedHostNames` setting (see [Settings](#settings)).

Any other `Host` is refused with `403` and
`{"error":"This device only answers its IP address, localhost, .local names and the host names in the allowedHostNames setting"}`
plus a `remedy` (use the IP address, `localhost` or a `.local` name, or add the
name under **Settings > Security > Allowed host names** on the device)
before any handler runs, for every method and for WebSocket upgrades, whether or
not the request looks like it came from a browser. Names compare
case-insensitively and without a trailing dot. `Forwarded` and `X-Forwarded-*`
headers never change the host this check sees. A request without a `Host`
header is judged by the listener address, which on the default wildcard bind is
`0.0.0.0` and therefore refused; in-process callers (`host.localApi`) use
`localhost`. Browsers send no Fetch Metadata to a plain-HTTP LAN address, so a
rebound page can make a `fetch` with no `Origin`, `Referer` or `Sec-Fetch-*`;
this rule is what refuses it.

On top of that, every request a browser sends to the API port passes one
admission policy before any handler runs, in both modes and for every route,
including routes added later and plugin-defined routes:

- **Foreign origins are refused.** A request whose `Origin` is not one of the
  device's own origins (the table below) is refused with `403` and
  `{"error":"This API does not accept requests from this browser origin"}`,
  whatever its method. That includes preflights, WebSocket upgrades, `GET`
  requests and the "simple" requests a browser sends without a preflight
  (`text/plain` or form bodies), so a page elsewhere cannot start a shot,
  change settings, write calibration, upload firmware, open
  `/ws/v1/machine/raw` or read exports and logs. A bearer token does not lift
  this refusal.
- **One preflight exception.** An `OPTIONS` preflight from a foreign origin
  whose `Access-Control-Request-Method` targets one of the general data routes
  (`GET /api/v1/data/export`, `GET /api/v1/store/:namespace`, and
  `GET`/`POST`/`DELETE /api/v1/store/:namespace/:key`) is passed on instead of
  refused, as before this policy. It still has to satisfy the browser host
  rule below and gets no CORS grant, so the browser does not send the actual
  request, and the actual request from that origin is refused like any other.
  A preflight reads and writes nothing, so refusing it would protect nothing.
- **CORS is an allowlist.** `Access-Control-Allow-Origin` (with
  `Access-Control-Allow-Credentials` and `Vary: Origin`) is only sent to the
  device's own origins, and only they get a preflight answer. Refusals carry no
  `access-control-*` header.
- **Browser hosts.** A request that carries `Origin`, `Referer` or any
  `Sec-Fetch-*` header is treated as a browser request. It is refused with
  `403` and `{"error":"This API only answers browsers on the device address"}`
  when its numeric `Host` is not loopback or an address currently assigned to
  the device, and when it carries `Forwarded` or any `X-Forwarded-*` header,
  because those would otherwise replace the host the check sees. A host name
  admitted by the rule above passes. For a DNS origin, the name must also
  be explicitly listed in `allowedHostNames` and match the request host.
- **Cross-site requests without an `Origin`.** Browsers omit `Origin` on
  navigations, link prefetches and `<img>`/`<script>` loads. They send
  `Sec-Fetch-Site` only to a potentially trustworthy URL, which for this API
  means a loopback address (`localhost`, `127.0.0.1`, `::1`); see
  **What remains** below for the device's LAN address. A request that carries
  it is refused with `403` and
  `{"error":"This API does not accept browser requests started by another site"}`
  for every method when `Sec-Fetch-Site` is `cross-site` or any unknown value, so
  a page elsewhere cannot trigger a side-effecting `GET` (for example
  `GET /api/v1/devices/scan`) on `localhost` by navigating to it. A `Referer`
  from a foreign page is refused the same way. `same-site` is admitted only
  when the `Referer` belongs to one of the device's own origins on the
  requested address, because the device's other ports share its site; a page
  that sends no referrer
  (`Referrer-Policy: no-referrer`) is refused. A browser that sends a `Referer`
  but no Fetch Metadata is held to the same rule. `none` (a typed URL or
  bookmark) and `same-origin` are admitted. A form or `no-cors` `POST` from a
  page with `Referrer-Policy: no-referrer` still carries `Origin: null`, which is
  refused like any foreign origin. A device page that loads API resources across
  loopback names (`localhost` against `127.0.0.1`) is cross-site to the browser,
  so use the page's own host name for the API.
- **WebSocket upgrades** are checked a second time where every socket is
  accepted (`admittedWebSocketHandler`): an upgrade that carries an `Origin` the
  policy did not admit is refused with `403` even if it reaches a socket handler
  some other way.

Each of these `403` bodies also carries a `remedy` string. None of them can be
lifted by a setting or a token; the fix is where the request comes from:

| `error` | `remedy` says |
|---|---|
| `This API does not accept requests from this browser origin` | Call the API from a page the device serves (a skin, a plugin page or the API docs) on the address the request was sent to; a page on another origin, such as a skin development server, must proxy the API and remove `Origin` |
| `This API only answers browsers on the device address` | Open the page at the device's IP address or `localhost`; a reverse proxy must not add `Forwarded` or `X-Forwarded-*` to browser requests |
| `This API does not accept browser requests started by another site` | Open the URL directly (typed or bookmarked) or from a page the device serves on the same address |

A browser does not show a script the body of a refused WebSocket upgrade; the
`remedy` is visible to `curl` and in the browser's network panel.

API responses carry `Vary: Origin`, so a cache never serves one origin's answer
to another. The two answers that do not depend on the origin lack it: the host
name rule's `403` and the `302` or `403` of the
[built-in page entry](#opening-a-built-in-page-through-a-name). Both are
`no-store`.

**Framing.** Every response on the API port that passes the host name rule
carries
`Content-Security-Policy: frame-ancestors 'self' http://<host>:<port> ...`,
listing the device's own origins on the host the request was sent to (the live
skin page port, the API port and the docs viewer port), so a skin can embed a
plugin's `ui` page in an `<iframe>` but a page elsewhere cannot frame an
API-origin page to trick a click. A policy the route sets itself is kept and
this one added to it. Skin pages and the docs viewer carry
`frame-ancestors 'self'`. A request under an IPv6 literal, which a CSP source
cannot name, or with forwarding headers gets `'self'` only. A refused frame
has no response body; the browser blocks it and logs the CSP violation in its
console. No setting widens the list: open the page directly at the device
address, or frame plugin pages only from a skin on the same host name (not an
IPv6 literal).

Requests without `Origin`, `Referer` and `Sec-Fetch-*` are only subject to the
host name rule: Home Assistant, `curl`, MCP clients, native app code and
`host.localApi` keep working in both modes, by IP address, `localhost`, a
`.local` name, the device's own host name or an allow-listed name, and behind a
forwarding proxy. A native client that sends a `Referer` is a browser request
and is held to the browser rules as well.

**What remains.** The policy is a browser boundary, not authentication:

- Over plain HTTP to a LAN address no browser sends Fetch Metadata, and the
  default referrer policy (`strict-origin-when-cross-origin`) drops the
  `Referer` when an HTTPS page links to an `http` URL. So a link, a
  `location` assignment, a `GET` form or an `<img>` on **any HTTPS site**
  reaches the device's *numeric* address with no `Origin`, `Referer` or
  `Sec-Fetch-*` header, with no special markup needed; an `http` page gets the
  same with `referrerpolicy="no-referrer"`, for example
  `<img referrerpolicy="no-referrer" src="http://192.168.1.5:8080/api/v1/devices/scan">`.
  Such a request is indistinguishable from `curl` or a typed URL and is handled
  as a non-browser client, and the browser does not let the page read the
  response. Reading needs a same-origin page, and a rebound page's origin is
  its DNS name, which the host name rule refuses. Such a navigation can land
  the browser on HTML the API port serves (a plugin's `ui` page, a skin asset
  under `/api/v1/webui/skin-assets/`) with a query string of the other site's
  choosing, so a script injection flaw in a plugin page or a skin is reachable
  without a click. What such a request can still change is limited to
  [side-effecting `GET` routes](#side-effecting-get-routes):
  in protected mode they need an `extensions:manage` credential unless the
  browser rule admitted the request as one of the device's own pages, so a
  blind `GET` gets `401` and changes nothing. In compatibility mode the
  deprecated `GET` forms still run; use their `POST` forms. Plugin-defined
  routes (`/api/v1/plugins/<id>/<endpoint>`) receive the method and decide for
  themselves; a plugin that changes state on `GET` can be triggered blind in
  both modes. Browsers that enforce Private / Local Network Access
  restrictions block or prompt for this request.
- An allow-listed name, the device's own host name and `.local` names are
  trusted not to be under an attacker's control. Only allow-list names served by
  DNS you control.
- A trusted origin has full API control: script running in an installed skin,
  a plugin page or the docs viewer can call every route. A cross-site scripting
  flaw in an installed skin is therefore equivalent to API control; install
  skins and plugins only from sources you trust. The docs viewer loads its
  third-party scripts at pinned versions with Subresource Integrity.
- A non-browser LAN client can still call every route that protected mode does
  not cover. Authentication for the rest of the REST and WebSocket API is
  tracked in #1135.

#### Side-effecting GET routes

These `GET` routes change state, so their `GET` form is deprecated in favour of
a `POST` form that takes the same query parameters:

| Deprecated | Use instead | Effect |
|---|---|---|
| `GET /api/v1/devices/scan` | `POST /api/v1/devices/scan` | Scans, and by default connects the devices it finds |

- **Protected mode:** the `GET` form needs an `extensions:manage` bearer token
  (`401`/`403` as on the extension management routes) unless the browser rule
  admitted the request as coming from one of the device's own pages (an own
  `Origin`, a `Referer` from an own origin, or `Sec-Fetch-Site` `none` or
  `same-origin`). A request with none of those headers, which is what a link
  or an `<img>` on an HTTPS site sends to a LAN address, needs the token. The `POST` form is as open as
  the device's other control routes (`PUT /api/v1/devices/connect`): a browser
  always sends `Origin` on a `POST`, so the browser rule already covers it.
- **Compatibility mode:** the `GET` form still runs for every client, and so
  can still be fired blind by a page elsewhere. Clients should move to `POST`.
- No other host route changes state on `GET`. Reads that do work on the device
  (`GET /api/v1/data/export`, `GET /api/v1/machine/calibration`, which reads the
  machine live) change nothing. The account proxy needs a bearer token.

#### Compatibility

- **DNS names need `.local` or the allowlist.** Every client, browser or not,
  that reaches the device through a DNS name other than `localhost`, a `.local`
  name or the device's own host name (a router DNS record, a hosts file entry,
  a reverse proxy that passes its upstream name as `Host`) gets `403` until the
  name is added to `allowedHostNames`.
- **Browsers:** use a numeric address, `localhost`, or an explicitly listed
  name on both the live skin and API ports. Implicit admission of a `.local`
  name alone does not grant origin trust. The skin entry point (port 3000) and inactive skin alias ports
  redirect an admitted name that resolves to the device to a numeric device
  address: the address the name resolves to on the device, and when the device
  holds several addresses of the client's family (Wi-Fi and Ethernet, IPv6
  stable and privacy addresses), the one that shares the longest prefix with the
  client (at least /16 for IPv4, /64 for IPv6). Only when none fits does the
  redirect keep the name. So `http://decent.local:3000` lands on a working skin.
  A reverse proxy in front
  of the device must enforce its own origin check: refuse a request whose
  `Origin` is not the proxy's own page, then remove `Origin`. Forward `Referer`
  and `Sec-Fetch-*` unchanged. A request from the proxy's page then carries
  `Sec-Fetch-Site: same-origin` and is admitted as same-origin, while a request
  another site starts without an `Origin` (an image or a link) still carries
  `Sec-Fetch-Site: cross-site` and is refused. Do not strip `Referer` or
  `Sec-Fetch-*` too: such a request would arrive without browser headers and be
  admitted like any non-browser client. A browser that sends a `Referer` but no
  Fetch Metadata gets `403` through a proxy, because the `Referer` names the
  proxy's origin, not one of the device's. Browser requests that arrive with
  `Forwarded` or `X-Forwarded-*` headers are refused, and the skin server
  injects neither the skin API script nor the account-proxy token into a page
  requested with them.
- **Skin development servers** on another computer or port are foreign origins.
  Proxy the API through the dev server so the browser only talks to the dev
  server's own origin, and drop the `Origin` header on the proxied requests
  while keeping `Referer` and `Sec-Fetch-*`; see
  [Developing against a device](Skins.md#3-connect-to-gateway-during-development).
- **Protected mode and skins.** With protection ON the
  [privileged machine routes](#privileged-machine-routes) and a `push` or
  `two_way` sync need an `extensions:manage` token. Decaid gives skin pages none
  (the token it injects has only `account:proxy`), so a skin's calibration,
  scale-calibration, advanced-settings, settings-reset, firmware and
  push/two-way sync screens answer 401 unless the skin asks the user for a token
  (see [Skins.md](Skins.md)), and the raw machine socket is for clients holding
  a token. See [Bundled skins in protected mode](Skins.md#bundled-skins-in-protected-mode)
  for what to configure.

Extension management routes, imports, settings and syncs go through the same
policy and answer with the same `403` body; there is no separate
extension-management origin check any more.

What counts as the device's own origin:

| Trusted | Rejected |
|---|---|
| Scheme `http`, host `localhost`, `127.0.0.1`, `::1`, a current device address matching the request's `Host`, or a name in `allowedHostNames` matching that host, and a port equal to the live skin page port, the actual API listener port or the built-in API docs viewer port while its listener is bound | `Origin: null`, an empty value, `https` or any other scheme, an unlisted DNS name such as `decaid.local`,  another device's address, another of this device's addresses than the one the request was sent to, `user@host`, a path, query or fragment, a comma or a space in the value |

A numeric origin must name the address the request itself was sent to. A
device that holds several addresses (Wi-Fi and Ethernet, a VPN, a second
interface) does not let a page on one of them call the API on another: on a
network where one of those addresses belongs to someone else (overlapping
private ranges are common), that page is not the device's. Device pages build
API URLs from `location.hostname`, so they always match.

A loopback origin is trusted only while the request's TCP socket peer is
loopback or is exactly one of the addresses this device currently holds. A
browser page on another machine that opens `http://localhost:<port>` presents a
non-loopback peer, so it is refused in both modes even with a valid
`extensions:manage` bearer; a peer that is missing, unreadable or not an
`HttpConnectionInfo` is refused as well. That keeps an embedded WebView or
another process on the device itself able to use `localhost`, and stops a page
elsewhere from borrowing the name.

The ports and the addresses come from the running services and never from the
request itself: the skin port follows a skin switch, a restart and a dynamically
allocated port, the API port is the one the listener actually bound, the docs
viewer port is the one the docs listener actually bound (and is trusted only
while that bind succeeded), and the address set is enumerated when a comparison
needs it, so a moved or retired address is picked up without a restart or a skin
serve. When the platform cannot list its interfaces, the set falls back to the
Wi-Fi address cached at the last skin serve, as the skin server's own address
check does. A port that is not live is not trusted, so `http://localhost:3000` is
refused while the skin server is on another port. The port 3000 entry point only
redirects to the active origin and an inactive skin's alias port only serves a
redirect, so a skin page always runs, and posts, from its live origin. `Host`,
`Referer`, `X-Forwarded-For`, `X-Forwarded-Host`, `X-Real-IP`, `Forwarded` and
DNS resolution never make an origin trusted, so a name that resolves to the
device (DNS rebinding) is not enough.

#### Opening a built-in page through a name

A browser reaching a built-in page through an implicitly admitted name
could otherwise load a page whose API calls are refused. The two first-party pages Decaid
serves are canonicalised once, at the page entry, before any handler, plugin or
body work:

| Request | Answer |
|---|---|
| `GET /` or `GET /index.html` on the API docs viewer port | `302` to the same path on the numeric local endpoint |
| `GET /api/v1/plugins/settings.reaplugin/ui` on the API port | `302` to the same path on the numeric local endpoint |

The destination carries only `http`, a numeric local address and the port the
listener bound; a loopback client keeps `127.0.0.1` or `::1`, and a remote client
gets the address the listener bound when that is concrete, otherwise the single
usable current numeric address of the client's own address family. Addresses are
compared as parsed values, so the IPv4, IPv4-mapped and compressed spellings of
one interface count once. Wildcard, multicast and broadcast addresses, plus
link-local or scoped IPv6 addresses, are never a destination. The name decides only whether a
redirect is needed and never where it points. The redirect keeps neither the
incoming query string nor any credentials, and the `Location` ends in an
explicitly empty fragment: a browser inherits the fragment of the address it
entered through whenever the redirect target has no fragment component, and that
fragment is never sent to the server, so the redirect is the only place it can be
cleared. The answer carries `Cache-Control: no-store` and
`Referrer-Policy: no-referrer`. A device address
that is not unique is not resolved by preference: when the device holds more
than one current address of the client's address family, the page entry is
refused with `403` and
`{"error":"This page is only served from the device address"}`, so on a
multi-interface device open the numeric address directly. The same refusal
covers a listener that is not bound, a request without socket provenance and an
absent or malformed `Host` header. A `Host` is malformed unless it is a numeric
address, `localhost`, a bracketed IPv6 literal or dot-separated DNS labels, with
an optional port in `1`-`65535`: `/`, `?`, `#`, `,`, `;`, `@`, whitespace inside
the value, a control character, `[localhost]`, a bracketed IPv4 address, port `0`
or a port above `65535` in the value is refused rather than treated as a name.

Nothing else moves: every other route, the spec files, third-party plugin pages
and every mutation keep their existing behaviour, an `Origin` that is a name stays
refused in both modes even with a valid `extensions:manage` bearer, and a numeric
or `localhost` entry is not redirected at all. The browser finishes on the
numeric origin, which the rules above already trust, so the mutation is admitted
by the existing policy rather than by the redirect.

Requests without an `Origin` header are not affected at all: `curl`, Home
Assistant, MCP clients, native app code, `host.localApi` (in process) and every
other non-browser client keep the behaviour described in the rest of this
section, in both modes.

Preflights follow the same boundary. An `OPTIONS` from an untrusted origin for
one of the guarded methods on a management path answers `403` with no
`Access-Control-Allow-Origin`, `Access-Control-Allow-Credentials`,
`Access-Control-Allow-Methods`, `Access-Control-Allow-Headers`,
`Access-Control-Expose-Headers` or `Access-Control-Max-Age` header, instead of
the general preflight answer, and a preflight whose
`Access-Control-Request-Method` is missing or unusable is refused on a
management path because the method is then unknown. That includes the
body-gated paths: `OPTIONS /api/v1/settings`, `OPTIONS /api/v1/data/import` and
`OPTIONS /api/v1/data/sync` are refused for an untrusted origin without
consulting a body they do not carry, so a browser page on an untrusted origin
cannot send a safe settings write or a `push` sync as an ordinary JSON request,
although the same requests are admitted when they arrive without a preflight. A
preflight for a read-only method on a shared path
(`GET /api/v1/plugins/:id/settings`, `GET /api/v1/webui/skins/default`,
`GET /api/v1/settings`) and a preflight for a plugin-defined endpoint keep the
general preflight answer. The handler-level
refusals of the three body-gated routes carry no `access-control-*` headers
either: withholding an allow-origin header after a mutation is never the
protection.

Origin is not authentication. A client that is not a browser can omit `Origin`
or send any value, so direct LAN access stays exactly as exposed as the rest of
this section describes, and originless LAN access (Home Assistant, MCP) remains
intentional in compatibility mode. The check bounds browser pages and nothing
else; enabling protected mode and restricting the network remain the controls
for a shared or commercial deployment.

### What each caller sees

| Caller | Compatibility mode (OFF, default) | Protected mode (ON) |
|---|---|---|
| Tokenless localhost client | Legacy behaviour, no credential | Needs `extensions:manage` on every protected operation |
| Tokenless LAN client, including Home Assistant and MCP | Legacy behaviour, no credential | Needs `extensions:manage` |
| Skin or DYE2 page using `fetch`, no bearer | Legacy behaviour | 401 on protected operations |
| Plugin with ordinary `api`, using `fetch` for its own settings, enable, disable or removal | Legacy behaviour | 401/403 on protected operations |
| Plugin using `fetch` for any other plugin route (another plugin's id, its own source or update approval, install, update), any skin route, a settings body holding `webUiPath`, `defaultSkinId` or `automaticUpdateCheck`, or raw `host.transport` to the API port | 403 `plugin_management_forbidden` (`host_api_forbidden` for raw TCP), refused before the request is sent; use `host.localApi` with `manage.extensions` instead | Same |
| Plugin using `fetch` for any `/api/v1/data/` route (export, import, pending imports, sync) or any route on another plugin's `/api/v1/store` namespace, directly or through a redirect | 403 `plugin_data_forbidden`, refused before the request is sent; no replacement | Same |
| Named token with `extensions:manage` | Allowed | Allowed |
| Approved `manage.extensions` plugin via `host.localApi` | Allowed | Allowed |
| Trusted native Flutter controls | Allowed | Allowed |
| Decent account proxy | Existing account scopes | Same account scopes |
| [Privileged machine routes](#privileged-machine-routes) | No credential | Needs `extensions:manage` |
| Other REST/WS APIs | Existing behaviour, no new gate | Existing behaviour, not protected by this setting |

The rows assume a request that carries no untrusted browser `Origin`; the
[browser-origin check](#browser-origins) refuses those before any of these
decisions, in both modes.

### Changing the setting

The setting is a native Flutter control, persisted on the device through the
normal settings storage. It is not writable over REST: a `POST
/api/v1/settings` body that names the key is treated like any other unknown key
(ignored, 200), backup import and pull/two-way sync skip it, the exported and
pushed archives do not contain it, and neither the plugin settings API, the
key-value store, `host.localApi` nor the account proxy can write it. `GET
/api/v1/settings` does not expose it.

- **Missing value means OFF.** A new installation and an upgrade from a build
  that never stored the key both run in compatibility mode. The presence of an
  old `extensions:manage` token is not treated as a reason to protect the
  device.
- **A storage read failure means ON.** If the persisted value cannot be read,
  the management policy behaves as protected and logs a warning, rather than
  silently downgrading security because storage failed.
- **The current value is resolved per relevant request, once** (and refreshed
  when the app resumes from the background). Only a request whose outcome can
  depend on the mode reads it: the 19 routes, the privileged machine routes, a
  gated settings body, an import,
  and a `settings`-bearing pull or `two_way` sync. Everything else — machine
  state, polling, the account proxy, read-only and plugin-defined routes and
  ordinary settings bodies — never reads it. A change applies to the next
  relevant request without an app restart, and the native screen publishes the
  new value only after it is persisted.

### Deliberate limits of the setting

- **Authorization is not confidentiality.** The API listens over plain HTTP on
  port 8080, so a bearer token can be observed on a hostile LAN. HTTPS is
  proposed in #925; #1135 remains the separate, optional full REST/WS
  authentication. Use a trusted network until then.
- **CORS is limited to the device's own origins.** Responses carry
  `Access-Control-Allow-Origin` only for the device's own origins, and every
  request from a foreign origin, preflights and WebSocket upgrades included, is
  refused before any handler runs (see [Browser origins](#browser-origins)),
  except a preflight for the general data routes, which is passed on without a
  CORS grant. This is a
  browser boundary, not authentication: a non-browser LAN client can still call
  every route that protection does not cover.
- **A preflight for a body-gated path is refused before its body exists.** A
  preflight carries no body, so an untrusted `Origin` is refused for `OPTIONS
  /api/v1/settings`, `OPTIONS /api/v1/data/import` and `OPTIONS
  /api/v1/data/sync` whatever the eventual body would contain. Import and a
  `settings`-bearing pull are refused on their content anyway, so the only
  stricter outcomes are a safe `POST /api/v1/settings` body and a `push` sync: a
  browser page on an untrusted origin cannot send either as an ordinary JSON
  request, because the browser stops at the refused preflight, and the
  API-wide browser admission policy refuses the same body sent without one (a
  simple content type). A request from a non-browser client still reaches the
  handler and is applied as usual.
- **A plugin holding `manage.extensions` is full trust**, in both modes: it can
  install or rewrite plugins, approve permission escalations and change
  extension settings. Token rotation and revocation apply to named tokens
  only, and a plugin's authority is bound to that plugin's current generation.
- **Named tokens are independent of the Decent account.** They work whether or
  not an account is linked or logged in, and in both modes.
- **There is no per-operation confirmation prompt** (that direction is tracked
  in #1164 and is not part of this setting).
- **The bundled settings plugin page is unchanged.** Its management buttons work
  in compatibility mode and, while protection is ON, report that the action
  needs an `extensions:manage` token because the page holds none. It never asks
  for a token.

**Getting a token.** A token is only needed while protection is ON. In the app,
open the Decent Account page, go to "API access tokens", choose Create, name
the token and turn on "Manage plugins and skins". The token is shown once; copy
it then. No linked Decent account is needed. That is the way to provision a
device in service: the token is named, can be revoked without a restart and is
kept in the platform credential store.

For development, headless testing and automation, a token can instead be given
at launch, in the `DECAID_EXTENSIONS_TOKEN` environment variable or with
`--extensions-token <value>` (the flag wins when both are set). The value must
be at least 32 characters with no spaces or commas; any other value is ignored
with a logged error. Generate it, for example with `openssl rand -hex 32`,
rather than choosing it. It lasts for the process lifetime and is not stored. A
command-line argument can be read by other local users in the process list and
ends up in shell history and launch diagnostics, so prefer the environment
variable where the value has to stay private.

```bash
TOKEN='paste-the-token-here'
curl -X POST http://decaid.local:8080/api/v1/plugins/my.plugin/enable \
  -H "Authorization: Bearer $TOKEN"
```

Tokens are named. Decaid logs each authorized or refused request with the
caller id and name (`api:<id> "name"`, or `cli "--extensions-token"` and
`cli "DECAID_EXTENSIONS_TOKEN"` for a launch token), never the token value. A
token Decaid recognises is removed from the request before handlers run, so a
plugin-defined endpoint never receives it.

**Plain HTTP.** The API listens over plain HTTP, so a bearer token is not
confidential on the local network. Use a trusted network until the HTTPS
listener (#925) exists.

**Plugins.** A plugin whose manifest declares `manage.extensions` calls these
routes through `host.localApi(path, options)`, in process, without a token.
`host.localApi` reaches only these routes, the `GET` routes that read plugins,
skins and the skin server, and `POST /api/v1/settings` with a body of only
`defaultSkinId` or `automaticUpdateCheck` (`webUiPath` stays with token
holders). It refuses the rest of the API, so the plugin's own calls are limited
to plugin and skin management, and `api` gives no management authority. This
limits what the plugin calls, not what it can cause: a plugin that can install
plugins and approve permissions can install one that holds `api` or any other
permission, or add `api` to itself, so `manage.extensions` is full trust in the
plugin.
Installing such a plugin from the native screens asks for confirmation, and an
update that adds the permission waits for approval. A plugin holding the
permission can approve pending permission updates, including its own; a plugin
without it cannot grant it to itself. See [`Plugins.md`](Plugins.md).

**Compatibility and the upgrade.** The clients that decaid#1031 broke work
again by default: the bundled `settings.reaplugin` web page, Streamline's
plugin enable, install, update, approve and settings calls and its skin
switching over REST, DYE2's dashboard when it saves Visualizer plugin settings,
and Home Assistant or MCP style integrations on the LAN. Skins and web pages
still get no implicit authority: with protection ON, such a client must send a
user-created token, hand the operation to a plugin that holds
`manage.extensions`, or leave it to the native settings screens.
`window.decentApp.switchSkin(skinId)` inside the embedded WebView is unaffected
in both modes.

Decaid 0.9.2 shipped the decaid#1031 policy always on. 0.9.3 removes that
always-on protection for both new and existing installations and makes it an
opt-in setting, so upgrading is a deliberate security downgrade until the
toggle is turned on. Fleet and café operators should turn the toggle on and
restrict network access to the device, following
[Café and commercial device provisioning](deployment/cafe-provisioning.md).

---

## Conditional GETs (ETag / If-None-Match)

The following list endpoints set a strong `ETag` on every `200 OK` response and honour `If-None-Match` with `304 Not Modified` (empty body) when the client's tag matches:

- `GET /api/v1/beans`
- `GET /api/v1/beans/{beanId}/batches`
- `GET /api/v1/grinders`
- `GET /api/v1/profiles`
- `GET /api/v1/shots` (per query-param combination — filters and pagination are part of the tag)

Usage:

```bash
# First request — note the ETag
curl -is http://localhost:8080/api/v1/beans

# Re-request with If-None-Match — 304 if nothing changed
curl -is -H 'If-None-Match: "abc123…"' http://localhost:8080/api/v1/beans
```

Tags are SHA-256 derived from the encoded response body. Single-resource GETs and mutation routes do **not** emit ETags.

For browser clients on a different origin, `ETag` is exposed via `Access-Control-Expose-Headers`.

---

## REST API

### Machine

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/machine/info` | Machine model, firmware, features | `de1handler.dart` |
| GET | `/api/v1/machine/state` | Current machine state + substate. The steam substates `pausedSteam` and `puffing` report as themselves; a stopped refill kit reports `needsWater`/`refillStopped` rather than `needsWater`/`idle`. A Bengle can report [pump and front switch substates](device-notes/bengle.md#pump-and-front-switch-substates) with `idle` or `busy` | |
| PUT | `/api/v1/machine/state/{newState}` | Request state change (`idle`, `sleep`, `espresso`, …) | |
| GET | `/api/v1/machine/pistonPurge` | [Bengle purge status and recovery](device-notes/bengle.md#piston-purge-and-recovery). 404 if unsupported; 503 if the queue is full. | |
| GET | `/api/v1/machine/settings` | DE1 machine settings (temps, flows) | |
| POST | `/api/v1/machine/settings` | Update machine settings (one grouped, serialized device write per request). API fan writes are retained locally per machine across app restarts and reapplied after reconnect; the default is 55 (DE1 clamps it to 50) until a fan value is written. The bounded map keeps 32 machines and evicts the oldest-updated entry. Each connection captures its raw handshake serial, falling back to device ID; account-resolved effective serials are excluded. Raw identity changes across connections do not migrate buckets, while account-only effective identity changes within a connection leave the bucket fixed. If neither is available, defaults are used with no retained entry. | |
| POST | `/api/v1/machine/shotSettings` | Update shot settings (steam temp, hot water, target volume, group temp) | |
| GET | `/api/v1/machine/settings/advanced` | Advanced heater/phase settings | |
| POST | `/api/v1/machine/settings/advanced` | Update advanced settings (heater phase flows/timeouts, idle temp, `heaterVoltage`, `refillKitSetting`). `refillKitSetting` is an override (`0` force off, `1` force on, `2` auto) retained locally per machine across app restarts and reapplied after reconnect; without a saved override, the firmware's auto handoff is the only refill-kit write on connect. The bounded map keeps 32 machines and evicts the oldest-updated entry. Each connection captures its raw handshake serial, falling back to device ID; account-resolved effective serials are excluded. Raw identity changes across connections do not migrate buckets, while account-only effective identity changes within a connection leave the bucket fixed. If neither is available, defaults are used with no retained entry. It is not detection: `GET /api/v1/machine/info` -> `extra.refillKit` reports what the machine detected | |
| DELETE | `/api/v1/machine/settings/reset` | Reset the connected machine's settings to defaults (fan, heater idle/phase flows + ph2 timeout, refill kit auto, steam purge 0) and clear its retained fan/refill overrides — flow calibration is left untouched; no calibration packet is sent and no unit multiplier is written. A legacy per-machine saved multiplier is never replayed, so reset does not preserve a calibration override for a later connection; an acknowledgement is not evidence of factory restoration | |
| GET | `/api/v1/machine/calibration` | Flow estimation calibration (`flowMultiplier`, calFlowEst MMR) read live from the machine on every request. A read failure returns 500 with an `error` and no `flowMultiplier`; the response is never a fabricated 1.0 | |
| POST | `/api/v1/machine/calibration` | Write the flow estimation calibration multiplier to the machine (calFlowEst MMR) and update the session value. The write is explicit and session-only: nothing is persisted per machine and nothing is replayed on reconnect, app restart, or settings reset. The machine stays authoritative on every connection, and firmware retention of the value across a DE1 power cycle is unverified | |
| GET | `/api/v1/machine/calibration/{target}` | Read DE1 sensor calibration for `flow`/`pressure`/`temperature`, `?source=current\|factory`. Read responses carry the calibration value in `measuredValue` (`de1ReportedValue` is 1.0 for flow/pressure, 0.0 for temperature) | |
| PUT | `/api/v1/machine/calibration/{target}` | Write DE1 sensor calibration for `flow`/`pressure`/`temperature`. Writes are corrections, not sets: flow/pressure multiply the stored value by `measuredValue/de1ReportedValue`, temperature adds `measuredValue−de1ReportedValue`. To set an absolute value, read current `C` first, then write `{de1ReportedValue: C, measuredValue: X}` | |
| POST | `/api/v1/machine/profile` | Upload profile to machine | |
| GET | `/api/v1/machine/firmware` | Firmware catalog with per-artifact eligibility | `firmware_handler.dart` |
| POST | `/api/v1/machine/firmware` | Raw firmware upload (NDJSON progress stream) | `firmware_handler.dart` |
| DELETE | `/api/v1/machine/firmware` | Cancel in-progress firmware update (idempotent) | `firmware_handler.dart` |
| POST | `/api/v1/machine/firmware/apply` | Managed firmware apply: resolve, validate, upload; HTTP 200 admits the NDJSON stream, whose terminal `done`/`error` event reports outcome | `firmware_handler.dart` |
| POST | `/api/v1/machine/firmware/check` | Manual, metadata-only check of the published release stream for one machine family and channel; no machine read, download, install or background check | `firmware_handler.dart` |
| — | USB charger | Controlled via `POST /api/v1/machine/settings` with `{"usb": "enable"}` or `{"usb": "disable"}` | |
| GET | `/api/v1/machine/waterLevels` | Latest water levels (`currentLevel`, `refillLevel` threshold), the payload `/ws/v1/machine/waterLevels` sends. Waits up to 4 s for the first report after connect, then 504 | |
| POST | `/api/v1/machine/waterLevels` | Update water level threshold; retained per machine and reapplied after reconnect | |
| GET | `/api/v1/machine/capabilities` | List capabilities for the current connection. See [Bengle capabilities](device-notes/bengle.md#supported-firmware-surface). Plain DE1 returns an empty list. | |
| GET | `/api/v1/machine/cupWarmer` | Read cup-warmer state: setpoint (whole °C), manual `enabled`, live `currentTemperature` — Bengle only, 404 elsewhere | |
| PUT | `/api/v1/machine/cupWarmer` | Set setpoint (whole °C, 0–80) and/or `enabled`; temperature-only requests also enable manual heating (back-compat), `enabled:false` keeps the setpoint — Bengle only | |
| GET | `/api/v1/machine/cupWarmer/preheat` | Read scheduled pre-warm `enabled`/`leadMinutes`/`active` (firmware-owned timing) — Bengle only, 404 elsewhere | |
| PUT | `/api/v1/machine/cupWarmer/preheat` | Set pre-warm `enabled` and/or `leadMinutes` (0–120, persisted in firmware) — Bengle only | |
| GET | `/api/v1/machine/ledStrip` | Read stored LED strip palette only (never live preview state; 3 zones × 2 modes, 16-bit RGB; `frontSwitch` derived, not a hardware control); 503 until firmware hydration succeeds — Bengle only | |
| PUT | `/api/v1/machine/ledStrip` | Save the full palette immediately. The 200 response contains the saved colours at 8-bit precision per channel and a derived `frontSwitch` (ignored on input), or `{"status":"accepted"}` if no palette is available after saving — Bengle only | |
| POST | `/api/v1/machine/ledStrip/preview` | Preview `frontStrip` or `backStrip` without changing the saved palette. Supply at least one colour as exactly 12 hexadecimal characters (case-insensitive 16-bit RRRRGGGGBBBB). Invalid values including null return 400. Repeated colours are skipped — Bengle only | |
| POST | `/api/v1/machine/ledStrip/preview/clear` | Restore both strips for the current awake/sleep phase. Returns 503 if the palette or machine state is unavailable or the phase does not settle within five attempts — Bengle only | |
| POST | `/api/v1/machine/ledStrip/commit` | Compatibility no-op (palette writes are already persisted) — Bengle only | |
| POST | `/api/v1/machine/ledStrip/reset` | Re-read palette from FW and return refreshed state (truthful reload, not a rollback) — Bengle only | |
| GET | `/api/v1/machine/scaleCalibration` | Read decoded scale-calibration state (step, cell, sub-state, seconds remaining, status) — Bengle only, 404 elsewhere | |
| PUT | `/api/v1/machine/scaleCalibration` | Start `zero`/`latch`/`abort` calibration step (`weightGrams` 1–10000 required for `latch`); 202 accepted / 409 rejected (busy or shot in progress) — Bengle only | |

LED preview can show sleep colours while the machine is awake. Clear it when
leaving the picker. Older machines may persist preview changes; see the
[Bengle LED notes](device-notes/bengle.md#preview-restoration).

For classic DE1 machines, snapshot `mixTemperature` is not a reliable
measurement of dispensed hot-water outlet temperature while the machine is in
`hotWater` state. `targetMixTemperature` remains the requested target.

#### Derived hydraulic channels

`MachineSnapshot` carries three channels the app computes from pressure and group flow rather than
reads from the machine: `puckResistanceDerived` (R = P / F², bar·s²/mL²), `loadImpedanceDerived`
(Z = P / F, bar·s/mL) and `hydraulicPowerDerived` (W = 0.1 · P · F, watts — 1 bar × 1 mL/s = 0.1 W, and espresso sits
at roughly 0.5–4 W).

All three are gated on flow ≥ 0.3 mL/s **and** pressure ≥ 0.3 bar. Below either threshold the key is
omitted from the payload entirely rather than sent as `null`. A client must read an absent key as
"not computable right now", never as zero. The channels appear wherever a `MachineSnapshot` does,
`/ws/v1/machine/snapshot` included.

#### Firmware updates

The catalog endpoint is available offline and without a connected machine. It returns bundled artifact metadata, compatibility and version eligibility, the recommended artifact, tri-state `updateAvailable`, and the shared machine operation state. Bundled DE1 firmware builds 1352 and 1358 support the canonical models `DE1`, `DE1Plus`, `DE1Cafe`, `DE1Pro`, `DE1XL`, `DE1XXL`, and `DE1XXXL`; Bengle remains excluded. `updateAvailable: false` means that no applicable newer artifact was found, not necessarily that the machine is current. Clients must inspect per-artifact eligibility: `not_newer` is distinct from `model_incompatible`; eligibility status `unknown` is a separate indeterminate result.

Managed apply accepts `{"artifactId":"de1-1352","force":false}` with a 64 KiB body limit and a 10-second body-read timeout. The complete image is checked against its manifest, SHA-256 digest, canonical DE1 header, and connected model before erase. `force` permits reinstall or downgrade, including when the installed build is unknown, but never bypasses integrity or model checks. The raw endpoint retains its developer/recovery role and accepts `application/octet-stream`, capped at 16 MiB with a 60-second body-read timeout.

Raw and managed updates return `application/x-ndjson`. Events are ordered `erasing`, zero or more `uploading`, then `done`; failures after streaming starts terminate with `error`. A pre-start controller or initialization failure may emit only one terminal `error` without `erasing`. Error events include diagnostic `stage`/`cause` when available; cancellation intentionally omits failure-stage metadata. Upload progress is emitted in approximately one-percent increments. The stream remains open during final machine verification, and `done` is sent only after the DE1 reports `FF FF FD`. The app waits for that value on the machine's notification and on a bounded poll of the firmware-map register, whichever answers first, so an update still completes on firmware that never sends the terminal notification. The erase and verify waits stay bounded, so a stuck update fails rather than hangs. Client disconnect and `DELETE` cancel a pending update before it starts or forward cancellation to an active update.

Pre-stream responses are `400` for malformed input, `404` for an unknown artifact, `408` when a request body stalls, `409` for an active update, `413` when a raw upload exceeds 16 MiB or a managed request exceeds 64 KiB, `422` for validation or policy rejection, and `503` when apply requires a machine or the machine write queue is full. Idempotent cancellation returns `202` with `{"operation":{"state":"idle"}}` when no update remains active.

The online release check is separate from, and additive to, the bundled catalog and both upload paths. `POST /api/v1/machine/firmware/check` runs one manual metadata check of the public release source for one stream and returns what the check observed; it reads no machine, downloads no package, writes nothing, starts no periodic or background check, and reuses no app update-channel preference. The body is strict and limited to 64 KiB with a 10-second body-read timeout: `machineFamily` (`de1` or `bengle`) is required, `channel` (`stable` or `nightly`) defaults to `stable` only when absent, and an explicit null, an unknown value, or any other field returns `400`.

The response is always `metadataOnly: true` and always carries `stream`, `status` (`available`, `none_published`, `incomplete`, `unavailable`, `failed`), `reason`, `checkedAt`, `retryAt`, `candidate` and `staleEvidence`. HTTP 200 means the check ran, not that the machine is current or that a candidate is installable. `available` and `none_published` are complete answers about the stream; `incomplete`, `unavailable` and `failed` are not and must not be shown as current. `failed` with `selected_release_malformed` means the newest release was rejected and no older release is substituted; `unavailable` with `rate_limited` carries `retryAt`; `unavailable` with `discovery_unconfigured` means this app has no installed release source. `candidate` carries the immutable identity of the observed release (repository, release id and tag, release version, stream, asset ids, byte lengths and SHA-256 digests) and no download URL, controller or session identifier, machine serial or source error detail. `staleEvidence` is older evidence attached to an incomplete check and is never current.

Standard Decaid shares one anonymous metadata source between this REST check and its automatic checks. The source accepts only the supported DE1 metadata profile, with no readback metadata or compatibility restrictions. A selected release outside that profile (including Bengle) returns `failed` with `selected_release_malformed`. Native Bengle updates use a separate flow; they do not enable REST installation or change this metadata contract.

Automatic checks are separate from this route and never change its behaviour. At startup and on app resume the app checks the DE1 stable stream only, at most once per 24 hours across the whole repository, honouring the existing `automaticUpdateCheck` preference and the source's rate-limit cooldown. An automatic check downloads no firmware package, installs nothing, reads no machine, writes nothing to a machine, and starts no timer or recheck loop; it does persist its own discovery metadata locally (the last known evidence and the 24-hour admission bound). A manual check never consumes that window and answers with no machine and with automatic checks off.

##### Experimental online installation contract (not available in standard Decaid)

Standard Decaid does not configure any of the `/api/v1/machine/firmware/online/...` capabilities below. A well-formed request returns `unavailable`: `preview_unconfigured` for prepare or abandon, or `operation_unconfigured` for confirm, cancel or activation. Native Bengle installation does not enable these routes. The following contract describes experimental host integrations, not a workflow for consumers or skins.

An install preview is preparation only. `POST /api/v1/machine/firmware/online/prepare` accepts `{"candidate": <the exact candidate object a check published>}` and prepares at most one short-lived preview of that candidate. The body is strict and limited to 64 KiB with a 10-second body-read timeout: `candidate` is the only accepted field, and that object must carry exactly the thirteen published identity fields with their published types, both digests at 64 lowercase hex characters and both byte lengths positive. An unknown field, a missing field or a mistyped field returns `400` before any source or machine is touched, and no URL, redirect, path, token or machine field is accepted. A complete, well-formed candidate that the fresh check no longer reports is not a `400`: it returns `200` with `status` `refused` and `reason` `candidate_not_current`.

The candidate is re-checked against the same release source the metadata check uses - a host installs one source and shares it, so both observe the same repository, cache and rate-limit policy - and the preview is prepared only when that fresh observation is complete and `available` and agrees on every identity field. Older evidence is never substituted: an `incomplete`, `unavailable` or `failed` recheck and a stream that published nothing are refusals with their own `reason`. The preview adds no signature, provenance or trust anchor beyond what the source itself reported. Machine eligibility, package acquisition and verification, warning facts and compatibility are the managed apply path's: a disconnected or unidentified machine, a known incompatibility, an unsupported target, an unverifiable package or unresolved pending evidence is a refusal, and nothing is written or dispatched. Proving a package invalid requires fetching it, so a refusal may follow an acquisition and does not report what was or was not downloaded. At most one preview exists at a time, including while a preparation is in flight, so a second or concurrent request is refused rather than duplicating an acquisition; only a preparation that fails releases its own reservation, and a refusal of a second or concurrent request leaves the current reservation untouched.

A preview response is always `previewOnly: true` and always carries `status` (`prepared`, `refused`, `unavailable`), `reason` and `preview`. HTTP 200 means the request was served, not that anything is approved or installable; `unavailable` with `preview_unconfigured` means this app has no installed preview capability. A prepared `preview` carries `operationId`, the trusted `candidate` identity, `target` (`family` and `model`), `installedBuild` as observed (or null), `expectedBuild` from the manifest, `compatibility` (`compatible` or `compatible_with_unknowns`), `warningCodes` and `expiresAt`. It carries no session, transport or durable machine identity, no download or archive URL, no credential and no remote text, and it is not a confirmation, an approval, a staging result or an authorization to write.

A preview expires after a short, fixed lifetime that is never renewed by a read, a repeat preparation or a refused abandonment. `DELETE /api/v1/machine/firmware/online/proposals/{operationId}` abandons exactly the preview whose opaque id is named, decoding the percent-encoded path component once like other opaque ids, and always answers with `status` (`abandoned`, `refused`, `unavailable`), `reason` and the echoed `operationId`. A repeated, stale or unrelated id is refused with `unknown_operation`, and an id whose lifetime elapsed first reports `expired`; neither touches a replacement. While a confirmed apply of the current preview is in flight its proposal cannot be released, so the request is refused with `release_in_progress` and the preview stays current. Nothing here survives an app restart.

A confirmation is the only way a prepared preview can be applied. REST confirmation is absent from the default composition; native Machine Debug installation does not authorize these routes. A host that installs both uses one preview owner for both, and the handler refuses a composition that would prepare on one owner and confirm on another, so a prepared preview and its confirmation can never belong to different instances. `POST /api/v1/machine/firmware/online/proposals/{operationId}/confirm` accepts `{"candidate": <the preview's exact candidate object>, "userConfirmed": true, "warningCodes": [...]}` with the same 64 KiB limit and 10-second body-read timeout. The body is strict and closed: `candidate` must be the identity the preview returned, `userConfirmed` must be an explicit boolean, and `warningCodes` must be an array of at most 16 bounded snake_case codes. An unknown field - including `force`, a URL, a path, a token or a machine field - a missing or mistyped field, a malformed code or an oversized array returns `400` before the machine, the package or the durable store is touched. `userConfirmed: false` is not a `400`: it returns `200` with `status` `refused` and `reason` `confirmation_required`.

This route is not an authorization surface. A host must inject a dedicated admission decision that answers for exactly the submitted request - the action, the operation id and the resubmitted candidate, affirmation and warning codes - and only that decision admits anything. That decision is also given the server-side request as this app received it, so it can verify the caller's own headers or request context instead of a body field, and two callers submitting identical bodies stay distinguishable. Without one, both this route and cancellation answer `200` with `status` `unavailable` and `reason` `operation_unconfigured`; a denial or a throwing decision answers `refused` with `not_authorized`. The preview id, the candidate echo, the warning acknowledgement, the loopback origin and the existing firmware routes are not caller authorization, and no existing scope, account credential or app preference is reused. When admitted, the request uses the existing single-use confirmation: a changed candidate is `candidate_mismatch`, warning codes that are not exactly the previewed ones are `warnings_mismatch` (a repeated code is `warnings_duplicate`), a superseded or ended operation is `unknown_operation` or `expired`, a confirmation already in flight is `confirm_in_progress`, and a preview that already submitted its one acknowledgement cannot be confirmed again.

The response always carries `operationId`, `status`, `reason` and `activation`. `status` is `refused` (this attempt erased nothing: no pre-erase approval happened, so no write of this request reached the machine, though its own durable transfer intent can still be uncertain from this same attempt - `intent_write_indeterminate` - and an earlier attempt may already have left indeterminate evidence, so a refusal is not proof that the operation has no durable evidence), `not_started` (the transfer is proven not to have erased; what happened to this operation's own durable intent is reported separately), `indeterminate` (the machine may already have been erased, nothing is retried and no replay of this operation is admitted), `staged` (the package was verified and a durable staged record was written) or `unavailable`. `reason` is a stable snake_case code or null, never remote text, an exception message or a raw detail. `activation` is null or `{state, requiresFreshReadback}`, where `state` is `transfer_intent` or `staged` and `requiresFreshReadback` is always `true`; it carries no record, store path, pin, session, connection generation, serial or durable machine identity. This route performs no fresh readback, so historical `verified_active` evidence from an earlier readback is withheld as a null `activation` rather than reported as an activation, and it is never replaced by a different state or outcome. `staged` is never reported as an active version: a restart or power cycle plus a fresh matching readback are still required, and this route neither performs nor awaits that readback. A lost HTTP response is not a retry and never becomes a success; repeating the request cannot mint a second confirmation.

`POST /api/v1/machine/firmware/online/proposals/{operationId}/cancel` requests a stop for the one confirmation this app admitted for exactly that opaque id, decoding the path component once. It carries no request field: an absent body and `{}` are both accepted, while an explicit `null`, a scalar, an array or any field returns `400`. It needs its own admission decision, is given the same server-side request as a confirmation, and never reuses the decision made for the confirmation; without one it answers `unavailable` with `operation_unconfigured`, and a denial answers `refused` with `not_authorized`. `requested` means exactly that - a stop was requested - so it never proves that nothing was erased, that the transfer ended, that the machine is unchanged or that a fresh readback happened. Only the confirmation's own reported evidence classifies the terminal outcome (`not_started` or `indeterminate`), and a stop requested after the pre-erase guard approved stays indeterminate. A repeated request for the same in-flight operation is acknowledged as a request again. An id this admission did not admit is never `cancel_not_in_flight`: a denial or a throwing decision is `refused` with `not_authorized` before any binding is consulted, while an unknown, stale, expired, ended or unrelated id is `refused` with `cancel_not_in_flight` and never replaces, re-targets or fires another operation's stop signal; it cannot reach a later confirmation, a raw or bundled upload or the legacy `DELETE /api/v1/machine/firmware` route.

`GET /api/v1/machine/firmware/online/proposals/{operationId}/activation` reports the durable activation evidence of exactly that operation, decoding the path component once; an id no record could carry is answered as `unknown_operation` rather than read. It reads one durable record and nothing else - no machine, no release source, no metadata check, no upload, no install, no fresh readback and no write - so it reports the record on disk after an app restart and never in-process memory. It reads the same store the reconciliation route reads and writes, so a status and a reconciliation can never observe different evidence. It is absent from the default composition and needs its own admission decision for the status action of that operation, given the server-side request this app received; without one it answers `unavailable` with `operation_unconfigured`, and a denial or a throwing decision answers `unavailable` with `not_authorized`. `status` is `unknown_operation` (no record), `unreadable` (the record cannot be interpreted; `reason` is one of this app's own problem codes, never a raw detail), `transfer_indeterminate` (the intent is recorded and the transfer outcome is unknown), `staged` (the transfer is recorded as complete and still awaits a fresh readback) or `verified_previously` (a matching fresh readback was observed once and recorded). `staged` is never an active version, and `verified_previously` is never a claim about the firmware the machine is running now. No field carries a machine serial, durable machine identity, model, session, connection generation, pinned candidate, digest, store path or raw diagnostic text.

`POST /api/v1/machine/firmware/online/proposals/{operationId}/activation` runs one readback and reconciliation for exactly that operation. It carries no request field - an absent body and `{}` are both accepted, while an explicit `null`, a scalar, an array, a malformed body or any field returns `400` - so no client-supplied evidence, candidate, build, revision, timestamp or session can enter the decision. It needs its own admission decision for the reconcile action of that operation, is given the same server-side request, and never reuses a decision made for a status read, a confirmation, a cancellation or a preview; without one it answers `unavailable` with `operation_unconfigured`, and a denial or a throwing decision answers `refused` with `not_authorized` before any record is read or any machine evidence is captured.

Only a staged record of exactly that operation is reconciled. A recorded transfer intent has an unknown outcome, so its evidence is never read and it is reported as `transfer_indeterminate`; a record that already holds terminal evidence is reported as `verified_previously` without reading the machine again, so a verification is never repeated, replayed or re-observed on demand. The expectation and the readback are supplied by this app's own profile and machine evidence source, bound to the pinned candidate the record carries, and the reviewed reconciler over the same durable store decides the outcome against the recorded target, pin and staged time. No stated expectation, no readback, a readback that cannot be placed after the recorded transfer, and missing identity, build, source or dirty evidence are `inconclusive` with their own stable codes, and a positive disagreement with the pinned candidate is `mismatch` with its own code; neither changes the durable record. The staged record this request admitted is read again once the readback is captured, before anything is written: a record whose state, reported transfer time, target or pinned candidate changed since that admission is `inconclusive` with `store_changed`, so a record substituted for the admitted one is never promoted to `verified_active`. That readback is also bound to the session and connection generation it was taken from by the injected evidence source, that binding is rechecked after the capture and again directly before the terminal write, and a connection that was lost is `inconclusive` with `capture_lost` and leaves the durable record unchanged. `verified_active` is the only outcome that describes a verification this request made, and it is reported only when that verification's terminal write completed: `not_persisted` with `write_failed` means the previous evidence is intact, `not_persisted` with `write_indeterminate` means the durable outcome is unknown and must be re-read rather than assumed, and `inconclusive` with `store_changed` also covers a record that changed again after that terminal write, so no verification is reported for a record this request did not admit. A competing reconciliation of the same app is `refused` with `reconcile_in_progress` before any evidence is read. `freshness` is set only for `verified_active`: `after_restart` for a readback taken by a process that started after the recorded transfer, `after_reconnect` for one taken from a session that connected after it. It is an ordering claim about this app's own timestamps, so this route does not measure a power cycle, does not prompt a hardware step, and does not establish that the installed image matches the release's expected build beyond the recorded pin; trust normalization and power-cycle provenance remain prerequisites of a later real validation.

### Scale

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/scale/info` | Information for the currently connected scale | `scale_handler.dart` |
| PUT | `/api/v1/scale/tare` | Tare the connected scale | `scale_handler.dart` |
| PUT | `/api/v1/scales/{id}/tare` | Tare a connected primary or auxiliary scale by opaque device ID | `scale_handler.dart` |
| PUT | `/api/v1/scale/timer/start` | Start scale timer | |
| PUT | `/api/v1/scale/timer/stop` | Stop scale timer | |
| PUT | `/api/v1/scale/timer/reset` | Reset scale timer | |

`GET /api/v1/scale/info` is scoped to the currently connected scale. It returns `503` when no scale is connected and `{}` when connected metadata is not yet known. `firmwareVersion`, when present, is an opaque value reported by the scale (for example `R029`). `batteryLevel` is optional and nullable; unknown values are omitted, while `0` and `100` are valid readings. This endpoint is separate from device inventory.

### Devices

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/devices` | List devices (present + remembered) | `devices_handler.dart` |
| POST | `/api/v1/devices/scan` | Scan and fill missing device slots; set `?connect=false` for discovery only | |
| GET | `/api/v1/devices/scan` | Deprecated `GET` form of the scan; needs `extensions:manage` in protected mode unless sent by one of the device's own pages ([details](#side-effecting-get-routes)) | |
| PUT | `/api/v1/devices/connect` | Connect to device by ID (`connectionRole: primary|auxiliary` for scales) | |
| PUT | `/api/v1/devices/disconnect` | Disconnect device | |
| PUT | `/api/v1/devices/forget` | Forget a remembered device | |
| GET | `/api/v1/devices/wifi` | List manually-added WiFi scale endpoints | `wifi_scale_handler.dart` |
| POST | `/api/v1/devices/wifi` | Add a WiFi scale by IP/hostname (`{host}`) | |
| DELETE | `/api/v1/devices/wifi` | Remove a manual WiFi endpoint (`{host}` body or `?host=`) | |

`/api/v1/devices/scan` preserves the existing defaults:
`connect=true` when omitted and `quick=false` when omitted. With connection
enabled, the request scans first, preserves occupied slots, then fills missing
machine and scale slots and connects the preferred runtime grinder when present;
this may take longer than the former quick-connect
behavior. `quick=true` returns immediately but does not change that policy.
REST and devices-WebSocket scans (including `connect=false`) may be coalesced
and deferred during preferred-scale post-wake recovery, or dropped without a
scan if the preferred scale reconnects first, the machine disconnects, the
preferred scale is cleared, or Decaid shuts down.

REST scans accept `connectPreferredScaleEarly=true`; the devices WebSocket
accepts `{"command":"scan","connect":true,"connectPreferredScaleEarly":true}`.
The option defaults to false and is ignored with `connect=false`. It is
independent of `quick`: it changes connection policy, not request waiting.
With a connected non-Bengle machine, resolved machine ownership, an empty
primary scale slot and a configured preferred scale, a matching sighting stops
the scan. GATT starts only after successful teardown; the request need not
finish exhaustive discovery. Pending machine/selection work, occupied slots,
auxiliary claims and sleeping-scale restrictions disable the shortcut. If
ineligible or the preferred scale is absent, normal full explicit discovery and
post-scan policy (including partial-service-failure handling) apply unless an
earlier shortcut teardown fault is still latched. Once the shortcut requests
stop, failed or uncertain BLE teardown prevents connection and blocks scale
reacquisition until a later scan confirms teardown. An early-stop request that
throws still falls back to normal post-scan policy once the scan completes
normally and BLE ownership is released. Unrelated discovery failures do not
block a confirmed BLE handoff.
Coalesced connect requests retain an opt-in from any caller.
Automatic startup and Bengle integrated-scale precedence are unchanged.

`PUT /api/v1/devices/connect` waits for the attempt and returns `deviceId`,
`operation`, `outcome`, the resulting device `state`, and a structured
`connectionError` when applicable. Connected and already-connected devices return
200; conflicting or stale requests return 409; transport failures return 503;
and connection timeouts return 504. The devices WebSocket returns the same result
after each connect command.

Disconnect failures return 500. A selected grinder clears local controller
state before its failure is reported. The devices WebSocket reports the same
failure in an `error` frame.

Each device entry carries an **`available`** boolean. `true` = currently present
in discovery or actively connected; `false` = a **remembered** device that isn't
present (reported with `state: "disconnected"`). Devices the user connects to are
remembered and persist across restarts, shown as unavailable when offline, until
forgotten via `PUT /api/v1/devices/forget` (deviceId in the JSON body or
`?deviceId=` query). The same `available` field is on each device in the
`ws/v1/devices` snapshot.

`GET /api/v1/devices` and `/ws/v1/devices` are inventory-only surfaces. Their device entries contain identity, availability, and connection state, not connection metadata such as `deviceInfo`, `firmwareVersion`, or `batteryLevel`. Connected scale entries additionally expose `connectionRole` (`primary` or `auxiliary`); disconnected and remembered entries omit it. A metadata refresh therefore does not emit an inventory update. Clients that need current connected-scale metadata should call `GET /api/v1/scale/info`; no scale metadata WebSocket is defined until a concrete live-update need exists.

Scale connections are primary by default. Send `connectionRole: "auxiliary"` in
the generic connect body to retain an explicitly connected scale as a runtime
auxiliary session. Auxiliary sessions are not persisted and do not affect shot
sequencing or the legacy singular scale routes. Use
`PUT /api/v1/scales/{id}/tare` and `/ws/v1/scales/{id}/snapshot` to address a
connected primary or auxiliary scale independently.

`available` describes inventory presence, not command ownership. A connected
controller-owned device such as Bengle's integrated virtual scale is listed as
available but is inventory-only: REST connect/disconnect returns 409 and the
devices WebSocket returns an explicit error. Its lifecycle follows the Bengle
machine; use the scale API for operations such as tare.

**Manual WiFi scale endpoints.** Auto-discovered (DNS-SD) WiFi scales appear in
`GET /api/v1/devices` like any other device and need no extra calls. The
`/api/v1/devices/wifi` routes are only for *manually* entering a scale by IP or
hostname (e.g. on networks where mDNS is blocked). All three return
`{ "endpoints": [<host>, ...] }`. An added endpoint surfaces in the device list
as a "Half Decent Scale (WiFi)" entry and validates through the normal
recognition gate — a bad/unreachable address shows as a scale that never
reaches `connected`.

### Shots

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/shots` | Paginated list with filtering | `shots_handler.dart` |
| GET | `/api/v1/shots/ids` | All shot IDs | |
| GET | `/api/v1/shots/latest` | Most recent shot | |
| GET | `/api/v1/shots/:id` | Get shot by ID (with measurements) | |
| PUT | `/api/v1/shots/:id` | Update shot annotations | |
| DELETE | `/api/v1/shots/:id` | Delete shot | |

**Filtering `GET /api/v1/shots`.** `grinderId`, `grinderModel`, `beanId`,
`beanBatchId`, `coffeeName`, `coffeeRoaster`, `profileTitle`, `search`, and
`minEnjoyment` all narrow the paginated list and apply to `total` as well as
`items`. `minEnjoyment` is an inclusive threshold on the same 0-10 scale
`PUT /api/v1/shots/:id` validates `annotations.enjoyment` against (not de1app's
or visualizer.coffee's 0-100 scale); shots with no rating are excluded, since
SQL comparisons against a NULL rating never match. A `minEnjoyment` that is not
a finite number, or falls outside inclusive `0..10`, is rejected with 400.
The legacy `ids` parameter is mutually exclusive with every filter above:
combining them is rejected with 400 rather than silently dropping either side.
`beanId` resolves through the bean's live batches, so shots that recorded a
batch of a bean deleted with `DELETE /api/v1/beans/:id` no longer match that
filter; they stay in history and remain reachable through `beanBatchId`,
`GET /api/v1/shots/:id`, and their recorded metadata.

Newly recorded shots snapshot `serialNumber`, `model`, `firmwareVersion`, and
`flowCalibration` under `workflow.machine`; `flowCalibration` is the multiplier
read from (or explicitly written to) the machine in that session and is omitted
when the machine did not report one. Historical records may omit these
fields. Consumers must not infer missing capture-time identity from the machine
that happens to be connected when a record is read.

**Modification tracking.** Every shot carries `createdAt` and `updatedAt`
(ISO-8601 UTC, always serialized with a trailing `Z`). `createdAt` is set
when the shot enters local storage; the extraction `timestamp` is the fallback
for legacy records that predate the field. Both fields are system-managed: a
`PUT /api/v1/shots/:id` body containing either is rejected with 400, so
clients cannot spoof revision metadata. The extraction `timestamp` itself is
recorded data, not an annotation, and is not editable either: a `PUT` body with
a top-level `timestamp` key is rejected with 400 even when the value is `null`
or equals the stored one, because a rewrite would reorder every time-sorted
list and detach the shot from its measurements' clock. A `timestamp` key nested
inside `annotations.extras` is ordinary annotation data. `updatedAt` advances
only when shot *content* changes: `PUT /api/v1/shots/:id` bumps it iff the
merged record differs outside the bookkeeping keys. The bookkeeping keys are
`uploaded_to_decent`, `decent_upload_rejected`, and `visualizerId` inside
`annotations.extras` (the reserved scratch space for plugin sync state).
Writes confined to those keys persist without touching `updatedAt`, so
consumers can reconcile edits by comparing `updatedAt` against their own sync
marker without feedback loops. Rejection of a non-editable field is atomic for
the whole request: a body mixing one with valid annotation edits changes no
annotation, leaves the stored record and `updatedAt` untouched, and emits no
`shotUpdated` event.

**Clearing the note.** `annotations.espressoNotes: null` (and `annotations: null`,
which clears every post-shot annotation) persists the cleared note as an empty
string, and the response carries `espressoNotes: ""` with its `shotNotes` alias
mirroring it. `ShotAnnotations.toJson` omits a null field, so an omitted
`espressoNotes` means a note that was never set; an empty string means a note
the user cleared. Clients that fall back to a pre-shot note in
`workflow.context.extras.note` must not apply that fallback to an empty string.
A clear request always stores the empty string, including on a shot that never had
a note, so it also suppresses any such fallback.
Every other cleared annotation is omitted from the response, since nothing falls
back on those.

An `extras` map emptied by that exclusion compares equal to no `extras`, and
an `annotations` map emptied by it compares equal to no `annotations`, so the
first-ever sync marker on a clean shot does not dirty it. All other `extras`
keys count as content. `measurements` is not editable through this endpoint:
a PUT body containing it is rejected with 400. Sync import with
`onConflict: overwrite` replaces the whole record, so its comparison
includes `measurements` (which overwrite can change, unlike PUT): the
existing `createdAt` is preserved, and `updatedAt` advances whenever the
imported record differs from the stored one, so a no-op re-import cannot
move a consumer's cursor backwards.

### Steams

Recorded milk-steaming sessions. Each record is opened when the machine
enters `steam` and finalized when it leaves. `SteamSnapshot.milkTemperature`
uses the preferred Bengle milk probe when its declared temperature channel is
available, and is `null` when no suitable sensor is registered.
`SteamSettings.stopAtTemperature` (in
`/api/v1/workflow`) is the target the future FW-autonomous stop or
in-app stop will trigger on.

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/steams` | List all steam records (no measurements) | `steams_handler.dart` |
| GET | `/api/v1/steams/ids` | All steam record IDs | |
| GET | `/api/v1/steams/latest` | Most recent steam record (no measurements) | |
| GET | `/api/v1/steams/:id` | Get steam record by ID (with measurements) | |
| PUT | `/api/v1/steams/:id` | Update steam record annotations | |
| DELETE | `/api/v1/steams/:id` | Delete steam record | |

### Profiles

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/profiles` | List all profiles | `profile_handler.dart` |
| GET | `/api/v1/profiles/defaults` | List bundled default profiles (filename + metadata) | |
| GET | `/api/v1/profiles/:id` | Get profile by content-hash ID | |
| POST | `/api/v1/profiles` | Create new profile | |
| PUT | `/api/v1/profiles/:id` | Update profile (in-place; hash change replaces the record) | |
| DELETE | `/api/v1/profiles/:id` | Soft-delete profile (defaults hidden, user profiles soft-deleted) | |
| PUT | `/api/v1/profiles/:id/visibility` | Change profile visibility | |
| GET | `/api/v1/profiles/:id/lineage` | Get profile version history | |
| DELETE | `/api/v1/profiles/:id/purge` | Permanently delete (user profiles only) | |
| GET | `/api/v1/profiles/export` | Export all profiles as JSON | |
| POST | `/api/v1/profiles/import` | Import profiles from JSON | |
| POST | `/api/v1/profiles/restore/:filename` | Restore a bundled default by manifest filename | |

Profile updates use tri-state patch semantics: omitting `metadata` preserves it,
`metadata: null` clears it, and an object replaces it. The profile itself is
non-nullable; `profile: null` returns `400`.

### Workflow

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/workflow` | Get current workflow (profile + context) | `workflow_handler.dart` |
| PUT | `/api/v1/workflow` | Update workflow (one ordered deep-merge mutation) | `workflow_handler.dart` |

Each `PUT /api/v1/workflow` is one independent mutation. Requests run in FIFO order without
cross-request or cross-client coalescing. Partial updates are deep-merged against the latest
workflow state when each request executes, and each response contains that request's resulting
workflow. Omitted steam-setting fields are preserved and supplied values replace them. The
`steamSettings` object and all of its fields are non-nullable; explicit `null` returns `400`.
The `context` object is validated against `WorkflowContextPatch`, which is not the stored
`WorkflowContext`: every context field still accepts an explicit `null` to clear it, except
`context.targetYield`, which returns `400`. `targetYield` is the single source of truth for
stop-at-weight and null and `0` both mean the feature is off, so omit the field to keep the
current value, or send `0` to turn stop-at-weight off deliberately; a value that is not a
number returns `400` rather than clearing the target. The `context` object itself is
non-nullable too — `{"context": null}` returns `400`, because dropping the whole context
would clear `targetYield` with it, so clearing is per field. A stored or returned workflow
keeps a nullable `targetYield`. `context.grinderRpm` is an optional non-negative integer recorded by the workflow; it is never inferred from a connected grinder observation or catalog UI increment. When a shot is stored, its workflow context (including RPM and namespaced `extras`) is detached as historical data, while `grinderId` remains only a catalog reference and linked burrs are resolved for that new shot.
Requests may wait behind machine I/O; the server does not debounce high-frequency
input, so clients should throttle controls themselves. Bodies larger than 1 MiB return `413`,
requests beyond the eight-entry active/queued limit return `429`, and requests waiting more
than 30 seconds for execution return `503` without being applied. Machine-write failures
return an error before the controller workflow is committed. Multi-step machine writes may
be partially applied, and retrying the same request re-attempts the requested settings.
Request bodies have a 30-second read timeout; body-read failures return `408`
without poisoning later queued mutations. DE1 writes allow one active operation and
32 pending operations; a full device queue returns `503`. Pending rinse, steam, and
hot-water settings coalesce by component, and a superseded workflow request returns
`409`. A replaceable setting may reconcile after reconnect only when the machine
identity matches; failure to reconnect within the bounded wait returns `503`.
Imperative writes are not replayed after a disconnect. In each failure case, the
workflow is not committed. A `stopAtTemperature`-only workflow change never touches
the DE1 directly — the Bengle bridge applies it
asynchronously — so it commits even while no machine is connected.

Workflow numeric settings are not constrained by guessed REST `minimum` or
`maximum` values. The consumer skin offers 1–10 ml/s for `hotWaterData.flow`,
including the model default of 10 ml/s, but finite values outside that
recommendation are preserved rather than clamped. The packed DE1
protocol has separate unsigned-byte capacities and conditional steam semantics;
those encoding limits are not API validity claims. See
[workflow-numeric-limits.md](workflow-numeric-limits.md) for the field inventory
and evidence.

#### Workflow profile hash

The workflow JSON returned by `GET` and `PUT /api/v1/workflow`, by the
`/ws/v1/app/events` `workflow` payload, and by the plugin `workflowUpdated`
event is one serialization, so all of them agree. It carries a top-level
`profileHash`: the content hash of the `profile` embedded in that same object,
computed by the host with the existing profile identity algorithm and in the
existing record-ID format (`profile:` plus 20 lowercase hexadecimal characters,
see [Profiles.md](Profiles.md#hash-types)). It is not a workflow ID, not the
metadata or compound hash, and not a lookup of a stored profile record: an
unsaved, edited or imported workflow is described by the profile content it
currently carries.

Because the hash covers execution fields only, renaming the profile or editing
its `title`, `author` or `notes` keeps the value, while changing `steps`,
temperatures, targets, `version` or `beverage_type` changes it. Two workflows
whose profiles differ only in presentation therefore share one `profileHash`.
The value is derived, never stored as authority: hosts ignore a `profileHash`
supplied in a `PUT` body and recompute it from the resulting `profile`, and a
missing or malformed `profile` still fails the existing validation instead of
producing a hash. Stored shot and steam records may carry the value captured
with them, and older records omit it, so readers must tolerate its absence.
A consumer that needs the exact profile identity reads this field instead of
matching on a title or guessing a stored-record identity.

### Beans

Bean, bean-batch, and grinder updates use tri-state patch semantics: omitted
fields preserve stored values, explicit `null` clears nullable fields, and
supplied values replace them. Explicit `null` for non-nullable fields returns
`400`.

`POST /api/v1/beans` requires `roaster` and `name`. Each must be a JSON string
that is non-empty after trimming; a missing, `null`, non-string, empty or
whitespace-only value returns `400` with
`{"error":"Invalid request","message":"<field> is required"}` and creates no
bean. Accepted values are stored as supplied, without trimming.

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/beans` | List all beans | `beans_handler.dart` |
| POST | `/api/v1/beans` | Create bean | |
| GET | `/api/v1/beans/:id` | Get bean | |
| PUT | `/api/v1/beans/:id` | Update bean | |
| DELETE | `/api/v1/beans/:id` | Delete bean | |
| GET | `/api/v1/beans/:id/batches` | List batches for a bean | |
| POST | `/api/v1/beans/:id/batches` | Create batch | |
| GET | `/api/v1/bean-batches` | List batches across all beans | |
| GET | `/api/v1/bean-batches/:id` | Get batch | |
| PUT | `/api/v1/bean-batches/:id` | Update batch | |
| DELETE | `/api/v1/bean-batches/:id` | Delete batch | |

`DELETE /api/v1/beans/:id` deletes the bean and every batch it owns, archived
batches included, in one transaction, so a failing statement rolls the whole
deletion back. Foreign-key enforcement stays enabled and no schema migration is
involved. Historical shots are preserved: their recorded `beanBatchId`,
workflow, annotations, measurements, and timestamps are neither deleted nor
rewritten, which keeps history serving a batch that no longer exists.

### Grinders

The singular `/api/v1/grinder/*` surface controls the one selected runtime
`GrinderDevice`:

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/grinder/info` | Runtime `deviceId`, unchanged command capabilities, optional observations, effective controls and available plugin surfaces | `grinder_handler.dart` |
| GET | `/api/v1/grinder/state` | Latest validated grinder snapshot | |
| PUT | `/api/v1/grinder/state/grinding` | Start grinding | |
| PUT | `/api/v1/grinder/state/idle` | Stop grinding | |
| PUT | `/api/v1/grinder/setting` | Set a string setting (`{"setting":"12.3"}`) | |
| PUT | `/api/v1/grinder/rpm` | Set a nonnegative integer RPM (`{"rpm":1200}`) | |
| WS | `/ws/v1/grinder/snapshot` | Snapshot-only stream across disconnect and replacement | |

No connected grinder returns 503. Unsupported declared operations return an
error with `code: "unsupported_operation"`. Effective descriptors validate
string settings and integer RPM before invoking the driver; rejected values
return `code: "invalid_argument"` without clamping or rewriting. Numeric
settings require a finite parsed value within inclusive bounds; enumerated
settings match exactly; opaque settings accept any string. `step` is a display
hint, never a rounding rule. Without descriptors, v1 commands remain valid.

`observations`, when present in info, lists independently declared `setting`
and/or `rpm` observations; it is omitted when none are declared. These declarations
do not enable commands or create writable controls. Snapshot `observedSetting`
(string) and `observedRpm` (nonnegative integer) report only declared observations.
They are omitted when unavailable for that snapshot, never defaulted or carried
forward. Drivers decide freshness in an active session; the host fences stale,
disconnected, retired and superseded sessions. Existing `setting` / `rpm` retain
v1 semantics and require their existing command capabilities in plugin publications.
Observations are runtime-only and are not saved to shot history or equipment records.

`controls` is omitted when no descriptors exist. `surfaces` is omitted when
none are declared, or `[]` when declared surfaces are temporarily hidden.
Plugins update session info through `context.publishInfo({controls, surfaces})`,
not snapshot `context.publish({state, setting, rpm, observedSetting, observedRpm})`. Info and snapshot publication
share connection authority and cleanup; invalid info preserves accepted values.
Each surface has a host-owned role and a host-built same-plugin `href` with the
runtime `deviceId` query-encoded once; do not treat that identity as a persisted
Grinder UUID. The API exposes no vendor command or catch-all route.

New snapshot WebSocket subscribers immediately receive the selected grinder's
current snapshot when available. Disconnect and replacement clear the retained
snapshot; disconnected subscriptions stay silent and never receive stale or
null frames.

This runtime identity is deliberately separate from persisted equipment. A
persisted `Grinder.id` is a UUID used by the plural `/api/v1/grinders` CRUD
surface and workflow metadata. A runtime grinder has a transport/plugin
`deviceId`. `preferredGrinderDeviceId` stores that runtime ID for connection
from normal scan results; it is never a persisted `grinderId`.

### Grinder Records

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/grinders` | List all grinders | `grinders_handler.dart` |
| POST | `/api/v1/grinders` | Create grinder | |
| GET | `/api/v1/grinders/:id` | Get grinder | |
| PUT | `/api/v1/grinders/:id` | Update grinder | |
| DELETE | `/api/v1/grinders/:id` | Delete grinder | |

### Settings

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/settings` | All app settings (gateway, theme, language, charging, devices, etc.) | `settings_handler.dart` |
| POST | `/api/v1/settings` | Update settings (partial, key-by-key); while extension management protection is ON, `webUiPath`, a changed `defaultSkinId`, a changed `allowedHostNames` and turning `automaticUpdateCheck` on need an `extensions:manage` token ([details](#extension-management-authorization)) | |

Settings fields include: `gatewayMode`, `themeMode`, `language`, `logLevel`, `weightFlowMultiplier`, `volumeFlowMultiplier`, `hotWaterFlowMultiplier`, `scalePowerMode`, `blockOnNoScale`, `blockTareDuringShot`, `stopHotWaterAtWeight`, `preferredMachineId`, `preferredScaleId`, `preferredGrinderDeviceId`, `defaultSkinId`, `automaticUpdateCheck`, `allowedHostNames`, `chargingMode`, `nightModeEnabled`, `nightModeSleepTime`, `nightModeMorningTime`, `lowBatteryBrightnessLimit`, `keepAwake`, `simulatedDevices`.

`allowedHostNames` (array of strings, default `[]`): extra DNS names the API
and skin servers answer besides numeric addresses, `localhost`, `.local` names
and the device's own host name (see [Browser origins](#browser-origins)). At
most 32 names of dot-separated DNS labels; they are stored lower-case without a
trailing dot, and an IP address or any other value is a `400`. A change needs an
`extensions:manage` token in protected mode and, like every write, is refused
from a foreign browser origin. The same list is editable under Settings >
Security > Allowed host names. Only list names you control: pages on these
names at trusted ports can call the API using the same name.

Android session-only USB IDs are usable for the current attachment but are not durable device identities. Writing one to `preferredMachineId` leaves the existing preference unchanged. For `preferredScaleId`, a currently discovered, protocol-identified serial-less USB Half Decent Scale is saved as the durable family selector `usb-hds:any`; unsupported or absent session-only scale IDs return `400`. Clients may also save `usb-hds:any` directly without a connected scale. `null` still clears either preference.

The USB HDS family preference auto-connects only when a completed scan finds exactly one matching scale not reserved as auxiliary. Multiple matches require explicit selection; early-connect optimizations do not choose the first family match. Stable USB serial identities, BLE scales and Wi-Fi scales retain exact-device preferences.

For existing clients comparing settings and inventory IDs, `GET /api/v1/settings` presents the family preference as the current attachment ID when exactly one protocol-identified serial-less USB HDS is discovered. With none or multiple matches it returns `usb-hds:any`; this selector is not a device ID and must not be used in addressed routes. This readback is presentation only: stored settings and backups retain `usb-hds:any`, device inventory IDs remain unchanged, and no connection role is assigned. Device inventory coalesces a remembered canonical USB record with a live session-only machine only after that attachment supplies the matching descriptor serial. The working session keeps its ID until a safe reconnect.


`stopHotWaterAtWeight` (boolean, default `true`): when on and a scale is connected, hot-water dispensing tares the scale and stops at the configured hot-water `volume` target treated as grams (mirrors the espresso stop-at-weight). The machine's own volume/time stop remains a backstop, and the value is ignored in `full` gateway mode (a skin owns the machine). `hotWaterFlowMultiplier` (number, default `0.3`) is the seconds-of-lookahead applied to scale weight flow for that stop — separate from `weightFlowMultiplier` because hot water dispenses with a different pump/flow profile than espresso. See [DeviceManagement.md](DeviceManagement.md#hot-water-stop-at-weight).

`blockTareDuringShot` (boolean, default `false`): when on, `PUT /api/v1/scale/tare` is rejected with `400` (`type: "block_tare_during_shot"`) while an **app-tracked** espresso shot is actively brewing (any `ShotState` other than `idle`/`finished`). Prevents a stray programmatic tare (skin, external client) from re-zeroing the scale mid-pour and wrecking stop-at-weight. Does not affect the shot sequencer's own arm-before-pour tare or a manual tare via the scale's physical button — those never go through this endpoint. **`full` gateway mode is an explicit policy exemption**: the skin owns the shot there, so this lockout never blocks a tare in that mode, regardless of any app-tracked (including stale or unexpected) shot state.

### WebUI & Skins

| Method | Path | Description | Handler | Token |
|--------|------|-------------|---------|-------|
| GET | `/api/v1/webui/skins` | List installed skins (each with actionable `id` and declared `manifestId`) | `webui_handler.dart` | |
| GET | `/api/v1/webui/skins/:id` | Get skin details by actionable installation `id` | | |
| GET | `/api/v1/webui/skins/default` | Get default skin | | |
| PUT | `/api/v1/webui/skins/default` | Set default skin (`{skinId}`) | | required |
| POST | `/api/v1/webui/skins/install/github-release` | Install from GitHub release; optional `adoptInstallationId` | | required |
| POST | `/api/v1/webui/skins/install/github-branch` | Install from GitHub branch, persist its source for update checks; optional `adoptInstallationId` | | required |
| POST | `/api/v1/webui/skins/install/url` | Install from ZIP URL; optional `adoptInstallationId` | | required |
| DELETE | `/api/v1/webui/skins/:id` | Remove the exact installed skin `id` | | required |
| POST | `/api/v1/webui/skins/update` | Check the configured and recorded skin sources for updates; returns per-item `results` | | required |
| GET | `/api/v1/webui/server/status` | Server status (`{serving, path, port, ip}`) | | |
| POST | `/api/v1/webui/server/start` | Start serving default skin through the port 3000 entry point | | required |
| POST | `/api/v1/webui/server/stop` | Stop serving | | required |
| GET | `/api/v1/webui/skin-assets/:id/:filepath` | Fetch a file from another installed skin (cross-skin asset sharing) | | |

Rows marked `required` need a bearer token scoped `extensions:manage` while extension management protection is ON, and need none while it is OFF (the default); see [Extension management authorization](#extension-management-authorization).

`POST /api/v1/webui/skins/update` returns `200` with `{message, results}` when the
check runs to completion, even if some skins fail. Each `results` entry has
`item`, `status` (`updated`, `alreadyCurrent`, or `failed`), and an `error`
string only when `status` is `failed`. Skin entries also return the exact
actionable installation `id` and declared `manifestId` when the item addresses
an installed copy; plugin update results keep their existing shape. A `500`
now means the check itself could
not run, not that some items failed. A manual call answers regardless of the
`automaticUpdateCheck` setting, which governs only the app's own scheduled
checks (app, skin, plugin and firmware metadata checks) and never a manual call.

Skin `id` is the unique actionable installation identifier used by every skin
route; `manifestId` is the id declared inside the installed package and may be
shared by independent installations from different distribution sources.
Historical installations keep their existing `id`. Every new user installation
receives a distinct source-qualified `id` (or an independent local id for a
local import) instead of the bare declared manifest id and is never selected
automatically; asset seeding, configured bundles and the canonical publisher of
the packaged original keep their canonical id. Reads,
default selection, removal, update results and `/skin-assets/:id/:filepath`
address exact installations; a removed or stale `id` returns `404` and never
falls back to an unrelated fork. Removing the selected installation persists a
deterministic fallback when another usable installation remains. Cross-skin
assets resolve the exact `id` for both source-qualified and historical copies.

The individual remote install routes accept an optional `adoptInstallationId`
body field in addition to their existing fields. It explicitly adopts an
unprotected local or detached installation with the same declared `manifestId`
from an unclaimed distribution source, preserving its `id` and selection. A
normal install never adopts by manifest id alone; invalid, stale, already-bound,
mismatched or racing adoption targets are rejected without changing files or
metadata. Every successful install response includes the exact actionable `id`
and `manifestId`. Install errors and logs never include URL query secrets or
fragments.

`GET /api/v1/webui/skins` and `GET /api/v1/webui/skins/:id` report installed
state only. `version` is read from the installed skin's `skin-manifest.json`
(falling back to `manifest.json`) and is `null` when the manifest omits it, so a
client shows an unknown version instead of inferring one from a release tag,
`sourceUrl`, `commitHash`, an `ETag` / `Last-Modified` header or
`reaMetadata.lastChecked`. Both GET routes are strictly read-only: they never
contact GitHub or another source and never install anything, and they keep
reporting the installed version immediately after an update and across an app
restart. `POST /api/v1/webui/skins/update` is the only skin API operation that
checks the configured sources and recorded user sources for updates and
installs eligible changes. The individual install routes
(`/install/github-release`, `/install/github-branch`, `/install/url`) install
one explicitly requested source rather than running the batch update check.

### Plugins

| Method | Path | Description | Handler | Token |
|--------|------|-------------|---------|-------|
| GET | `/api/v1/plugins` | List all plugins (with `loaded`, `autoLoad`, `source`, `pendingUpdate` fields) | `plugins_handler.dart` | |
| GET | `/api/v1/plugins/:id/settings` | Get plugin settings; secure fields return `{isSet}` only | | |
| POST | `/api/v1/plugins/:id/settings` | Patch plugin settings (omitted preserves, `null` clears), reload the plugin if loaded, and return a redacted result | | required |
| POST | `/api/v1/plugins/:id/enable` | Load plugin + enable auto-load | | required |
| POST | `/api/v1/plugins/:id/disable` | Unload plugin + disable auto-load | | required |
| DELETE | `/api/v1/plugins/:id` | Remove plugin (unload + delete files) | | required |
| PUT | `/api/v1/plugins/:id/source` | Create or overwrite `manifest.json` + `plugin.js` | | required |
| PUT | `/api/v1/plugins/:id/machine-control` | Body `{"granted": false}`: revoke the plugin's grant for `fetch` writes to `/api/v1/machine/*`. Granting is native Settings on the device only; `{"granted": true}` answers 403 `machine_control_forbidden` ([details](Plugins.md#machine-control-grant)) | | required |
| POST | `/api/v1/plugins/install` | Not supported — returns 501 naming the GitHub endpoints | | required |
| POST | `/api/v1/plugins/install/github-release` | Install from a GitHub release asset; tag must equal the manifest version | | required |
| POST | `/api/v1/plugins/install/github-branch` | Install from a GitHub branch; the resolved commit drives updates | | required |
| POST | `/api/v1/plugins/update` | Check every GitHub-backed plugin for updates; returns per-item `results` | | required |
| POST | `/api/v1/plugins/:id/update/approve` | Install an update that asks for new permissions | | required |
| ANY | `/api/v1/plugins/:id/:endpoint` | Plugin HTTP endpoint; requires `api` and returns 403 without it | | |
| WS | `/ws/v1/plugins/:id/:endpoint` | Plugin WebSocket endpoint | | |

Rows marked `required` need a bearer token scoped `extensions:manage` while extension management protection is ON, and need none while it is OFF (the default); see [Extension management authorization](#extension-management-authorization).

`POST /api/v1/plugins/update` returns `200` with `{message, results}` when the
check runs to completion, even if some plugins fail. Each `results` entry has
`item`, `status` (`updated`, `alreadyCurrent`, `pendingApproval`, or `failed`),
and an `error` string only when `status` is `failed`. A `500` now means the
check itself could not run, not that some items failed.

For plugin HTTP and WebSocket endpoint routes, `id` and `endpoint` are opaque
URI path components. Clients percent-encode each once; the handler decodes each
once before lookup or subscription matching. Generated device surface hrefs
already encode these components, including spaces and literal percent signs.

Plugin setting updates use patch semantics for every field: an omitted field
preserves the existing value, a field sent as `null` clears it, and a secure
field sent as its returned `{ "isSet": true|false }` object preserves the
stored credential. Secure values are never returned by either endpoint,
including the POST response.

Plugin manifests may declare `notifications` for the generic native notification
contract documented in `Plugins.md`. It adds no REST or WebSocket route and does
not grant arbitrary native navigation or execution.

### Display

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/display` | Display state (brightness, wakelock) | `display_handler.dart` |
| POST | `/api/v1/display/brightness` | Set brightness | |
| POST | `/api/v1/display/wakelock` | Request wakelock override | |
| DELETE | `/api/v1/display/wakelock` | Release wakelock override | |

### Presence & Sleep

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| POST | `/api/v1/machine/heartbeat` | Signal user presence (keep-alive) | `presence_handler.dart` |
| GET | `/api/v1/presence/settings` | Get presence/sleep settings | |
| POST | `/api/v1/presence/settings` | Update presence/sleep settings (validated — see below) | |
| GET | `/api/v1/presence/schedules` | List wake schedules | |
| POST | `/api/v1/presence/schedules` | Create wake schedule | |
| PUT | `/api/v1/presence/schedules/:id` | Update wake schedule | |
| DELETE | `/api/v1/presence/schedules/:id` | Delete wake schedule | |

`POST /api/v1/presence/settings` validates its body before persisting anything:

| Field | Accepted | On anything else |
|---|---|---|
| `userPresenceEnabled` | a boolean | `400`, nothing stored |
| `sleepTimeoutMinutes` | a JSON integer | `400`, nothing stored |

Integer values for `sleepTimeoutMinutes` are normalized into **0..240**. `0` disables the app-side
idle sleep timer. Partial updates are supported — fields are optional. Invalid field types in the
same request prevent all fields from being stored (validation is atomic).

### Sensors

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/sensors` | List connected sensors | `sensors_handler.dart` |
| GET | `/api/v1/sensors/:id` | Get sensor manifest | |
| POST | `/api/v1/sensors/:id/execute` | Execute sensor command | |

#### Bengle puck estimator

A Bengle that streams `BengleEstSample` frames publishes them as a sensor. Its id is
`<machineDeviceId>-puckestimator` and its name is `Bengle Puck Estimator`. It exposes no commands.
Read its manifest at `GET /api/v1/sensors/:id` and stream it at `/ws/v1/sensors/:id/snapshot`.

Channels: `r1` (bar·s/mL), `r2` (bar·s²/mL²), `compliance` (mL/bar), `confidence`, `lag` (s),
`lagConfidence`, `sigmaQ` (mL/s), `absorbedVolume` (mL), `lastPauseTau` (s), the four `collapse*`
detector channels, and `hydraulicPowerMeasured` (W, firmware rev 3 and later), plus `timestamp`,
`rev` and `flags`. A channel the firmware does not report is omitted, never sent as `null`.

`r1`, `r2` and `hydraulicPowerMeasured` are the measured counterparts of `loadImpedanceDerived`,
`puckResistanceDerived` and `hydraulicPowerDerived` on `MachineSnapshot` — same quantity, same units,
but computed from the flow through the puck instead of the reported group flow. Prefer the measured
channel when the machine offers it. The two sources gate differently, so they go absent at different
moments in a shot, and a client that switches source mid-shot sees the gaps move.
Plugin-backed sensors registered through `host.devices` use this same API and
the device inventory. Their stable IDs have the form
`plugin:<pluginId>:<driverId>:<instanceId>`. Sensor manifests expose command
result schemas as `resultsSchema`. See `Plugins.md` for registration and
lifecycle rules.

#### `Bengle EBus Tap` sensor

The Bengle EBus tap (USB interface `2` of a composite Bengle, VID `0x2e8a` /
PID `0x000a`) is exposed through the generic Sensors surface — no new REST
path. Manifest:

```json
{
  "name": "Bengle EBus Tap",
  "vendor": "Decent Espresso",
  "data": [{"key": "bytes", "type": "string", "unit": "base64"}],
  "commands": [{"id": "write", "paramsSchema": {"bytes": "string"}}]
}
```

`GET /api/v1/sensors` lists the tap under its stable ID
`usb-2e8a-a-<serial>-if02`. Each frame on `/ws/v1/sensors/<id>/snapshot` is one
serial read chunk:

```json
{"timestamp": "2026-08-31T12:34:56.789Z", "bytes": "tp4..."}
```

`bytes` is standard base64; concatenating decoded chunks reproduces the exact
serial byte stream. Chunk boundaries carry no protocol meaning.

Raw write base64-decodes `bytes`, writes exactly those bytes to the tap, and
returns the byte count written:

```text
POST /api/v1/sensors/usb-2e8a-a-<serial>-if02/execute
{"commandId": "write", "params": {"bytes": "AO4A"}}
→ {"status": "ok", "result": {"bytesWritten": 3}}
```

Malformed or missing base64 is rejected before any write. The tap is
single-owner: no other reader may hold the port while Decaid owns it.

### Key-Value Store

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/store/:namespace` | List keys in namespace (or `?full=1` for the whole namespace) | `kv_store_handler.dart` |
| GET | `/api/v1/store/:namespace/:key` | Get value | |
| POST | `/api/v1/store/:namespace/:key` | Set value | |
| DELETE | `/api/v1/store/:namespace/:key` | Delete key | |

`GET /api/v1/store/:namespace?full=1` returns the entire namespace as a `{key: value}` map in one request instead of one GET per key. It sends an `ETag`, so a repeat request with `If-None-Match` returns `304 Not Modified` when nothing changed — cheap to poll. Without the flag the endpoint returns just the array of keys.

Every `/api/v1/store` route shares plugin storage's coordinator (`host.storage` uses the plugin id as its namespace; namespaces are matched by the Hive box they open, so case-insensitively, and `default` is the same namespace as `kvStore`). A write runs after earlier writes to the same key, including plugin writes. When a request cannot run, nothing is read or written and the response is `{"error": <code>, "message": <fixed text>}`:

| Status | `error` | Meaning |
| --- | --- | --- |
| 400 | `invalid_key` | The key is longer than 255 bytes of UTF-8, which Hive cannot store. |
| 503 | `maintenance` | A backup import or data sync is restoring this namespace; retry later. |
| 503 | `quarantined` | An earlier write to this key timed out and has not settled; retry later. |
| 503 | `capacity` | The namespace already has 32 outstanding storage operations. |
| 504 | `timeout` | A read did not finish within 5 seconds, or a write could not start within 5 seconds and was not applied. |
| 504 | `write_indeterminate` | The write started but did not settle within 5 seconds; it may still be applied, and the key stays quarantined until it settles. |
| 500 | `storage_error` | The storage backend failed, or a `GET` value cannot be encoded as JSON. |

`GET` routes report `maintenance`, `capacity`, `timeout` and `storage_error` the same way, and `invalid_key` for a single key. A `GET` admitted before a restore started is not waited for and can observe the namespace while it is restored.

### Data Management

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/data/export` | Export full backup as ZIP | `data_export_handler.dart` |
| POST | `/api/v1/data/import` | Import from ZIP (raw bytes, `Content-Type: application/zip`) | |
| GET | `/api/v1/data/import/:id` | Poll temporary deferred import status | `data_export_handler.dart` |
| DELETE | `/api/v1/data/import/:id` | Cancel temporary deferred import | `data_export_handler.dart` |
| POST | `/api/v1/data/import/:id/cancel` | Cancel temporary deferred import (alias) | `data_export_handler.dart` |
| POST | `/api/v1/data/sync` | Sync with another Bridge instance | `data_sync_handler.dart` |

Sync accepts `target` (URL), `mode` (`pull`, `push`, `two_way`), `onConflict` (`skip` or `overwrite`), and `sections` (profiles, shots, workflow, settings, store, steams, beans, grinders). The `target` must be an HTTP/HTTPS origin with no path, query, or fragment; a trailing slash is accepted and equivalent, and IPv4, hostname, and IPv6 hosts are supported. Other forms return `400` before any network request. `sections` is optional for all three modes; omission means all locally registered sections. An explicitly empty or malformed list, or unknown section, returns `400` before any network request. Duplicate names are deduplicated in first-occurrence order.

Sync responses use semantic results rather than transport status alone. Each direct section under `pull.<section>` and `push.<section>` remains available and gains `status` (`complete`, `partial`, or `failed`). Additive phase metadata is under `phases.<phase>` with `status`, `complete`, and `partial`; fatal phase details remain available at the legacy `pull` or `push` path and are repeated under `phases`. Skipped-push reasons are reported under `phases`. A phase is complete only when every expected section is represented without errors. Warnings, conflict skips, and zero imported records do not make a valid section partial. Section errors with progress are partial; errors without progress are failed. Partial imports are not transactional.

In `two_way` mode, push runs only after every expected pull section completes by default. Set `continueOnPullFailure: true` to explicitly continue after a partial or failed pull; a pending pull is never eligible for push, even with continuation enabled. The option is limited to `two_way` and is never inferred from overwrite handling. A complete operation returns `200`, a pending pull or two-way operation returns `202`, an incomplete single-direction operation returns `502`, and an incomplete two-way operation with meaningful progress returns `207`; a two-way operation with no complete or partial phase returns `502` (its body may still report `partial` only when meaningful progress exists). Legacy flat and structured remote import responses, including legacy pending pull outcomes, are supported, but malformed, contradictory, hybrid, missing-section, and HTTP `200` responses with embedded errors are not treated as success.

Backups are ZIP archives with one JSON file per registered section:
`profiles.json`, `shots.json`, `workflow.json`, `settings.json`, `store.json`,
`steams.json`, `beans.json`, and `grinders.json`. `store.json` retains its
namespace map and may add an `ownership` array containing validated plugin ID
and namespace claims. Ownership metadata is additive and is not trusted until
validated; legacy archives without it remain importable. Ordinary plugin
storage is eligible for backup and may contain sensitive values, so archives
must be handled accordingly. The separate secure credential store, including
secure plugin settings, is never exported or restored. Import matches files by their
registered section names; unknown files are ignored, but an archive must contain
at least one recognized selected section. `metadata.json` is not payload:
metadata-only, empty, and unknown-only archives return `400`. Metadata is
optional for legacy archives without it. When present, its JSON and
`formatVersion` are validated before any section is imported. ZIP integrity and
structural JSON are validated for every selected section before storage is
mutated; any failure returns `400` without importing a section. Semantic record
errors are processed independently and are not transactional, so successful
sections are not rolled back when another section reports semantic errors.
`store.json` is imported first and holds plugin storage's maintenance boundary
for the namespaces it restores. If that boundary is refused, because a write to
one of those namespaces is still unresolved, no section is imported and every
selected section reports the refusal; retry once plugin storage settles or after
restarting the app. Previously running plugins that reload after a successful
restore are restricted generations: registration, logging, storage, timers and
passive events remain available, but restore-triggered startup code and delayed
continuations cannot use fetch, local API, Decent proxy, or unscoped transport
to initiate device or machine actions. A distinct host-admitted device
connect may use only its existing invocation/session-scoped capability; it does
not permanently authorize the restored generation. Cleanup retains its normal
stop, abort, disconnect and transport-settlement behavior.
Export is atomic: if any requested
section fails to export, the request returns an error identifying the failed
section(s) and no partial ZIP is returned. In protected mode, plugin-owned
storage that the caller is not authorized to read is omitted from `store.json`
and reported only by the generic `omissions: ["protected_plugin_storage"]`
flag; no protected namespace or value is disclosed. A resulting import or sync
that cannot complete all selected work reports an incomplete status rather than
success. Export authorization is linearized by reading the ownership snapshot
and authorization decision before section serialization; the ZIP is serialized
against that snapshot. Ownership is rechecked after ZIP finalization and again
immediately before HTTP response delivery (after the file-length await) or
before a sync push starts its request body. A post-serialization ownership
change disposes the temporary archive and refuses delivery with retryable
`409` / `ownership_changed` and the generic message `ownership changed during
export; retry`; no protected value, namespace, or plugin identity is included.

`POST /api/v1/data/import` preserves its section-keyed response body. `200`
means at least one recognized section was processed and every processed section
completed without errors. `202 Accepted` means the selected import was deferred
as one pending session-scoped operation because plugin storage was not yet safe
to restore; this includes an affected plugin generation with a live
host-admitted driver connection or session. Live sessions remain open and are
never interrupted, disconnected, or replayed. The body contains a temporary
opaque `importId` and a non-sensitive message that does not disclose protected
plugin identities. No section is applied before execution. Poll
`GET /api/v1/data/import/:id` (202 while pending, 200 at a terminal outcome) and
cancel with `DELETE /api/v1/data/import/:id` or
`POST /api/v1/data/import/:id/cancel`. Only one pending archive is retained;
status and bearer credentials are session-only, and current authorization,
ownership, eligibility, and safety are revalidated before execution. While a
pending dispatched write is settling, the status response may include
`cancellationRequested: true`; terminal outcomes remain `completed`, `cancelled`,
or `failed`. A failed terminal outcome may retain section-level `partial`
progress and imported/skipped counts; cancelled and failed imports never claim
success. Missing, invalid, or incorrectly scoped credentials return
401 on status and cancellation routes; browser-origin refusals remain 403.
Unknown IDs are 404 and the status/cancel routes use the current
extension-management authorization policy.

`207 Multi-Status` means at least one processed section contains errors;
successful sections, counts, warnings, and errors are all retained. Warnings
and conflict-strategy skips alone still return `200`. Clients must inspect both
the HTTP status and each section result. Invalid backup archives return `400`
with `error` and `message`. Only an archive that exceeds the 4096-entry safety
limit includes `reason: "too_many_entries"`; other invalid archives and `400`
responses omit `reason`.

Data sync preserves the same phase distinction. A complete pull or push is
represented by `200`. An incomplete single-direction sync returns `502`, even
when its body reports semantic `partial` progress. A two-way sync returns `207`
when it has meaningful progress but is incomplete; a two-way sync with no
complete or partial phase returns `502`. Phase results remain under `pull` and
`push`, including successful sections and fatal error details.

### Bounded-memory transfer (issue #555)

Backup export, import, and sync stream data instead of buffering whole
archives in memory; peak memory scales with one page of records and one JSON
record, never with backup size.

- **Export** streams each section (records paged via stable keyset cursors)
  through a file-backed ZIP writer (raw deflate via `dart:io`, data
descriptors, central directory written last) and serves the completed
temporary ZIP with `Content-Type: application/zip`, `Content-Disposition:
attachment`, and `Content-Length`. The archive is atomic: a failing section
returns an error and no partial ZIP.
- **Import** streams the request body into a temporary ZIP (never
`read().toList()`), opens it with `InputFileStream` / `ZipDecoder`, and writes
one selected entry at a time to a bounded temporary JSON file for incremental
parsing. Every selected entry is structurally validated before the record-import
pass begins. ZIP bombs, duplicate names, encrypted/unsupported entries, CRC
failures, truncation, Zip64, and malformed JSON all fail safely. A 30-second
idle request body is cancelled with `408`.
- **Sync** pulls stream the remote response into a temporary ZIP; pushes
export locally and stream the file with a known content length. The push uses
this same ownership snapshot linearization: ownership is read before section
serialization, checked after ZIP finalization, and checked again immediately
before the request body is sent.
- **Native transfer** downloads the localhost export into a temporary file
(validating HTTP status and `application/zip` before presenting a
destination), shares it via the OS share sheet on iOS/Android, and streams
picked files into the import request.

Limits (documented in `assets/api/rest_v1.yml`): request body 2 GiB, entry
count 4096, per-entry uncompressed 1 GiB, total uncompressed 2 GiB,
metadata 64 KiB, per-record 64 MiB (measured in UTF-8 bytes), ZIP header
fields 256 B/64 KiB/64 KiB; sync request body 1 MiB with a 30-second read
deadline, target response 8 MiB; connection 10 s (TCP establishment only — server-side
export/import processing is not counted against it), idle 30 s, and one
deadline (10 min) per phase covering the network stages (upload/download
and response). Timeouts abort the request at the transport level: a
timed-out pull is cut off even while the target is still generating its
export (before headers) and never starts its import; a timed-out push
aborts its upload, and the upload is backpressured so the archive file
is never read ahead of the network. Local export and the pull-side
import run to completion and report their actual results. If the archive
was already fully uploaded before the deadline, the remote outcome is
unknown and the phase reports reason `timeout_unknown`. A generated
archive is also bounded by the 2 GiB import request limit.

### Account

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/account/decent` | Decent account auth status: `{loggedIn}` (true only when stored credentials are accepted by the backend) | `account_handler.dart` |
| POST | `/api/v1/account/shots/share` | Publish an uploaded shot (skin token; HTTP is confirmation-only, the embedded host bridge allows persistent grants) | `shot_publication_handler.dart` |
| GET | `/api/v1/account/proxy/<path>` | Auth-enriching proxy to `decentespresso.com/<path>` | `account_proxy_handler.dart` |
| POST | `/api/v1/account/proxy/<path>` | Auth-enriching write proxy (relays body) | `account_proxy_handler.dart` |
| PUT | `/api/v1/account/proxy/<path>` | Auth-enriching write proxy (relays body) | `account_proxy_handler.dart` |

Linking/unlinking a Decent account is **native-only** — there are no network login/logout routes. Apart from the account proxy, extension management and (in protected mode) the privileged machine routes, the webserver is unauthenticated to non-browser LAN clients (browsers on other origins are refused, see [Browser origins](#browser-origins)), so exposing credential operations would let any LAN client or browser origin store attacker credentials or unlink the account. The status response omits the linked email (PII).

The **proxy** lets clients *use* the account without ever seeing the credentials: it attaches the linked account's credential server-side, forwards to `decentespresso.com` without following redirects, and relays the upstream status + body verbatim. The attached credential is the session's `Authorization: Bearer` while an OAuth session is active and the legacy Basic credential for an account not yet migrated; the `Bearer <token>` the caller presents on this route is Decaid's own local account-proxy token, a different credential that the proxy never forwards and never returns. It requires `Authorization: Bearer <token>`. The account proxy's scopes are independent of [extension management](#extension-management-authorization), which is the other surface with a scope of its own (and needs it only while extension management protection is ON): an `extensions:manage` token cannot use the proxy, and an account-proxy token cannot manage extensions. `GET` requires `account:proxy` (including the skin token injected into served skin pages); `POST`/`PUT` require the stronger `account:proxy:write` scope, so the read-only skin token cannot write. Forwarding is restricted to the `support/api/` prefix. The OpenAPI spec documents the generated-client-safe `/support/api/{endpoint}` form; use this raw catch-all route when a Decent backend path contains additional slashes. Each served skin generation gets a fresh token bound to that skin's immutable consent key; switching or stopping the skin server revokes the previous token. The skin's origin normally remains stable across restarts, with a temporary fallback if its assigned port is occupied; see [Skin Origins and Browser Storage](Skins.md#skin-origins-and-browser-storage). The stable port 3000 entry point redirects without caching to the active origin and is the address to bookmark. The first request from each skin, plugin, or named API client pauses for native approval on the Decaid device. Explicit allow and deny decisions are remembered; a 30-second timeout denies only that request. Responses: 401 (missing/invalid token or no linked account), 403 (token unscoped, path not allowed, or account access not granted). Write-scoped tokens are minted from the account page's API-token UI by enabling "Allow write access". Headless operators can grant session-only access with `--trust-consent=<caller-key>` or `--trust-all-consent`.

**Inactive skin ports redirect to the entry point.** The active skin is served on its own stable origin; a persisted port whose skin is inactive answers only with a `307` `Cache-Control: no-store` redirect back to the port 3000 entry point, preserving host, path and query. That listener serves no skin files and no token, and its origin is never added to the account-proxy allowlist, so an older per-skin bookmark lands on whichever skin is active instead of becoming a dead address. Temporary fallback origins are unstable and are never aliased; see [Skin Origins and Browser Storage](Skins.md#skin-origins-and-browser-storage).

### Other

| Method | Path | Description | Handler |
|--------|------|-------------|---------|
| GET | `/api/v1/info` | Build metadata (version, commit, branch) + gateway LAN IP (`localIp`); responses also carry the additive `x-decaid-listener-id` diagnostic header while this listener is bound | `info_handler.dart` |
| GET | `/api/v1/diagnostics/plugins` | Read-only synchronous stateUpdate timings. Enable **Advanced → Plugin dispatch timing** locally; turning off or restarting clears data. | `plugins_handler.dart` |
| GET | `/api/v1/diagnostics/ble` | Read-only BLE adapter, scan/watch ownership, reconnect policy, cache, and advertisement diagnostics | `ble_diagnostics_handler.dart` |
| GET | `/api/v1/update` | App-update state snapshot (`phase`, `latestVersion`, `releaseNotes`, `releaseUrl`, `installable`). Pure read — no network call; force a re-check via `/ws/v1/update`. | `update_handler.dart` |
| POST | `/api/v1/feedback` | Submit feedback with an authenticated Decent account (creates GitHub issue; optional Support-link status) | `feedback_handler.dart` |
| GET | `/api/v1/logs` | Recent log entries, newest first. Live log + rotated files `log.txt.1..N` are always stitched chronologically; response is a size-bounded tail window (`?kb=N`, default 1024 KB, clamped to 4096 KB). `?order=asc` for original chronological order | `logs_handler.dart` |
| GET | `/api/v1/webview/logs` | WebView console log forwarding, newest first (`?order=asc` for original chronological order) | `webview_logs_handler.dart` |
| POST | `/api/v1/derek/answers/stream` | Relay to the Derek RAG assistant: forwards the JSON body verbatim to `derek.decentespresso.com/api/answers/stream` and pipes the SSE response back unbuffered. No auth (public data). Exists so browser skins avoid Derek's failing CORS preflight. | `derek_handler.dart` |

Online skin/plugin actions, app updates, feedback, and host-side account/Derek
connection failures return plain-language guidance. Transport/parser details stay
in logs. Timeouts and secure-connection failures have distinct messages; connection
errors never assert Wi-Fi is off. JSON fields and upstream passthrough are unchanged.
Plugin validation and downgrade failures retain HTTP 400 and 409, respectively.

Native Android updates download before requesting installation authorization.
If permission is missing, Decaid opens Android's per-source installation settings
directly and resumes the same in-memory attempt when that native activity returns.
Granting permission opens the installer once; denial retains neutral Retry guidance
and the cached APK. Archive preflight checks package and compatible signing identity,
including single-signer forward rotation. Missing or unusable cached files are
rechecked after permission returns; the next Retry downloads a replacement when
validation fails. Android's package installer remains the authority for full APK
integrity and update policy. Pending installation does not survive process restart,
closing its owner cancels the attempt, and launching the installer does not mean
installation has completed.

Missing or incorrectly typed GitHub release, asset, or commit fields are
validation failures (HTTP 400), including when the response is valid JSON.

Skin/plugin batches attempt all items and retain successes. Both update
endpoints return HTTP 200 with per-item `results` (`updated`, `alreadyCurrent`,
`failed`, `pendingApproval`) even when some items fail. HTTP 500 means the overall
checking machinery could not run, not an individual item failure. Background
checks stay quiet; retries are manual.
Failure to persist a plugin's diagnostic `lastError` is logged without stopping
the remaining updates or replacing the original failure in the aggregate.

The feedback `type` is `bug`, `feature`, `question`, `translation` or `other`.
The native Flag Wrong Translations switch sends `translation` feedback without
logs or system information, and only for texts from the app's translation files.

Feedback verifies the stored Decent credentials before uploading attachments,
creating an issue, or contacting Support. Missing, rejected, or unverifiable
credentials return `400` with `success: false`, `error: "Decent account required"`,
and a `message` explaining whether to sign in or retry verification. This applies
to native feedback and the Settings plugin's HTTP submissions. Both UI entry
points offer feedback only while logged in; otherwise they direct users to
Decent Account. Submission always re-verifies credentials, with a 30-second
deadline covering credential reads and the complete upstream response. A timeout
returns `400`, aborts the verification request, and ignores late replies.
Feedback uses the configured native GitHub PAT for GitHub API requests when
present; otherwise it uses the build-supplied feedback credential. PAT failures
never fall back to another identity and advise replacing or removing the PAT in
Advanced Settings. The PAT is never exposed through this API. It is managed only in native
Advanced Settings and stored in the platform secure credential store under a
separate Decaid GitHub namespace; it is not included in SharedPreferences,
settings responses, exports, logs, diagnostics, skins, or plugins. A token is
optional: without one, public metadata requests remain anonymous and feedback
uses the build-supplied credential. With one, GitHub API requests use the
current token immediately, while release archives, ZIPs, and CDN downloads
remain unauthenticated. The token owner is the GitHub identity shown on native
feedback issues and attachment gists. Secure-storage read failures are surfaced
in native settings and do not block app startup; requests retry loading later.

For feedback from outside the Decaid organization, use a personal access token
(classic) with `public_repo`, plus `gist` only for logs/screenshots. The broader
`repo` scope includes public-repository access but also grants private-repository
access and is unnecessary for Decaid. Fine-grained tokens may authenticate and
read metadata, but GitHub restricts their public-organization issue writes for
non-members. Use an expiry and keep tokens private.

Native **Test token** checks an unsaved draft first, otherwise the saved user
PAT, using read-only `GET https://api.github.com/user`. Success verifies
authentication and identity only, not permission to create issues or Gists.
Testing never saves a draft or changes active credentials. No token is required
for public update metadata, and no PAT-testing API is exposed to skins/plugins.

Account failures take precedence over missing GitHub configuration: `503` only
applies after successful account verification. Other submission failures remain
`500`. Trusted-LAN callers use the host's account without separate caller
authentication.
After issue creation, Support linking is best-effort: only the returned
`messageId` is appended to the latest issue body as `**Support message:**`.
Issue creation is submission success even when Support linking fails. A normal
full success returns `201`; if linking fails, the API returns `200` with the
same issue reference plus optional `supportLink: "failed"` and a safe `warning`.
A successful link may include `supportLink: "linked"`; it is omitted when no
Support reference receipt is available.
The Support response contract is `{"messageId":67890}`; no user ID is requested
or retained. The proposed ID format is a positive JSON integer or an ASCII
decimal string of 1-256 digits without leading zeros. The value `1` is reserved
and never published as a message ID. Email addresses, opaque strings, and other
invalid IDs skip linking without failing the created issue. The backend
maintainer must confirm the numeric format, lookup uniqueness, and public safety;
numeric validation alone cannot establish that an ID is safe to publish.
Unexpected response fields are ignored, and raw responses are never
included in logs or errors. Temporary Support acknowledgement `1` means
no message ID is available and skips the GitHub update. A Support outage does
not undo the GitHub issue. No response-mode query parameter is sent.
Support delivery and feedback receipts are separate: a successful legacy opaque
response or an invalid receipt has no message ID and skips linking. It does not
fail delivery-only callers such as the serial-mismatch notification. Non-200
responses and empty/zero acknowledgements still fail delivery.

### Debug (debug builds only)

Only registered when the app is launched with a non-empty `simulate` Dart define. Use `--dart-define=simulate=0` to enable the routes without selecting simulated devices. Returns 404 on production builds.

| Method | Endpoint | Description | Handler |
|--------|----------|-------------|---------|
| POST | `/api/v1/debug/update/force` | Force a fake "update available" so the update API/UI can be tested without a real newer release. Optional query: `version` (default `99.0.0`), `downloadUrl` (default = real latest APK, so the download/install path runs end-to-end). | `debug_handler.dart` |
| GET | `/api/v1/debug/flow-smoothing` | Read process-local display-flow smoothing (`windowMs`, `movingAverageSamples`). | `debug_handler.dart` |
| POST | `/api/v1/debug/flow-smoothing` | Atomically update and reset display-flow smoothing; accepts integer `windowMs` (100–2000) and `movingAverageSamples` (1–50). | `debug_handler.dart` |
| POST | `/api/v1/debug/scale/stall` | Pause mock scale weight emission (stays "connected") | `debug_handler.dart` |
| POST | `/api/v1/debug/scale/resume` | Resume weight emission after stall | `debug_handler.dart` |
| POST | `/api/v1/debug/scale/disconnect` | Simulate scale disconnect (emits disconnected state, stops data) | `debug_handler.dart` |
| POST | `/api/v1/debug/machine/disconnect` | Simulate mock machine disconnect (emits disconnected state, no auto-reconnect) | `debug_handler.dart` |
| GET | `/api/v1/debug/replay/shots` | List the replay simulator's bundled recordings (stable `id` + `profileTitle`) and the current forced selection (`simulate=replay`). | `debug_handler.dart` |
| POST | `/api/v1/debug/replay/shot/{id}` | Force ReplayDE1 to play recording `id` on subsequent pulls (session-only); overrides profile-match/fallback. | `debug_handler.dart` |
| DELETE | `/api/v1/debug/replay/shot` | Clear the forced recording, returning to profile-match/fallback selection. | `debug_handler.dart` |

Mock-scale command endpoints return 400 if no scale is connected or the connected scale is not a `MockScale`. The machine command endpoint returns 400 if no machine is connected or the connected machine is not a `MockDe1`, and 404 for unknown commands (any debug route 404s on production builds).

---

## WebSocket API

All WebSocket endpoints are on port 8080 at `/ws/v1/...`. See [`assets/api/websocket_v1.yml`](../assets/api/websocket_v1.yml) for full schemas.

| Path | Description | Data |
|------|-------------|------|
| `/ws/v1/machine/snapshot` | Machine state stream (~10Hz), including `needsWater`/`refillStopped` when firmware reports a stopped refill kit. Re-binds across a machine reconnect — see [Machine sockets re-bind](#machine-sockets-re-bind-across-a-reconnect). | Temps, pressures, flow, state |
| `/ws/v1/scale/snapshot` | Scale weight/flow stream. Device-provided flow is passed through; weight-only scales use Decaid's estimator. Stays open across scale disconnects; emits `{"status":"connected"\|"disconnected"}` frames on state change. | Weight, flow, battery |
| `/ws/v1/scales/{id}/snapshot` | Addressed raw stream for one connected primary or auxiliary scale (`timestamp`, `weight`, `batteryLevel`, `timerValue`, `flow`). Includes status frames and remains isolated from sibling sessions. | Weight, flow, battery |
| `/ws/v1/machine/shotSettings` | Shot settings changes. Re-binds across a machine reconnect. | Target temp, volume, weight |
| `/ws/v1/machine/waterLevels` | Water level changes. Re-binds across a machine reconnect. | Current/limit levels |
| `/ws/v1/machine/raw` | Raw BLE characteristic data. Re-binds across a machine reconnect; writes go to the currently-bound machine. | Hex-encoded bytes |
| `/ws/v1/machine/shotState` | Shot sequencer state + decision feed: why a step advanced, why the shot stopped. Replays the latest frame on connect; idle between shots; not gated on a connected machine. | `event` (`state`\|`decision`\|`terminal`), `shotId`, shot phase, machine context, `decision {kind, reason, details, data}` |
| `/ws/v1/devices` | Device discovery + `ConnectionManager` status (phase, found devices, ambiguity, errors). Also accepts `scan`/`connect`/`disconnect` commands. | Device list, `connectionStatus` |
| `/ws/v1/sensors/:id/snapshot` | Sensor data stream. Re-binds across replacement or transient removal/re-add of the same sensor ID. | Sensor-specific |
| `/ws/v1/plugins/:id/:endpoint` | Plugin WebSocket proxy | Plugin-specific |
| `/ws/v1/logs` | App log stream | Timestamped log entries |
| `/ws/v1/webview/logs` | WebView console log stream | WebView console messages |
| `/ws/v1/display` | Display state changes | Brightness, wakelock |
| `/ws/v1/update` | App-update state stream. Also accepts `{"command":"check"}` (refused on macOS and on externally managed App Store/TestFlight builds, where the store owns app updates) and `{"command":"install"}` (Android installs; refused elsewhere). Unsupported-platform/build refusals reply `{"error","url"}` carrying `releaseUrl`. Missing Android installation authorization replies only to the requesting client with `{"error":"Installation requires approval on the Android device","reason":"local_approval_required"}`, before any download or settings navigation, without changing the shared update state. Retry explicitly after granting permission locally. | `phase`, `progress`, `latestVersion`, `installable` |
| `/ws/v1/app/events` | Read-only, versioned app lifecycle feed: workflow snapshots/updates and WebUI server readiness. Nothing a client sends is dispatched. See [App lifecycle events](#app-lifecycle-events). | `version`, `id`, `event`, `timestamp`, optional `data` |

### App lifecycle events

`/ws/v1/app/events` is a read-only v1 feed for skins and external API clients. It is not a command
channel: inbound frames are ignored, and subscribing never authorizes skin switching, WebView control
or any other state change. Every frame is one envelope:

```json
{
  "version": 1,
  "id": "b8c5b8a0-9c6a-4a29-8102-73c02ab463e5",
  "event": "webui.server.ready",
  "timestamp": "2026-11-06T07:10:00Z",
  "data": {"skinId": "streamline", "port": 43210}
}
```

- `version` is the envelope schema version (currently `1`); additive `data` fields do not bump it and
  a breaking envelope change does. `id` identifies this occurrence — one live occurrence uses the same
  `id`, `timestamp`, `event` and `data` on every connection. `timestamp` is UTC RFC 3339 at emission.
  `data` is omitted when the occurrence has no payload.

| Event | `data` | When it is published |
|-------|--------|----------------------|
| `workflow.snapshot` | `revision`, `workflow` | Once per subscription, before any live occurrence, with the complete current workflow |
| `workflow.updated` | `revision`, `workflow` | After each committed `WorkflowController` revision, from any source (REST `PUT`, native UI, plugins) |
| `webui.server.ready` | `skinId`, `port` | After the active skin listener and the entry redirect actually serve this generation |
| `webui.server.stopped` | `skinId`, `port` | After the previously serving skin listener actually closed: an explicit stop, replacement, or confirmed closure during recovery |

`revision` is the existing process-local `WorkflowController` revision, which also increments for a
no-op `PUT /api/v1/workflow`; revisions are strictly increasing on one connection and restart from the
new snapshot after an app restart. `workflow` is the same complete JSON the workflow resource exposes.
`skinId` is the authoritative public ID of the served skin from the installed-skin registry (or an
explicit skin ID override) and is omitted when the served directory has no known public ID;
filesystem paths and directory names are never published.

Delivery is best-effort live broadcast. There is no stored history, replay or exactly-once guarantee: an
occurrence published before a subscription is never replayed, and a connection-specific snapshot is not
replay. On reconnect, take the new `workflow.snapshot` as authoritative instead of assuming missed
occurrences, then apply `workflow.updated` in revision order; a dropped connection is recovered by
reconnecting (or by reading `GET /api/v1/workflow`).

Lifecycle accuracy: `webui.server.ready` is never published before both listeners serve — a failed bind
publishes no readiness, and a superseded generation reports no readiness at all. `webui.server.stopped`
carries the skin and port that were actually serving before the shutdown and is published only after that
listener closed: on an explicit stop, on an intentional replacement (the previous server stops before the
new `ready`), and on a replacement that fails and leaves nothing serving (the previous server stops with
no new `ready`). A generation that never became active, or an attempt whose cleanup never served,
reports no stop, and a losing attempt never publishes a stop for the generation that won. Recovery that
only repairs the entry redirect emits no skin lifecycle events. Recovery that confirms closure of a
previously serving skin listener publishes `webui.server.stopped` with its previous identity and port,
then `webui.server.ready` after the replacement serves, even when it reuses the same port. A failed
recovery bind publishes no readiness; retries do not repeat the previous shutdown. Timestamps describe
emission/observation, not an inferred earlier loss time. `webui.server.ready` means the HTTP skin server and entry
redirect serve — not that an embedded WebView adopted the port. No native SkinView readiness event is
defined.

Forward compatibility: consumers must tolerate unknown `event` values, unknown fields inside `data` and
absent optional fields. The catalogue is intentionally small and grows only by additive events.
Existing plugin delivery (`events.machine`, `events.shots`, `events.workflow` including
`workflowUpdated`), other typed WebSocket channels and admission limits are unchanged by this feed.

### Machine sockets re-bind across a reconnect

When a machine reconnects — a power-cycle, a USB re-enumeration, a BLE drop — the app discards the
old machine object and builds a new one. The machine sockets
(`/ws/v1/machine/{snapshot,shotSettings,waterLevels,raw}`) **follow the swap**: the server re-attaches
each open socket to the new machine and frames resume on their own.

For clients this means:

- **Clients do not need to reconnect solely because the machine disconnects.** The socket stays open
  and goes quiet while no machine is connected, then resumes. This mirrors `/ws/v1/scale/snapshot`.
  The existing socket follows a normal machine instance swap, but clients should still reconnect after
  actual WebSocket closure, network failure, or according to their normal liveness policy.
  `/ws/v1/devices` is the authoritative source for machine connection state.
- **No status frame is emitted.** Unlike the scale socket, each machine socket carries exactly one
  payload type per frame, and existing clients parse every frame as that type — a `{"status": ...}`
  frame would break the wire contract. Track link state on `/ws/v1/devices` instead, which reports it
  independently of any machine instance.
- **A gap in frames is not a dead socket.** If a client needs a liveness signal, use `/ws/v1/devices`.
- `/ws/v1/machine/raw` writes are delivered to the machine the socket is *currently* bound to, not the
  one that was present when the socket was opened.
- A `write` response echoes the payload the client submitted, as `payload` in uppercase hex — the
  same encoding a `read` response uses, so a client can correlate **the payload that completed**. It
  does not identify an individual write: two writes carrying the same payload are indistinguishable,
  and the stream is machine-level, so another raw client sending the same payload is equally
  indistinguishable. Clients that ignore `payload` are unaffected.
- If a raw command is sent while no machine is connected, the server replies with
  `{"error": "No machine connected"}` rather than silently dropping it. The socket stays open and
  resumes normal operation when a machine reconnects. Raw commands are not queued for later delivery.

Machine sockets opened before the first machine connection behave like any later disconnected gap:
the socket stays open and remains silent until a machine attaches. No error or status frame is emitted
on the typed telemetry sockets.

### Raw notification semantics

For UnifiedDe1 transports, `/ws/v1/machine/raw` mirrors incoming state info,
DE1/Bengle shot samples, shot settings, water levels and MMR notifications once
at BLE/serial ingress, independently of typed subscribers. Replaying a typed
value, reading an initial characteristic, seeding serial settings or writing
local settings does not synthesize a `notify` frame. Firmware-map and calibration
notifications retain typed-only delivery. Raw command read/write receipts keep
their existing operation types and payload shape.

### Sensor sockets follow replacement

An open `/ws/v1/sensors/:id/snapshot` socket follows the current sensor instance for its ID. When that
sensor is replaced, the server cancels the old data subscription and binds the socket to the replacement.
During a transient removal the socket stays open and silent, then resumes when the same ID returns. The
channel remains sensor-data-only and emits no connection status frames.

The initial lookup is unchanged: opening a socket for an ID that is not present returns
`{"error":"not found"}` and closes the socket.

### `shotState` events

`/ws/v1/machine/shotState` streams the app's shot-sequencer decisions as a single event type
discriminated by `event`. Every frame carries the current shot phase (`state`) and machine context,
so a late joiner gets a coherent view from any single frame; `decision` is non-null only on
`decision`/`terminal` frames.

```json
{
  "event": "decision",
  "timestamp": "2026-06-17T10:32:18.903Z",
  "shotId": "a1b2c3d4-...",
  "state": "pouring",
  "machineState": "espresso",
  "machineSubstate": "pouring",
  "profileFrame": 2,
  "scaleConnected": true,
  "scaleLost": false,
  "machineHasAutonomousSAW": false,
  "decision": {
    "kind": "stop",
    "reason": "targetWeight",
    "details": "Target weight 36.0g reached (projected: 36.4). Stopping shot.",
    "data": {"targetYield": 36.0, "projectedWeight": 36.4}
  }
}
```

- `shotId` equals the persisted `ShotRecord.id`, so the stream can be correlated to the saved shot.
  The final stop reason is also persisted on the record as `stopReason`.
- `decision.reason` is an **open set** — tolerate unknown values. Known reasons: `targetWeight`,
  `targetVolume` (app-side targets), `profileSkip` (app-issued weight skip), `profileAdvance`
  (firmware-natural step exit), `apiStop` / `appStop` (stop command attributed to a REST client /
  the in-app Stop button), `machineEnded` (GHC stop or natural profile completion —
  indistinguishable), `noScale` (blocked by `blockOnNoScale`), `tareUnconfirmed` (with `blockOnNoScale`, the scale
  had not confirmed a zero reading when flow started, so the shot was aborted before liquid reached the cup and
  not saved), `error` / `disconnected` (abnormal
  endings, `event: "terminal"`), `stoppingBackstop` (post-stop settling window closed by the safety
  timer; never the stop reason itself).
- Coverage: the feed reflects app-side sequencing only. In full gateway mode with the app
  backgrounded no sequencer runs (the feed stays `idle`), and on machines with autonomous
  stop-at-weight (Bengle) the final yield stop is firmware-side and reported as `machineEnded`.

### `connectionStatus.error`

When a BLE operation fails (connect timeout, mid-session disconnect, adapter off, permission denied, scan failure, or profile upload failure), the devices WebSocket emits an update with a structured `connectionStatus.error` object. `null` when no error is active.

```json
{
  "kind": "scaleConnectFailed",
  "severity": "error",
  "timestamp": "2026-04-19T07:49:29.025Z",
  "deviceId": "50:78:7D:1F:AE:E1",
  "deviceName": "Decent Scale",
  "message": "Scale Decent Scale failed to connect.",
  "suggestion": "Wake the scale and try again.",
  "details": {"fbp_code": 1}
}
```

See [`assets/api/websocket_v1.yml`](../assets/api/websocket_v1.yml) for the full `ConnectionError` schema. Full `kind` taxonomy, lifecycle rules, and the recommended skin handling pattern are in [`doc/Skins.md`](Skins.md#handling-connection-errors).

---

## Bundled Plugins

### Settings Plugin (`settings.reaplugin`)

Built-in settings dashboard accessible at `/api/v1/plugins/settings.reaplugin/ui`. Provides a web-based interface for app settings, data and more. Its skin and plugin management controls work while extension management protection is OFF and report that they need a token while it is ON (see **Management actions** below).

**Query parameters:**
- `backName` — customizes the back button label. E.g., `/api/v1/plugins/settings.reaplugin/ui?backName=Extracto` shows "Back to Extracto" instead of "Back to WebUI".

**Sections:** REA Application Settings, Battery & Charging, Machine Settings, Machine Advanced Settings, Calibration, Presence & Sleep, Simulated Devices, Web Interface (skin management + server control), Data Management (export/import/sync), Plugin Management, Feedback, About.

**Self-protection:** The plugin management section prevents disabling or removing `settings.reaplugin` itself (UI guard).

**Management actions:** The page's skin and plugin management buttons call routes that need an `extensions:manage` token only while extension management protection is ON (see [Extension management authorization](#extension-management-authorization)). The page holds no token and does not ask for one, so in compatibility mode the buttons apply, and while protection is ON each refused request shows the page's help text asking for the app's own settings or an API token. That includes the skin and plugin **update check** buttons.

### DYE2 Plugin (`dye2.reaplugin`)

Bean and grinder management. Source and documentation: [decentespresso/dye2](https://github.com/decentespresso/dye2).

### Scale information

`GET /api/v1/scale/info` returns optional metadata for the currently connected scale, such as opaque `firmwareVersion`. It returns `503` when no scale is connected. Device inventory remains separate: `/api/v1/devices` and `/ws/v1/devices` describe discovery and connection state only and never include connection-scoped scale metadata.
