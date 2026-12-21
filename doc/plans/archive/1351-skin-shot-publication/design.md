# Skin shot publication API (#1351)

Issue: decentespresso/decaid#1351 (accepted spec, L3, milestone 0.9.5).
Supersedes PR #1352, which granted skin tokens `account:proxy:write` and was
rejected in review 6241075609.

## Goal

A skin can make one of the user's already uploaded shots public on
decentespresso.com and get the public URL back. The account proxy stays
read-only for skins, and existing consent never turns into permission to
publish.

## Upstream facts (from the #1352 investigation, to re-verify live)

- `POST support/api/shot_share?action=share&sn=<serial>&id=<shot id>` marks
  an uploaded shot as shared. The public page is
  `https://decentespresso.com/shot/<serial>/<shot id>`.
- It is the user-facing endpoint with the owner check. Decaid calls it with
  the linked account's own credential and never with an admin token, so
  upstream ownership enforcement still applies.
- `action=unshare` and `action=image` exist and are not exposed.
- Confirmed live 2026-12-18: success is 200 with `url`
  (`/shot/<serial>/<server ts>`), already-shared is 200 with the same `url`,
  an unknown id is 404, and the share `id` is the Decaid shot UUID.

## API

`POST /api/v1/account/shots/share`

Request body (JSON, bounded):

```json
{ "serial": "<machine serial>", "shotId": "<upstream shot id>" }
```

Both fields are validated against strict patterns (serial: the existing
serial format; shot id: digits only). Any other field is rejected. The caller
cannot supply a path, method, action, host or body for the upstream call.
Decaid builds the request itself.

| Status | Meaning |
| --- | --- |
| 200 `{ "shared": true, "url": "https://decentespresso.com/shot/..." }` | Published (url null if the upstream URL is not in the recognized form) |
| 400 | Invalid body, serial or shot id |
| 401 | Missing or invalid bearer token |
| 403 `not_permitted` | Caller type cannot publish |
| 403 `denied` | User denied, or the confirmation expired or was dismissed |
| 404 `shot_not_found` | Upstream has no such uploaded shot for this account (no upload is attempted) |
| 409 `authorization_changed` | Account, skin session, installation or grant changed before dispatch. Zero upstream calls |
| 412 `account_not_linked` / `account_auth_invalid` | No usable linked account |
| 429 `busy` | Another publication confirmation is pending, or the caller is in its denial cooldown |
| 502 `upstream_error` / `outcome_unknown` | Upstream refused, or the network outcome is unknown. Never retried automatically |
| 503 `confirmation_unavailable` | No native UI to confirm with (headless) |

Older Decaid versions answer `404` for this route. Skins treat `404` or `405`
as "not supported" and must not fall back to the account proxy. This goes in
`doc/Skins.md`.

## Callers

Only skin callers (`ProxyCaller.id` starting with `skin:`), using the
existing skin bearer token on the HTTP route. User-managed API-client tokens
and plugins get `403 not_permitted`, so their permissions stay as they are.
The route sits outside `/api/v1/account/proxy/`, so `proxyAuthMiddleware` and
its scopes are untouched. The handler validates the token with
`ProxyTokenService.validate` (via `shotPublicationAuthMiddleware`).

## Authorization

A new `ShotPublicationService` is the single fixed publication execution
path. Both the HTTP handler and the embedded host bridge call it; it owns
validation, authorization, the fixed upstream call and the status mapping.

1. **HTTP route: confirmation-only.** An HTTP caller can never exercise or
   create a persistent grant. It always needs native per-shot confirmation
   over the link between the token caller, the operation, the shot, the
   account and the caller session. No page-supplied header, nonce or other JS
   value is treated as host authority; `X-Decent-Skin-Context` is removed
   from the API and from CORS. The confirmation never offers "Always allow".
2. **Embedded host bridge: persistent grant allowed.** Inside the embedded
   `SkinView`, `window.decentApp.shareShot(serial, shotId)` posts the request
   through a native WebView message listener instead of HTTP. The request
   carries no reusable authority: the host callback itself must supply native
   origin and main-frame provenance:
   - Android: `androidx.webkit.WebViewCompat.WebMessageListener.onPostMessage`
     supplies native `sourceOrigin` and `isMainFrame`. The call is guarded by
     a runtime `WebViewFeature.WEB_MESSAGE_LISTENER` check; when unavailable
     the bridge is not registered and the page falls back to
     confirmation-only HTTP.
   - iOS/macOS: the pinned `flutter_inappwebview` fork builds the listener's
     `onPostMessage` data from `WKScriptMessage.frameInfo` (native
     `isMainFrame` and `securityOrigin`).
   - Windows/Linux: the plugin implements the listener in JavaScript (or is a
     no-op stub), so origin/frame provenance is not trustworthy. The bridge
     is treated as unavailable and those platforms are confirmation-only.
   - The plugin's JavaScript `callHandler` bridge is not used: on Android its
     `origin`, `requestUrl` and `isMainFrame` come from page JavaScript.
   - Plugin scripts are not forced main-frame only globally (that setting
     also governs unrelated plugin scripts); the native listener's own
     `sourceOrigin` and `isMainFrame` checks plus the native message codec
     enforce provenance. The listener is registered for the exact origin
     `http://localhost:<skin port>` and no other.

   The bridge accepts a message only when native `isMainFrame` is true and
   native `sourceOrigin` equals the exact served skin origin. Publication-
   enabled views on provenance-capable platforms withhold the plugin's initial
   URL request until the native listener registration settles, then load the
   skin document explicitly only while that controller attempt is still
   current; registration failure still loads the skin so the confirmation-only
   HTTP path remains available, and no-host or unsupported views keep the
   plugin's initial request. `onLoadStart`
   captures the document generation and a synchronous snapshot of the host's
   served view (skin key, port, serving generation, installation identity)
   before any async host setup, invalidates the previous document, and no
   publication session exists until the trusted main-frame `onLoadStop` commit
   binds a fresh session to that controller's platform, that captured
   generation and the same served installation after ensuring the host
   identity is durable. The generation is rechecked after the commit await, so
   a same-URL reload, renderer/content-process loss or installation replacement
   while the commit is outstanding fails closed instead of binding old bytes
   or reauthorizing a retired document. The session is bound to the controller
   that created the listener, so a retired controller cannot mint for a
   replacement view. Navigation, renderer-process loss (including iOS/macOS
   content-process termination), view reset or dispose invalidates it
   immediately. The authorizer resolves
   the session against the live active served view and rejects, instead of
   adopting, a replaced installation or changed serving generation; a
   document committed without an installation identity remains per-shot only
   even if an identity is assigned later. Stale, disposed or navigated views
   fail closed with `409 authorization_changed`. Where the installation
   identity is missing or unreliable (detached/local skin with no host
   metadata), the bridge still offers per-shot confirmation but never offers
   or uses a persistent grant.

3. **Confirmation.** The dialog shows:
   - the skin name, or "A skin" if its identity is not reliable;
   - the machine serial and the shot id;
   - a warning that anyone with the link can view the shot.

   Buttons: Deny, Publish, and, only for the host bridge with a reliable
   installation identity, "Always allow <skin> to publish shots". A timeout
   of 30 s counts as Deny. At most one confirmation is pending app-wide
   (`429 busy`); after a denial the caller gets a 10 s cooldown. Headless
   installs fail closed (`503 confirmation_unavailable`). `--trust-consent`
   and `--trust-all-consent` are ignored.

4. **Binding and replay.** Authorization returns an in-memory, single-use
   `ShotPublicationAuthorization` recording the exact operation (skin key,
   serial, shot id), account id and account generation, the HTTP caller token
   or the live host view/session and document identity, and the grant
   generation. Those account and grant generations are the values the awaited
   unchanged check verified rather than freshly read values, and that check
   re-reads the grant generation after its awaits, so a revocation landing
   between futures refuses instead of being absorbed into a new approval. The
   proxy claims it once (replay or concurrent reuse fails)
   and re-checks it synchronously immediately before the upstream send,
   after any credential read or OAuth renewal awaits:
   - the HTTP token still resolves to the same skin caller;
   - the host session is still live and the active host view/installation is
     unchanged;
   - the account id and generation are unchanged;
   - the grant generation is unchanged and, for a grant-backed approval, the
     grant is still present for the installation and account.

   Invalidation before dispatch throws `authorization_changed` with zero
   upstream calls and no automatic retry or HTTP fallback. Once a send has
   started the guard stops changing the outcome: the request is never
   reported as a guaranteed no-op, and a lost result is `outcome_unknown`
   (`502`).

## Persistent grants

`ShotPublicationGrantStore` keeps the grants in the credential store under a
new key, `shot_publication_grants`. It is separate from
`account_proxy_consent`, so existing consent is never read as a grant.

- A grant records (skin key, skin label, host installation id, account id).
  The account id is the OAuth `accountId` or the normalized legacy email, the
  same scope the account cache uses.
- The installation id is host-owned: a random identifier in the hidden
  `.rea_installation_id` file inside the installed skin directory (never part
  of public skin JSON, `.rea_metadata.json`, or accepted from an archive). The
  host strips that reserved name at any depth from a staged package (regular
  file, symlink or directory) even when no new identity is allocated, and the
  main skin server and the cross-skin asset API answer `404` for it whatever
  the path case or nesting (redirect-only alias and entry listeners serve no
  files). A
  managed remote install writes it atomically into the staged candidate
  directory before the directory swap, so identity creation, replacement and
  rollback move with the skin directory itself; failure to persist aborts and
  rolls back the replacement with the previous identity, version and grants
  unchanged. Removal runs under the same per-skin destination lock as install
  and identity assignment, deletes the identity before deleting the skin
  directory, and prunes grants. An identity is assigned on first host need
  for an upgraded managed installation, and missing/unreadable identities
  deny persistent availability rather than minting a replacement. Detached,
  local and bundled asset-seeded packages get no installation id and fail
  closed. No sidecar file is kept.
- Grants are pruned against the active installation map on install, removal,
  startup and identity assignment. A skin reinstalled under the same declared
  id from another source gets a new installation id and therefore needs fresh
  confirmation. A failed replacement leaves the previous identity and grant
  unchanged.
- Account binding changes (unlink/relink, replacement, return, security
  reset or a rejected session) synchronously bump the store generation and
  clear grants before any await, so a delayed prompt cannot recreate a grant
  for a previous account. Read consent is untouched.
- The account page "Shot publishing" section lists grants for the linked
  account with Revoke buttons. Revoking a grant does not touch read consent.

## Upstream call

`DecentProxyService.publishShot(serial, shotId, authorize)` builds the fixed
`POST support/api/shot_share?action=share&sn=&id=` request and sends it
through the existing `account.sendAccountRequest` (or legacy stored-
credential) path with the same linked, auth-valid and generation checks as
`_sendThroughAccount`. `authorize()` yields the single-use publication
authorization; the proxy passes a publication fence into `stillAllowed` and
an `onDispatch` hook called immediately before the transport send. It makes
one attempt with no retry and skips `_requireConsent` (publication
authorization is the stronger, operation-specific consent: decision D2).

`ShotPublicationService` maps outcomes once for both the HTTP handler and the
native bridge; nothing is retried automatically.

## Files

- `lib/src/services/account/shot_publication_service.dart`: shared execution
  path and HTTP/bridge result mapping, host session contract.
- `lib/src/services/webserver/shot_publication_handler.dart`: the HTTP route
  (confirmation-only) and its bearer middleware.
- `lib/src/services/account/shot_publication_authorizer.dart`: authorization,
  prompt binding, single-use dispatch authorization.
- `lib/src/services/account/shot_publication_grant_store.dart`: installation-
  and account-bound grants.
- `lib/src/services/account/decent_proxy_service.dart`,
  `decent_account_service.dart`, `decent_oauth_session_provider.dart`: the
  `onDispatch` hook and pre-send publication fence.
- `lib/src/skin_feature/skin_publication_bridge.dart`,
  `skin_webview_settings.dart`, `skin_view.dart`: native WebView listener,
  platform guards, live document/navigation session.
- `lib/src/webui_support/webui_storage.dart`: atomic in-directory host-owned
  installation id lifecycle under per-skin destination locks and active
  installation map.
- `lib/src/webui_support/webui_service.dart`: `shareShot` uses the native
  bridge when present; external browsers use the confirmation-only HTTP path.
- `lib/src/account/shot_publication_grants_section.dart`,
  `account_page.dart`, `app.dart`, `main.dart`: wiring.
- `assets/api/rest_v1.yml`, `doc/Api.md`, `doc/Skins.md`, and
  `doc/AI_API_NOTES.md` (rationale).

## Decisions

- **D1** Callers: skins only. API clients and plugins get 403.
- **D2** The publication confirmation or grant replaces the read-consent
  check for this one operation.
- **D3** Host-verified context is native main-frame message provenance from
  the pinned WebView plugin (`WebMessageListener`), not a page-readable nonce
  or header. HTTP never sees host authority.
- **D4** Older-version detection relies on `404`/`405` from the route, with no
  new capability flag.
- **D5** Where native provenance is unavailable (Windows, Linux, Android
  WebViews without `WEB_MESSAGE_LISTENER`, detached/local skins), persistent
  publication permission is unavailable and only confirmation-only HTTP is
  offered.

## Verification

Automated (written first):
- Authorizer/service: read consent and trust flags never authorize; HTTP
  calls cannot exercise or create a grant and ignore a forged
  `X-Decent-Skin-Context`; host grant applies only with a live main-frame
  native session, matching serving/installation/account; deny, timeout and
  unavailable UI make no upstream call; stale/disposed/navigated sessions,
  account switch, token rotation and grant revocation invalidate pending
  approvals; concurrent requests get 429; single use.
- Dispatch guard: delayed legacy credential read, OAuth renewal and stored-
  credential read with revocation, token revocation, view disposal and
  account change during the wait give `409 authorization_changed` and zero
  share requests; unchanged positive controls send once; post-send loss maps
  to `outcome_unknown`, never to a no-op.
- Bridge: native main-frame + exact origin accepted; subframe, wrong origin,
  missing origin and stale session rejected; platform feature guards make
  Windows/Linux and unsupported Android confirmation-only; unrelated plugin
  script injection is not forced main-frame only. Document-bound sessions
  reject a replaced installation or changed serving generation, and a
  committed document without an identity never adopts one later; widget/fake
  tests cover pre-commit, navigation, renderer/content-process failure and a
  retired controller listener with zero host/upstream calls.
- Grant store/installation: upgrade fixture with `account_proxy_consent` and
  old-format grants yields no installation-bound grant; remove then reinstall
  same id from another source needs fresh confirmation; update/repair rotates
  the installation identity; identity persists across restart without
  reassignment; failed identity persistence rolls back the replacement and
  keeps the previous identity and grant, with an unchanged successful-update
  control; metadata without an installation identity fails closed; revoke
  keeps read consent; account lifecycle clearing has no delayed
  resurrection. Revocation disables the grant in-process before persistence;
  a failed write keeps the visible row and exposes retry status, while a
  successful retry remains revoked after a fresh store instance.
- Handler: body allowlist, path/method/action injection rejected, API-client
  and plugin callers 403, tokens 401, error mapping, no retry.
- Regression: existing proxy middleware, consent gate, account tokens and
  shot-upload plugin suites unchanged.

Running app and limits: `scripts/sb-dev.sh` with `--dummy-account` and
isolated state for positive/negative `curl` scenarios where authorized; an
in-process fake-account harness covers the production route and
browser-admission stack without live services. Ownership enforcement is not
proved by a stub upstream; Android tablet, independent external browser,
headless Linux and authorized disposable live-backend validation remain
operator-approved gaps (see `.lane/closeout.md`).
