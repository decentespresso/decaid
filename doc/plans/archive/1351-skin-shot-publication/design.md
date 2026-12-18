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
| 200 `{ "url": "https://decentespresso.com/shot/..." }` | Published |
| 400 | Invalid body, serial or shot id |
| 401 | Missing or invalid bearer token |
| 403 `not_permitted` | Caller type cannot publish |
| 403 `denied` | User denied, or the confirmation expired or was dismissed |
| 404 `shot_not_found` | Upstream has no such uploaded shot for this account (no upload is attempted) |
| 409 `authorization_changed` | Account, skin session or grant changed before dispatch |
| 412 `account_not_linked` / `account_auth_invalid` | No usable linked account |
| 429 `busy` | Another publication confirmation is pending, or the caller is in its denial cooldown |
| 502 `upstream_error` / `outcome_unknown` | Upstream refused, or the network outcome is unknown. Never retried automatically |
| 503 `confirmation_unavailable` | No native UI to confirm with (headless) |

Older Decaid versions answer `404` for this route. Skins treat `404` or `405`
as "not supported" and must not fall back to the account proxy. This goes in
`doc/Skins.md`.

## Callers

Only skin callers (`ProxyCaller.id` starting with `skin:`), using the
existing skin bearer token. User-managed API-client tokens and plugins get
`403 not_permitted`, so their permissions stay as they are. The route sits
outside `/api/v1/account/proxy/`, so `proxyAuthMiddleware` and its scopes are
untouched. The handler validates the token with `ProxyTokenService.validate`.

## Authorization

A new `ShotPublicationAuthorizer` handles authorization. It does not use
`AccountConsentGate`, and it ignores `--trust-consent` and
`--trust-all-consent`.

1. **Persistent grant path.** The request carries `X-Decent-Skin-Context`
   equal to the active SkinView's main-frame nonce. A grant exists for
   (skin key, linked account id). The token's caller is the active skin. If
   all of these hold, the shot is published with no prompt.
2. **Otherwise: native per-shot confirmation.** The dialog shows:
   - the skin name, or "A skin" if its identity is not reliable;
   - the machine serial and the shot time decoded from the id;
   - a warning that anyone with the link can view the shot.

   Buttons: Deny, Publish this shot, and, only on the host-verified path,
   "Always allow <skin> to publish shots". A timeout of 30 s counts as Deny.

**Host-verified context.** SkinView already injects a per-state nonce into
the main frame only (`buildSkinUserScripts`, used by `exitApp`/`switchSkin`).
SkinView registers its current nonce and skin key with a small
`SkinHostContextRegistry` and clears it on dispose or skin switch. A LAN
browser that loads the skin HTML gets the bearer token but never this nonce,
so it can only reach the per-shot prompt. A cross-origin subframe in the skin
cannot read the main-frame global. The skin's `skin-api.js` gains
`window.decentApp.shareShot(serial, shotId)`, which sends the header when the
nonce is present.

**Binding and replay.** An approval is an in-memory, single-use record of
(caller id, token, host nonce or none, account id, auth generation, serial,
shot id). Immediately before the upstream call, Decaid checks again that:

- the token still resolves to the same caller (skin switch rotates or revokes
  it);
- the account id and `authenticationGeneration` are unchanged;
- for the grant path, the grant is still present and the nonce is still
  current.

The upstream call runs with `stillAllowed:` fenced on the auth generation, as
`DecentProxyService` already does. The approval is consumed before dispatch,
so it cannot be reused.

**Bounding.** At most one publication confirmation is pending app-wide; others
get `429 busy`. After a denial the caller gets a 10 s cooldown.

## Persistent grants

`ShotPublicationGrantStore` keeps the grants in the credential store under a
new key, `shot_publication_grants`. It is separate from
`account_proxy_consent`, so existing consent is never read as a grant, and an
upgrade starts with no grants, with no migration and no reset.

- A grant is stored as a (skin key, account id) entry. The account id is the
  OAuth `accountId`, or the normalized legacy email, the same scope the
  account cache uses.
- Grants are cleared on logout and on an account switch, so a new account
  never inherits them.
- A grant for another skin key never applies.
- The account page gets a "Shot publishing" section that lists the skins with
  a grant and has Revoke buttons. Revoking a grant does not touch read
  consent.

## Upstream call

Add `DecentProxyService.publishShot(serial, shotId)`. It builds the fixed
`POST support/api/shot_share?action=share&sn=&id=`, sends it through
`account.sendAccountRequest` (or the legacy stored-credential path) with the
same linked, auth-valid and generation checks as `_sendThroughAccount`, makes
one attempt with no retry, and maps errors to the table above. It skips
`_requireConsent`: the publication authorization is the stronger,
operation-specific consent, and asking for read consent as well would mean a
second dialog. This is decision D2 below.

## Files

- `lib/src/services/webserver/account_handler.dart` or a new
  `shot_publication_handler.dart`: the route.
- `lib/src/services/account/shot_publication_authorizer.dart`, plus the grant
  store and the context registry.
- `lib/src/services/account/decent_proxy_service.dart`: `publishShot`.
- `lib/src/account/shot_publication_prompter.dart` and the "Shot publishing"
  section on `account_page.dart`.
- `lib/src/skin_feature/skin_view.dart` and
  `lib/src/webui_support/webui_service.dart`: nonce registration and
  `shareShot` in `skin-api.js`.
- `lib/main.dart`: wiring. `--no-account` leaves the route answering 412.
- `assets/api/rest_v1.yml`, `doc/Api.md`, `doc/Skins.md`, and
  `doc/AI_API_NOTES.md` (rationale).

## Verification

Automated (written first):
- Authorizer: existing read consent does not authorize; trust flags are
  ignored; the grant applies only with the matching nonce, skin and account;
  deny, timeout and unavailable UI make no upstream call; account change,
  token rotation or revoke between approval and dispatch gives 409 with no
  call; concurrent requests get 429; an approval is single-use; the cooldown
  works.
- Grant store: an upgrade fixture with existing `account_proxy_consent`
  allowed entries yields no grants; revoke keeps read consent; logout and an
  account switch clear grants.
- Handler: the body allowlist; path, method and action injection rejected; an
  API-client token and a plugin caller get 403; missing or invalid token gets
  401; the error mapping; no automatic retry.
- Prompter widget tests: once, always, deny, timeout.
- Regression: existing proxy middleware, consent gate, account tokens and
  shot-upload plugin suites unchanged.

Running app (`scripts/sb-dev.sh`, `--dummy-account`): positive and negative
`curl` scenarios, a LAN-origin request without the nonce (prompt only),
headless Linux (503 with no upstream call).

Human and live (needs operator authorization): Android tablet plus an
external browser; a live backend check with a disposable test shot to pin the
upstream success and not-found bodies. No real customer shot is published.

## Decisions needing approval

- **D1** Callers: skins only in this PR. API clients and plugins get 403.
- **D2** The publication confirmation or grant replaces the read-consent
  check for this one operation, so the user sees one dialog, not two.
- **D3** The host-verified context is the existing SkinView main-frame nonce,
  sent as `X-Decent-Skin-Context`.
- **D4** Older-version detection relies on `404`/`405` from the route, with no
  new capability flag.
