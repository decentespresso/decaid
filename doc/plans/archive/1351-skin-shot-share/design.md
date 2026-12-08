# Skin write access to support/api/shot_share

Issue: decentespresso/decaid#1351

## Problem

Uploading a shot to the owner's Decent account does not make it shareable.
decentespresso.com serves a public shot page at `/shot/<serial>/<shot ts>`
only after the shot is marked shared, and the website's own "copy link" button
marks it with `POST support/api/shot_share?action=share&sn=&id=`, followed by
`action=image` to store the chart picture served at `<url>.png`.

A served skin could not make that call. The skin proxy token was minted with
`{account:proxy}` only, and `proxyAuthMiddleware` requires
`account:proxy:write` for POST and PUT, so the skin got
`403 Token is not scoped for account:proxy:write`.

## Why not simply grant the write scope

`DecentProxyService.allowedPrefixes` is `{'support/api/'}` for every method.
The scope alone therefore carries the whole prefix, `support/api/shot_upload`
included, which would let any served skin write shot documents into the
owner's account. The feature needs one path.

The per-path write allowlist that already existed lives in
`PluginDecentProxyBridge` (`{'support/api/shot_upload'}`) and is not on the
path a skin takes, which goes through the HTTP route and the auth middleware.

## Decision

Attach the allowlist to the caller rather than to the transport.

- `ProxyCaller` gains `writePaths`. Empty means unrestricted, so user-managed
  API-client tokens and the plugin path are unchanged.
- The skin caller is minted with `{account:proxy, account:proxy:write}` and
  `writePaths: {'support/api/shot_share'}`, in `ProxyTokenService`'s
  constructor and in the `skinProxyTokenProvider` in `main.dart`.
- `proxyAuthMiddleware` enforces the allowlist for write methods only.

The grant is then legible at the point where the token is minted: one caller,
one path.

## Path canonicalisation

The middleware and `DecentProxyService` must agree on what a path is, or an
encoded or dotted path could pass the allowlist check as `shot_share` and
reach another endpoint. Both now call `canonicalProxyPathOrNull` in
`lib/src/services/account/proxy_path.dart`, which is the canonicaliser the
service already had: it rejects empty, `.`, `..`, and segments that still
contain a separator after up to three decoding rounds.

Dart resolves dot segments while parsing the request URI, so
`shot_share/../shot_upload` reaches the middleware as `shot_upload` and is
refused because it is not the allowlisted path. `support%2Fapi%2Fshot_share`
survives parsing encoded, decodes to a single segment containing separators,
and is refused as an invalid path.

## Not done

- No read of the shared state. The user-facing endpoint is POST-only and has
  no `list` action (`GET ?action=list` answers 405, a POST without an id
  answers 400). The admin mirror has `action=list` with a `shared` field but
  takes an admin bearer token and skips the ownership check, so it is not
  available to a skin. A client that needs to know can probe `<url>.png`.
- No new scope string. A second scope would have to be path-aware anyway, and
  scope plus allowlist keeps the existing scope semantics intact.
