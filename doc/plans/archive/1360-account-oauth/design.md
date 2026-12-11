# #1360 Account OAuth2 — design

Status: historical design record of the implementation as it was built behind the dormant source gate. The 2026-12-11 follow-up enabled that switch and recorded partial live verification; current status and its remaining limits are in `doc/Api.md` (Decent account authentication) and in `1360-account-oauth/shared-device-sign-out.md`.

## Structure

| Piece | Responsibility |
|---|---|
| `DecentOAuthClient` | Authorization Code + PKCE S256 (public client `decaid`), per-transaction state, exact callback and transaction matching, bounded timeout, typed failures, cancellation |
| `DecentOAuthSessionProvider` | Versioned persisted session, server-derived expiry, one shared serialized refresh, identity binding |
| `LoopbackOAuthBrowserAdapter` | Desktop callback listener on IPv4 loopback, bound before browser launch, closed on every terminal outcome |
| `MobileOAuthBrowserAdapter` | OS authentication session over the registered reverse-domain scheme |
| `DecentAccountService` | Authoritative account interface; legacy Basic and OAuth Bearer paths stay separated |

## Callbacks

- Mobile: `com.decentespresso.decaid:/oauth2redirect`. iOS sets
  `FlutterDeepLinkingEnabled=false` so an unsolicited registered custom URL
  cannot enter Flutter's default route information; the OS authentication
  session receives it instead.
- Desktop: `http://127.0.0.1:8721/callback`, a dedicated listener that is not the
  LAN REST/WebSocket server. The port is registered, so a conflict fails with
  retry guidance rather than a silent port change. The completion page echoes no
  secret.
- Registration status: the mobile reverse-domain scheme and the desktop
  loopback redirect are both still pending with the server owner. The native
  registrations in this tree are local declarations only, so no build may treat
  either redirect as registered until live activation confirms it.

## Session and refresh

Access tokens are short-lived and refreshed ahead of expiry; refresh tokens
rotate and both are replaced together. One shared refresh serves concurrent
callers, so at most one applicable refresh runs. State-changing requests are not
replayed after a 401; only allowlisted account reads are replayable.
`invalid_grant` forces interactive reauthentication. A transport-ambiguous
refresh failure surfaces as an error instead of replaying a possibly consumed
token, and interrupted persistence is treated as a typed storage failure. Every
terminal transition into `reauthenticationRequired` advances the session
generation, so a request already dispatched under the retired session cannot
return a response or mutate state and fails as `superseded`, while the caller
that triggered the transition keeps its own result: the original renewal error
classification, or its non-replayed or final-retry `401` response.
`DecentAccountService` reconciles that terminal outcome on both the answer and
the exception of every account request it sends, so its synchronous authority
getters (`hasLinkedCredentials`, `hasUsableAccountCache`,
`usableRegisteredMachines`) refuse a terminal snapshot without waiting for a
lazy `hasLinkedAccount`, `isLoggedIn` or `getEmail` repair. One transition drops
the machine and mapping caches, resets the background refresh, advances the
service generation once and emits one `identityAuthorityChanges` event, so
consumers that act on that event see the withdrawn authority. The attempt is
fenced by its own generation, so a superseded send neither withdraws a
successor session nor repeats the notification, a renewal that is merely
unavailable reconciles nothing, and the reconciliation sends no request of its
own.

## Identity

`account_id` is the placeholder contract for the stable opaque identifier the
account response must return; it is treated as opaque and never derived from the
email or an unverified token claim. Account-bound caches are namespaced by it and
matched by exact equality: an identifier that differs only by surrounding
whitespace is a different account, and an entry of such an identifier is never
adopted even when its deletion failed. Legacy cache entries keep their case- and
whitespace-insensitive email match, because that key is a typed address rather
than an opaque identifier.

Migrating a legacy account requires the legacy identity to be verified and to
match exactly; a different account is refused until the user unlinks explicitly.
Only a demonstrably unmigrated install may prove identity with the stored Basic
pair, which means an absent retirement marker and no OAuth session. A retired,
pending or unreadable marker, and an existing OAuth session, never read or
dispatch that pair again: a surviving credential that the server now rejects
cannot block a reauthentication, and it cannot be rebound to another account
after an explicit switch. An unreadable marker refuses the sign-in with a typed
storage error instead of proof with an untrusted credential.

## Legacy transition

Existing legacy credentials keep working until an explicit, successful
migration. The credential is retired through four durable points, in order:

| Point | Durable effect |
|---|---|
| Uninstalled record | `oauth_session` holds a token-free `neverInstalled` envelope, written and read back inside the provider before the first pending guard, and only while the provider has no earlier OAuth authority |
| Pending guard | `oauth_legacy_retired = v1:pending`, written and read back after the callback and identity were verified, before the first authoritative session install |
| Session install | `oauth_session` commit inside the provider (staged candidate, read-back, rollback) |
| Promotion and cleanup | Pending record promoted to the retired marker, then `email`, `password`, `registered_machines` and `identity_mappings` deleted one at a time with read-back confirmation |
| Session quarantine | `oauth_session_quarantine_v1` in the legacy store, written only when an invalidation or an install rollback could neither persist its token-free replacement nor verify removal of the envelope |

The uninstalled record is affirmative evidence that no session was ever
installed here. A missing envelope alone is never such evidence, because it
can also be a committed session that a later invalidation removed while its
tombstone could not be written. The first committed install replaces the
record, and a rejected, interrupted or signed-out state replaces it too, so it
can only survive a start in which nothing was committed. No guard over an
existing legacy credential is armed without it: a record that cannot be written
rejects the sign-in with a typed storage error and leaves the legacy
credential, its caches and the marker exactly as they were. A record is never
written while a guard is already pending, which would manufacture proof for a
commit this process cannot observe.

A sign-in whose pending guard is not acknowledged installs nothing and fails
with a typed storage error; the legacy credential, its caches and any
surviving marker stay exactly as they were. A pending record that this process
only observed, including one whose write was never acknowledged, is written
and acknowledged again before every install. Arming, the provider install and
its rollback are serialized under the single account write lock, so a
superseded attempt can never remove the guard between a newer attempt's arming
and its commit; only the browser handoff and token exchange stay outside the
lock. The guard carries no credential and is versioned, and an older build that
only checks whether the marker is set treats it as retired, so it fails closed
as well. Every other non-null marker value, including the earlier `1`, still
means retired.

Once the install is durable the pending record already blocks the legacy
credential with the gate off, so a marker write and a legacy deletion that both
fail can no longer let a later gate-off start use Basic. Promotion then writes
the retired marker before the per-key deletion; a promotion that fails leaves
the pending record in place, which keeps blocking. Neither a promotion nor a
release becomes the in-memory authority before its own read-back confirms it.

Recovery on start resolves a pending record as follows:

| Observed OAuth state | Action |
|---|---|
| Committed session (active, renewal unavailable, signed out, or requiring reauthentication for a rejected/interrupted refresh) | Promote to the retired marker, then finish the cleanup |
| Absent, with the uninstalled record | Delete the pending record, read it back and restore the previously usable legacy link; nothing else is touched |
| Absent, without that record | Fail closed: the absence may be a committed session that an invalidation removed, so Basic stays refused and nothing is deleted |
| Unreadable or otherwise ambiguous | Fail closed: Basic stays refused and no state is deleted |
| Gate off | Refuse every legacy path, read no OAuth storage and delete nothing; only a confirmed retired marker allows the retried cleanup |

A failed or cancelled install, and a sign-out that lands during the install,
release the guard only when the stored envelope affirms that no session was
ever installed. Ordinary cancellation therefore keeps the previous legacy
session usable, while an interrupted install whose absence could also be a
removed session keeps the guard, and a concurrent successful migration or
logout can never have its guard removed.

The provider withdraws its in-memory copy of that affirmative record before the
first store mutation of an install, staged recovery included, and republishes
it only after both the previous envelope and the staged record are confirmed by
a fresh read inside the same session generation. The quarantine marker is
observed under the same write lock before that first mutation, so an install
knows whether the stored envelope is authority at all. A staged delete that
applied but reported a failure counts as confirmed when the fresh read shows no
staged record. When the previous envelope cannot be proven restored, the
candidate may already be durable, so the provider publishes no authority: it
moves to `reauthenticationRequired` with reason `unreadable`, keeps the guard
armed and rethrows the typed storage failure to the caller. The unconfirmed
candidate is never trusted: the provider writes a token-free envelope over it
whenever the store accepts the write, including when this process never
published an identity, in which case the record carries no identity and none is
taken from the unconfirmed candidate. Otherwise it removes the envelope and
verifies the absence, and when neither is confirmed it
falls back to the quarantine marker described below. The prepared record is
kept until one of those effects is durable, because a later readable start can
finish the rollback from it, and is cleared only afterwards. When the previous
envelope is proven and only the staged record could not be cleared, that
previous session stays usable and the affirmative record stays withdrawn,
because a staged entry alone is never authority.

A marker that is present, unknown or unreadable makes the stored envelope
non-authoritative, so an install that observed one never adopts it as its
rollback target. It prepares a null previous envelope instead, so a failed or
interrupted install removes the envelope and verifies the absence rather than
restoring the blob the marker rejected, and the stale prepared record cannot
reintroduce it because the new record replaces it.

The two invalidation operations follow the same order. A sign-out tombstone or
a reauthentication record that cannot be persisted is followed by a verified
removal of the stored envelope. When that cannot be confirmed either, the
provider records the quarantine marker and still surfaces the typed storage
failure: it never claims that the previous envelope was physically removed.

### Quarantine of an unprovable invalidation

`oauth_session_quarantine_v1` is a versioned, token-free marker written through
the legacy `CredentialStore` that bootstrap already created, injected into the
provider by `composeDecentOAuthSession` from that exact instance so the macOS
encrypted fallback is never built twice. It holds no token, code or secret;
any stored value quarantines. It is written only after the session store
rejected both a token-free replacement and a verified removal, so ordinary
starts, installs, refreshes and logouts write nothing extra.

`write` is followed by an exact read-back and `delete` by a verified absence,
inside the provider's write lock. An applied-but-unacknowledged marker that the
read-back can still see counts as present, and a stale generation never writes,
clears or replaces the marker, so a cleanup cannot erase a marker a later
invalidation wrote.

A start that reads a marker with any value, or that cannot read the legacy
store, publishes `reauthenticationRequired` with reason `unreadable` before it
reads `oauth_session`: no session authority, no `neverInstalled` record, no
staged recovery, no legacy downgrade and no request dispatch. Because
`unreadable` is not a committed install, a pending guard stays armed and the
surviving legacy credential is neither purged nor promoted; the quarantine is
never reported as a completed retirement. A start without a marker keeps the
ordinary recovery above, and a gate-off start remains opaque to OAuth storage
while honouring the existing pending and retired guards.

Only an explicit, verified replacement lifts it, and lifting it belongs to the
install's rollback scope: after the candidate is durable, current and still
inside the install generation, the marker is deleted and its absence verified,
and the generation and the caller's still-current guard are rechecked after
that awaited delete. If it cannot be proven absent, the guard stays, the
candidate is not published, and the sign-in fails with the typed storage
failure. A release that failed, was cancelled or was superseded while the
delete or its read-back was held removes the unconfirmed candidate and verifies
its absence instead of restoring a quarantined blob; when that removal cannot be
confirmed either, quarantine is kept or re-established through the same
fallbacks (token-free replacement, verified removal, acknowledged marker). An
install that observed no marker keeps the ordinary rollback of the envelope it
replaced and reads no marker again after its commit.

Cancelled, failed or unverifiable migration leaves the old session and its
caches untouched.

Only a genuine same-identifier migration stages account-bound legacy state into
the OAuth namespace: the legacy credential must have been verified as exactly the
candidate identifier, and no OAuth identity may exist yet, because an existing
link's caches are its own and are never relabelled from legacy remnants. Staging
and the explicit-switch cache drop are serialized under the account write lock and
fenced by the sign-in attempt and the authentication generation, so a cancelled
or superseded attempt withdraws only the entries it wrote itself. It never
publishes authority, never removes a newer attempt's staging and never discards
the caches of a link that is still installed; a finished install claims its own
staged entries instead. The retirement cleanup that follows a durable install is
monotone, so it runs even when the attempt was superseded, while publication of
the new in-memory state is fenced the same way as the staging.

The marker is read through the legacy credential store on every start, whether
or not the OAuth gate is on. Four states are distinguished: absent (the stored
credential is the same one an older build would use), pending (an install was
being committed), retired (a durable marker was read) and unreadable (the
marker could not be read). Pending, retired and unreadable all fail closed:
login, credential validation and status, `getEmail`, the machine and mapping
cache authority, the shared account-request seam, log upload and support
messages all refuse, and no Basic request is dispatched. A pending record is
never offered as a way back to the password form (`legacySignInAvailability`
reports retired). A failed marker read never deletes anything, so an ambiguity
cannot destroy a usable legacy session.

Retirement deletes `email`, `password`, `registered_machines` and
`identity_mappings` independently, reads each key back to verify it is gone, and
reports the result. A key that survives is retried on every later start,
including a start with the gate off, until nothing is left. A sign-in whose
cleanup could not be completed returns
`DecentSignInOutcome.signedInWithPendingLegacyCleanup` (the session is already
safe and usable) and `legacyCleanupPending` stays true, so no caller can report
a completed migration. Both the retired marker and a pending record are kept on
logout, so a credential that survived an unlink can never authenticate again
and an interrupted install cannot be mistaken for an unused one.

### Rollback with the gate off

Disabling the gate is a supported rollback: it restores the previous
behaviour for every account whose marker is verified absent, and the account
and machine APIs keep their existing contracts. A retired account is the one
case where rollback is not a return to the password form; a gate-off build
reports that password sign-in is no longer available instead of soliciting a
password, and recovery needs a build with the OAuth gate or an explicit new
link on a build that still supports one.

Known durability limit: the uninstalled record and the pending guard are two
separate writes, acknowledged through the legacy `CredentialStore` (`write`
awaited, value read back), with an Android `commitLegacy` native
SharedPreferences commit in between. That native commitment is the fixed
production path for the marker, but it has only been exercised against mocked
channels: it is not yet device or power-loss evidence, so the guard's real
power-loss behaviour on Android remains unverified. Releasing a guard also
requires reading the uninstalled record, so a store that cannot read or write
it keeps the guard and refuses Basic instead of restoring the legacy link; a
migration whose guard was armed by a build without this record, or whose
record was lost, therefore needs a successful OAuth sign-in before the legacy
link is usable again. That is a fail-closed availability limit, not a path
back to Basic.

A second limit was narrower and is now addressed: a rollback that applied the
staged delete and then could not confirm the previous envelope left the
unconfirmed candidate in `oauth_session`, which a later start could read as a
committed session. The provider now refuses that candidate, removes the
envelope and verifies the absence, and records the independent legacy-store
quarantine marker when the removal cannot be confirmed either, so a later start
cannot apply it. The same scope now covers the marker release: a release that
was refused, failed, applied without acknowledgement, cancelled or superseded
after the durable commit used to leave the candidate stored with the marker
possibly already gone. The release runs inside the rollback scope with an
after-await generation and caller check, and an unconfirmed release removes the
candidate.

The remaining durability limit is total loss: when the session store and the
legacy store fail at the same time no durable write or delete is possible, so a
later readable start can still read the previous envelope. That case fails
closed only inside the running process (no authority, no dispatch, typed
failure to the caller) and no restart guarantee is claimed for it. The marker's
Android durability uses the same fixed `commitLegacy` bridge as the retirement
marker, which has only been exercised against mocked channels.

## Activation gate

Historical: this section describes the dormant build that this design was
written against. The switch it describes is enabled in the current candidate,
so the previous credential form is no longer a shipped link flow; the
outstanding prerequisites listed below are still open, and the current status
is recorded in `doc/Api.md`.

`DecentAccountService.oauthEnabled` is true only when an OAuth client and
session provider are injected, so a build can stay on the previous link flow
by not compositing them. Enabling it requires: authorized #1351 combined
integration
and review; confirmed mobile and desktop redirect registrations with refresh
enabled; live authorized-account verification on Android, iOS/iPadOS, macOS,
Windows and interactive Linux, including cancellation, port conflict, missing
browser and secure persistence on each; independent security review. Rollback is
disabling the gate (producing the previous email/password UI) plus removing the
registered redirects; no local REST contract, backup format or schema version
depends on the gate. A gate-off build still honours `oauth_legacy_retired`, so
rollback never revives a retired Basic credential.

## Non-goals

Downstream service transport, synchronization, provisioning, resource-specific
audiences/scopes and installation grants; GitHub PAT changes; local REST/plugin
authorization redesign; mandatory account authentication for local operation or
software updates; authenticated headless login; production authorization-server
deployment changes.
