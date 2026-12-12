# Shared-device sign-out for Decent account linking

## Subsequent decision

The maintainer superseded the mandatory immediate website logout described below:
Unlink now leaves the website session alone and offers website logout separately
after local unlink succeeds. The durable fresh-authentication requirement on the
next link remains. See `account-unlink-and-migration-nudge.md` in this directory.
The remainder records the original decision and its historical verification;
it is not the current immediate-logout UX contract.

Status: implemented and archived. Android runtime evidence was recorded on
2026-12-11; the other platforms remain unverified, as listed below.

## Accepted requirement

The operator requires Unlink Account to end access to the previous account, including the website session reused by the external OAuth browser. A subsequent user must not be silently signed into the previous user's account using that session. New linking after unlink must require fresh authentication, not merely possession of an existing browser login cookie.

This requirement was added after the physical P80X run: the browser's saved website session let a new Decaid installation complete sign-in without another credential prompt. The cached-session run is valid OAuth behavior but does not satisfy this new shared-device boundary after unlink.

## Implemented mechanism — client only, no server change

Unlink keeps its existing local behavior: pending attempt fencing, immediate session invalidation, account data removal, and best-effort API revocation. Two additions complete the boundary, and they are separate: account cleanup never opens a browser, and only the native Unlink action orchestrates the browser step.

### 1. The native Unlink action requests the website sign-out

`DecentAccountService.logout()` keeps its non-interactive contract: it invalidates the local session, retires the account data and writes the durable `signedOut` marker, and returns without touching any browser. REST, proxy, background and reset callers therefore sign out without popping UI, and `DELETE /api/v1/account/decent` remains unexposed.

Only the `AccountPage` Unlink action runs the two steps, in order: the local unlink first, then `openWebsiteSignOut()`, which opens `/support/logout` in the browser context Decaid uses for sign-in (Android Custom Tab bridge, iOS `ASWebAuthenticationSession`, desktop external browser). The launch is bounded by a timeout and reports only whether a browser accepted the page; a hung launcher resolves as "no browser accepted" and cannot postpone credential or cache clearing or wedge the Unlink control. The page shows the result, keeps Unlink available for a retained but rejected account identity, and offers a retry when the local removal could not be confirmed or no browser accepted the page.

The site's browser-side contract, as observed from its pages and HTTP headers:

| Request | Observable behavior |
| --- | --- |
| `GET /support/logout` | Clears the website sign-in cookies and renders a logged-out page |
| `GET /support/login?reset=1&dest=<relative path>` | Clears the same cookies, then redirects to `/support/?dest=<dest>` |
| `GET /support/?dest=<relative path>` | Prompts for email, then password, and forwards to `dest` once authenticated |
| `GET /support/oauth2/authorize?...` | Uses the website session when present; otherwise shows its own credential form |

`/support/oauth2/authorize` has no forced-fresh-login parameter, so no such parameter is used.

### 2. The next link resets the website session first

The durable marker is the stored session state `signedOut`, which every unlink writes, which survives a restart, and which only a successful session install clears. When the OAuth store refuses that tombstone, the unlink's own durable effect is the verified removal of the envelope, and the requirement is recorded instead in the token-free marker slot the session quarantine already uses, with the distinct value `v1:signedOut`. A stored tombstone also replaces an existing `v1:quarantined` value, so a quarantine left by an earlier invalidation can no longer outrank a completed unlink on the next start. A marker value this build does not understand is never overwritten, and an unlink that can record the requirement in neither place reports failure instead of a durable unlink. No new key, schema, dependency or server contract is involved.

While that marker is present the next sign-in does not launch `/support/oauth2/authorize` directly. It launches a two-layer same-origin wrapper:

```
/support/login?reset=1&dest=<encode("/support/?dest=" + encode("/support/oauth2/authorize?<params>"))>
```

- The outer layer is the site's cookie reset; it forwards to a same-origin relative destination.
- The inner layer is the site's support page, which keeps that relative destination through the email and password prompts.
- The destination is built from the client's own authorization endpoint and carries only the transaction's existing `response_type`, `client_id`, `redirect_uri`, PKCE and `state` parameters. Both layers are percent-encoded relative paths on the approved origin.

Because the reset is the first hop of the same navigation that eventually authorizes, a stale website session cannot silently authorize: if the reset never loads, the authorization endpoint is never reached; if it loads, the browser reaches the authorization endpoint without a website sign-in. A cancelled, failed or offline attempt leaves the `signedOut` marker in place, so every later attempt resets again. Callback origin, path, state and PKCE validation are unchanged; the transaction state is now passed from the validator because the launched URL no longer carries the authorization query at its top level. The same wrapper is not applied to linked sessions, so routine renewal and re-linking of an existing session are unaffected.

## Acceptance criteria

1. With website account A already signed in, link A, unlink in Decaid, and start linking again. Existing browser state alone must not produce an authenticated Decaid account. An explicit fresh authentication step is required; authenticating as B must link B with no account-A data retained. - verified on the P80X for account A; linking as a distinct account B was not exercised.
2. Successful website sign-out clears only the applicable Decent website authentication state in the browser context used for linking. Browser history, unrelated sites, unrelated applications and password-manager data are not wiped. Do not equate cookie removal with clearing every browser cache. - operator-observed on the P80X for the existing sign-out page, which rendered its logged-out state. The reset hop belongs to criteria 1 and 5 and was exercised end to end only in that same operator-observed Android chain; no other platform or account B is claimed.
3. Unlink remains immediately effective locally while offline or when the browser cannot launch. Interrupting website logout or restarting the app cannot silently restore A on the next linking attempt. Incomplete website logout is not reported as completed. - local behavior and markers verified by test; physical offline and interruption behavior not exercised.
4. Cancelling or failing the next fresh authentication leaves Decaid unlinked. Stale callbacks, token responses and cached account data cannot restore the retired session. - verified by test; the cancelled native attempt on the P80X confirmed the unlinked state.
5. Verify the transition with local fixtures and supported native/desktop browser adapters, then on the authorized P80X with a visible fresh-authentication step. Keep real-device evidence separate from method-channel/unit tests. Routine token refresh within an already-linked session should remain unaffected. - local adapters and tests done; the P80X exercised the full chain for account A on Android only.

## Verification status

Operator-observed on the P80X (Android 10, Chrome Beta, simulated machine
transports), after the reset -> regular Support login -> OAuth authorization
-> native return chain: authentication completed and returned to Decaid,
Unlink showed the website `Logged out` page, and the updated white-on-blue
progress indicator was accepted. This is an operator observation, not a
recorded parent credential entry.

Parent-observed: the next sign-in opened the regular Support page at a blank
email prompt (`What is your email address?`) instead of reusing the previously
linked account; Android Back cancelled it, the native account screen offered
`Sign in with Decent`, and a documented `GET /api/v1/account/decent` through an
owned temporary adb forward returned `{"loggedIn":false}`.

The website sign-out page offers no return callback, so its browser tab needs
manual dismissal. That is a disclosed limit of the current website, not a
failed authentication callback; automatic return was observed only for
successful authentication.

Observed directly:

- Unauthenticated, cookieless `GET` of the wrapper: the reset hop answers `302` with a single `dest` parameter, and the follow-up `/support/?dest=...` page renders the email prompt with the destination preserved for the later redirects.
- Operator-run P80X check before this change: `/support/logout` in the app's own browser (Chrome Beta) showed the logged-out page, and a following `/support/` request asked for email and password with a blank field instead of reusing the previous account.
- Local tests cover the wrapper shape, the mobile state hand-off, both browser adapters, the service fence across cancel/failure/restart, the non-interactive `logout()` contract, the bounded launch, the native Unlink orchestration and its failure paths, the Android bridge's exact-URL validation, and the cold start after an unlink whose tombstone write was refused while the envelope removal succeeded.

Not observed:

- A distinct account B linked after unlinking A, and physical offline or interrupted website sign-out on the device.
- The changed sign-out behavior on iOS/iPadOS, macOS, Windows and interactive Linux; those platforms have method-channel, unit and compile evidence only.
- The wrapper's last two hops (support page -> relative destination -> authorization endpoint) were exercised on Android as part of the operator-observed chain; on the other platforms they remain derived from the site's pages. Their failure mode is a dead end with the website session already cleared, not silent reuse.

## Remaining platform limits

- iOS: `ASWebAuthenticationSession` shares cookies with Safari, and the sign-out sheet has no return to the app, so it stays open until it is dismissed. Completion is unconfirmed there too; the wrapper fence covers the fresh-authentication requirement. A new authorization start retires a presented sign-out sheet, and each sign-out sheet owns its own completion generation so a dismissed older sheet cannot clear a newer one. The `DecentOAuthBrowser` bridge has no automated iOS test target; the Android bridge's equivalent URL validation is covered by Robolectric tests.
- Desktop: linking and website sign-out both use the external default browser. A different default browser, profile or a browser that ignores the launch can diverge from the browser that holds the session; the fence still applies on the next link.
- Decaid cannot observe website cookie state on any platform, so the UI states that the website sign-out is unconfirmed and offers a retry when no browser accepted the page.
- Durability of the fresh-authentication requirement depends on the OAuth store accepting the tombstone or the independent marker store accepting the fallback record. When neither can be acknowledged, the unlink reports failure instead of completion; a start after that state is only as safe as the envelope removal that was actually verified. A pre-existing marker value this build does not understand keeps the conservative quarantine outcome and also makes the unlink report failure.

## Scope

Existing Android return-to-app and spinner-contrast corrections remain separate changes. No browser-wide wipe, no embedded web view, no cookie inspection, no new dependency, and no persisted schema change are part of this work. Publication and production rollout remain separately authorized actions.
