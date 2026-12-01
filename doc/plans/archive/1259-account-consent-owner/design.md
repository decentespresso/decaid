# Account consent owner reset: store and gate mechanism

Design rationale for the account-consent owner lane of
[#1259](https://github.com/decentespresso/decaid/issues/1259), on base
`abcaf3c020d45acf0e13b8694592a7983a6e5a31` (branch `agent/issue-1259-consent`).

This lane delivers the opt-in mechanism that removes the existing account-proxy consent decisions
and fences the gate around it. It is not #1259 acceptance, it enables no reset, and `reset()` has no
production call site. Everything below is source-level and synthetic-test evidence only: no device,
cloud, live store or physical installation was involved.

## Problem in the previous owner

`AccountConsentStore` cached the decoded decision map and serialized only writes (`_writeTail`).
`AccountConsentGate` coalesced concurrent prompts per subject key in `_pending`. Nothing could remove
the stored `account_proxy_consent` entry (both `allowed` and `denied`) and nothing prevented:

- a read that was already in flight from repopulating the cache with pre-reset decisions;
- a queued write from re-persisting the old map after a delete;
- a prompt completing after a delete from writing a fresh decision for the old request;
- a coalesced pending prompt from answering for a caller that asks after a reset;
- a request whose decision was already inside the credential write when the reset was requested from
  authorizing the old request, because a fence that only closes when the queued delete starts leaves
  that write, and the request waiting on it, on the pre-reset side (found in review; see G7).

## Mechanism

`AccountConsentStore`:

- One serialized operation tail (`_serialize`) now orders `read`, `write`, `writeIfCurrent` and
  `reset` instead of only writes. Loads are therefore also ordered, so a reset cannot overtake an
  in-flight load, and a read observes the state of its own serialized position (read-your-writes).
- `int get resetGeneration` — monotonic, process-local count of `reset` calls that have been
  *requested*. It advances synchronously inside `reset()` before the delete is queued, so the fence
  closes at the moment the reset is requested, not when the queued delete starts running.
- `Future<bool> writeIfCurrent(key, decision, {required int resetGeneration})` — persists only while
  the captured generation is current: the check runs before the load, after the load, and a third
  time after the persistence await, so the returned value is false whenever a reset was requested
  while the write itself was still in flight.
- `Future<void> reset()` — advances the generation synchronously, then serializes: invalidate the
  cache, delete exactly `account_proxy_consent`, read the key back, and only seed the empty cache
  when the credential store reports no value at all.

`AccountConsentGate`:

- Captures `resetGeneration` at the start of every `requireConsent` request.
- `_pending` entries carry their generation; a superseded entry is dropped rather than shared, so
  a caller asking after a reset is prompted afresh instead of inheriting the old answer.
- Re-checks the generation after the awaited store read and after the awaited persistence, and
  persists through `writeIfCurrent`. A prompt that resolves after reset is fenced before writing.
  A write already in flight can finish before the queued deletion, but its request is denied; only
  a successful reset establishes that its stored decision was removed.
- `trustedConsentKeys` / `trustAllConsent` keep their precedence and are untouched by a reset.

## Where the fence is linearized

A request is *fenced* when `AccountConsentStore.reset()` has been invoked and the request has not yet
returned. The linearization point is the synchronous `_resetGeneration++` at the top of `reset()`:
anything awaited after that call observes a different generation, whether or not the queued delete
has started and whether or not the reset eventually succeeds.

Fencing is a statement about the value `requireConsent`/`writeIfCurrent` return and about what they
persist. It is not cancellation and it is not a drain:

- a request that returned `true` before `reset()` was invoked stays returned; the proxy work,
  uploads or plugin initialization it started are untouched;
- the gate cannot pre-empt an awaited prompt or an awaited credential write, it only refuses the
  decision afterwards;
- callers of the unfenced `write` (`AppLogUploadService.setEnabled`, `applyShotUploadIntent`) are not
  fenced at all, and their decisions are indistinguishable from old-owner late callbacks.

The reset orchestration therefore has to quiesce those callers itself. The mechanism denies an
old-generation decision at its generation checks; it does not cancel a write already in progress.
Successful deletion removes earlier serialized writes. Failed deletion can leave those writes stored.

## Exact semantics

`reset()` succeeding means, and only means:

| # | Guarantee |
|---|---|
| G1 | The `account_proxy_consent` key holds no value at the credential-store boundary: it was deleted and a readback returned nothing. A readback that returns anything, including `''`, is a failure — an empty string is not a deletion. |
| G2 | The resetting instance's cache is empty: later reads return no decision without touching the credential store until the next write. |
| G3 | Every other entry in the same credential store is untouched; exactly one key is deleted. |
| G4 | A stale `writeIfCurrent` queued after reset cannot persist. A write already in progress reports false after the fence changes; successful reset removes its bytes. |
| G5 | A write that was already queued when the reset was requested cannot survive it: the delete is serialized behind it. |
| G6 | A stored allow or deny cannot answer a later gate request: the cache is empty, the stored map is gone, so the gate reads nothing and asks again. |
| G7 | A gate request that observes the changed generation returns `false`, including a request whose decision was being persisted when reset was requested. A prompt resolving after reset does not write; an already-started write is removed only by successful deletion. |

`reset()` never means:

| # | Limit |
|---|---|
| N1 | Native durable erase. The mechanism deletes and reads back through `CredentialStore`. Platform backends can retain aliases, migrations, caches and prefs remnants (see [capabilities](../1259-new-owner-reset/capabilities.md)), and a non-strict `EncryptedCredentialStore` reads corrupt ciphertext as `{}`, so an absent readback cannot distinguish "deleted" from "unreadable". |
| N2 | Draining already-authorized work. A request that completed before the fence may already be inside `DecentProxyService` network work; nothing here cancels it. The proxy's own authentication-generation fencing is separate and unchanged. |
| N3 | Invalidating another owner's cache. A second `AccountConsentStore` over the same credential store keeps its own cache and its own generation, and a direct write to the key by any other code is invisible until this instance resets again. Exactly one live instance per credential store, owned by `lib/main.dart`, is a precondition; the caller owns this. |
| N4 | Crash-safe resumability. There is no journal. A process death between the delete and the return leaves the store deleted (the safe direction) but gives the caller no receipt; the reset orchestration's own marker and guard own resumability. |
| N5 | Revoking session trust. `trustedConsentKeys` and `trustAllConsent` are CLI process-scoped trust; a reset cannot recall a decision granted under them. A new-owner process must not be started with those flags. |
| N6 | Preventing a *new* decision. An unfenced `write` after a reset — `AppLogUploadService.setEnabled`, `applyShotUploadIntent` — is not fenced at all. Such a write is indistinguishable between a new-owner choice and an old-owner callback that survived the reset. It cannot resurrect the old decision map (the cache is empty, so only its own key is written), but it can grant a decision, so the caller must quiesce and re-order that work around the reset. |
| N7 | A global deny after a failed reset. A failed reset closes the fence but does not deny later gate requests: a request started afterwards captures the new generation, reads durable state, and is answered by whatever that state still holds — which is the previous decision when the delete failed. The caller must stay guarded and retry the reset; the mechanism does not turn a failed reset into a lockout, and it does not claim the decisions are gone. |

Failure semantics are exact:

| Case | Observed behaviour |
|---|---|
| `CredentialStore.delete` throws | `reset()` rethrows; the key is still stored; `resetGeneration` has already advanced, so the fence is closed; the cache stays invalidated, so a later read re-reads durable state and (correctly) still sees the old decision, and later gate requests are answered by it. No false success, no lockout. |
| Delete returns without removing the value | The readback sees the value, `reset()` throws `StateError`; key still stored, fence closed, retryable. |
| Delete leaves an empty value (`''`) | `reset()` throws `StateError`: an empty value is not a deletion, so the reset does not claim success. |
| Readback throws | Propagates; the cache stays invalidated and the value is already gone. A store whose value is gone but unreadable then reads as "no decision" — fail closed. |
| A reset is requested while a decision is being persisted | The awaiting `writeIfCurrent` re-checks after its await and returns false, so the gate request returns false. The decision itself can be written and is removed only when the queued delete succeeds; a failed delete can leave that decision stored. |
| A later retry succeeds | Idempotent: the key is deleted, the cache is seeded empty, reads return no decision. |

A failed reset therefore never claims removal and never performs a collateral rewrite of the decision
map, which is why it clears the cache instead of persisting an empty map.

## Integration boundary in the four real consumers

`lib/main.dart` owns the single `AccountConsentStore` (over the single `credentialStore`) and shares
it with:

- `AccountConsentGate` via `DecentProxyService(requireConsent: gate.requireConsent)`. A fenced request
  surfaces as `DecentProxyConsentDeniedException`. The proxy evaluates consent *after* account-link
  and auth-validity checks and before reading credentials, so a reset needs its own credential
  teardown (`DecentAccountService.logout`) — this lane does not touch tokens or credentials.
- `AccountTokensController(callerLabelRegistrar: gate.registerCallerLabel)` — label registration only,
  no decision.
- `AppLogUploadService(consentStore: ...)`, whose decision key is `appLogUpload` inside the same map.
  It caches `_enabled` at `initialize()` and `setEnabled(false)` **writes a denial**. Consequences for
  the reset orchestration: (a) reset must be followed by re-initialising or disposing that service, or
  it keeps uploading from its cached `_enabled`; (b) a `setEnabled(false)` that lands after the reset
  writes a denial through the unfenced `write`. That write is not attributable — it could be the
  orchestrator's own disable arriving late or an old-owner path — so it must not be presented as a
  new-owner choice; the caller has to order the work (disable, drain, reset, re-initialise) and
  quiesce the service itself.
- `AppState.accountConsentStore`, whose `pluginLoaderService.applyPendingSettings` runs
  `applyShotUploadIntent` between the plugin manifest scan and autoload. That function writes
  `plugin:shot-upload.reaplugin = allowed` when `SettingsController.shotUploadPendingDecision` is
  true and then clears the pending flag. The pending decision lives in settings, not in the consent
  store, so a reset alone cannot stop it: the orchestration must clear the pending decision (and the
  persisted `AutoUpload` value) before the new owner's first plugin load, or the plugin is re-granted
  without asking.

No normal caller changed: every existing call site keeps calling `read`/`write` unchanged. Of the new
entry points, `resetGeneration` and `writeIfCurrent` are called only by `AccountConsentGate`;
`reset()` has no production call site at all — the reset orchestration that would call it is a later
lane.

## Test protection points

`test/services/account/account_consent_store_test.dart` (store):

- delete of both allows and denies is a single key deletion, not a rewrite of an empty map;
- same-instance cache invalidation and fresh-instance readback;
- unrelated credential entries (`email`, `password`, `github_pat`, `proxy_tokens`) untouched, with the
  recorded delete list pinned;
- serialization behind an in-flight load and behind an in-flight write (operation order pinned);
- the fence closes when the reset is *requested*: `resetGeneration` advances while the held write is
  still awaited and no `delete` op has run, and the awaiting `writeIfCurrent` then returns false;
- delete failure: rethrow, key still present, old decision still observable, retry removes it;
- a delete that reports success but leaves the value fails with `StateError`;
- a delete that leaves an empty value fails with `StateError` (empty string is not a deletion);
- a readback that throws propagates, leaves the key deleted and the cache invalidated, and the retry
  succeeds;
- generation advances once per attempt, including a failed one;
- `writeIfCurrent` refuses a pre-reset generation and persists a post-reset one.

`test/services/account/account_consent_gate_test.dart` (gate):

- a prompt resolving after a reset neither authorizes nor persists (no `write` op recorded);
- coalesced requests started before a reset are all fenced;
- a decision that is being persisted when the reset is requested denies the request (the held-write
  case: `resetGeneration` is already advanced, the delete is still queued, the request returns
  false and nothing survives);
- coalesced requests whose shared decision is being persisted when the reset is requested are all
  denied;
- a prompt resolving after a *failed* reset neither authorizes nor persists, and later requests are
  not globally denied: the surviving decision still answers, and the fenced caller is asked afresh;
- an in-flight consent read cannot authorize a request started before a reset, and prompts nobody;
- a request started after a reset is prompted afresh (negative control: fencing does not over-deny);
- a pending request from before a reset does not answer a later request;
- a stale prompt completing while a fresh same-key prompt is still pending does not remove the fresh
  entry, so a third caller still coalesces onto it instead of prompting again.

`test/services/account/account_consent_reset_test.dart` (journey, old owner to new owner):

- a provisioned factory map (skin allow, shot-upload allow, api deny, app-log allow) is removed while
  `email`/`password`/`github_pat` survive; a cold-launch store/gate pair sees no decision, the
  retained skin is prompted once afresh, and the persisted map contains only the new decision;
- the still-pending factory prompt cannot reach the new owner's map;
- repeated resets stay clean and unrelated entries survive.

All tests are synthetic and use controllable `Completer` gates and operation logs; no sleeps, no
wall-clock waits, no device, no network.

## Mutation counterexamples for review

Each single mutation must fail the named tests; the adjacent controls listed stay green.

| Mutation | Tests that must fail |
|---|---|
| Advance `_resetGeneration` inside the serialized operation again (fence opens when the queued delete starts) | store "closes the fence when the reset is requested"; gate "a decision being persisted when the reset is requested is denied" (verified) |
| `writeIfCurrent` returns `true` after persisting without the post-await re-check | store "closes the fence when the reset is requested" (verified) |
| Remove the gate's own post-persist generation re-check | No deterministic test today: the `writeIfCurrent` re-check covers the same interleaving. It is kept as the request-boundary guarantee (a reset requested in the microtask between the store returning and the gate returning), and is therefore documented rather than pinned. |
| Accept a `''` readback as a deletion | store "rejects a delete that leaves an empty value behind" (verified) |
| Remove `_resetGeneration++` from `reset` | store "advances the reset generation", "refuses a decision captured before a reset"; gate "a prompt resolving after a reset", "coalesced requests", "a pending request from before a reset" |
| Replace the delete with `_persist(const {})` (or write `{}` instead of deleting) | store "removes allowed and denied decisions and the stored key", "leaves unrelated credential entries untouched" |
| Drop the readback check | store "rejects a delete that reports success but leaves the value", "rejects a delete that leaves an empty value behind" |
| Remove the fence checks inside `writeIfCurrent` (or make it always write) | store "refuses a decision captured before a reset"; gate fence tests; reset journey "old owner prompt must not reach the new owner decision" |
| Stop invalidating the cache after reset | store "invalidates the cached decisions", "a store created afterwards reads no decision"; gate "a request started after a reset is prompted afresh" |
| Serialize only writes again (`read` off the tail) | store "is serialized behind an in-flight load"/"…in-flight write" |
| Key `_pending` by subject only (ignore `resetGeneration`) | gate "a pending request from before a reset does not answer a later one" (`promptCount` 2) |
| Remove the fresh-entry guard from the pending cleanup (remove unconditionally) | gate "a stale prompt does not remove the fresh pending request" (`promptCount` 3, verified) |
| Delete the whole credential store instead of the key | store "leaves unrelated credential entries untouched"; reset journey "provisioned owner" |

Controls that must stay green under every mutation above: the unchanged gate tests (prompt-once,
explicit deny, skin inheritance, hashed custom path, coalescing, timeout non-persistence, headless
denial, trust precedence) and the store's malformed-data and recreation tests.

## Out of scope for this lane

Reset UX and confirmation, the recovery journal and startup admission, enablement, tokens and
credential-wide logout, plugin/skin/host-storage and browser stores, log-upload cursor/`AutoUpload`/
`shotUploadPendingDecision` settings, telemetry, physical device evidence, support/operator docs and
the shared storage inventory.

Suggested integration-lane edits (not made here, to avoid shared-inventory conflicts): record the
`account_proxy_consent` delete-and-readback in the "Account consent and pending prompts" row of the
storage reset inventory, state in operator documentation that clearing consent alone does not stop a
running `AppLogUploadService` or a pending `shotUploadPendingDecision`, and note in the #1179
follow-up that a retained-skin consent must be asked afresh by the new owner.
