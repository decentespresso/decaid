# Account unlink and migration nudge

## Decision

The maintainer chose app-only unlink, with website logout offered separately
once unlink succeeds. This supersedes the mandatory immediate website logout
in `shared-device-sign-out.md`, not its next-link fresh-authentication boundary.

A native notification encourages existing signed-in password-based accounts
to migrate voluntarily through the existing account page. No automatic
migration, forced sign-out or browser opening is introduced.

## Why

App authorization and browser website authentication are separate sessions.
Opening a website logout is an established provider-logout flow, but stronger
than an app-only unlink needs. On Decent's current website it also leaves a
logout page that the user must dismiss. Keeping that action explicit avoids an
unnecessary browser interruption without allowing the next Decaid user to
silently reuse the previous browser login.

The next linking attempt still uses the existing reset/login wrapper. Therefore
this decision preserves the website session at unlink, not indefinitely across
later Decaid sign-in. A reauthentication-only flow that preserves website SSO
would require a supported server contract rather than a guessed OAuth parameter.

## User experience

- Successful Unlink stays in Decaid and offers Sign out of Decent website.
  Failed unlink offers retry, not a success notice or website-logout action.
- Optional website logout reports whether a browser opened, not whether website
  cookie removal succeeded. A browser failure cannot relink the account.
- Concurrent unlink, website launch and new sign-in are guarded. Successful
  relinking clears the preceding unlink notice and website action.
- One Update sign-in notification opens AccountPage, where the existing
  identity-checked migration flow remains explicit. The old login stays usable
  until successful migration.
- The notification center has read status, not generic user dismissal. Reuse
  that behavior: reading suppresses the unread badge across restarts without
  withdrawing the useful action. Migration or unlink removes the notice.

## Ownership and persistence

`AccountMigrationNotifications` is owned and disposed by MyApp alongside the
existing update-notification owner. It observes account authority changes,
revalidates legacy eligibility and signed-in status, retires stale actions
immediately, and fences asynchronous checks against newer account state.

The center now allows two host sources, with at most one entry per source, so
account migration cannot block app updates. Plugin limits stay five per source
and twenty overall. No new action type, API endpoint, credential access, storage
key or Drift schema is needed. The existing private notification snapshot
retains read status and validates source uniqueness. Previous version1 snapshots
remain supported; older builds with the one-host limit preserve but cannot load
a snapshot containing both host notices on downgrade.

## Verification boundaries

Widget tests exercise app-only unlink, explicit website launch/retry, unlink
failure, duplicate actions, disposal and relinking. Notification tests cover
eligibility, account navigation without browser launch, persisted read status,
resolution, stale checks, disposal and coexistence with update/plugin notices.
The existing OAuth fresh-login tests remain unchanged.

Recordings using a simulated legacy identity are UI demonstrations, not proof
of production authentication or storage. Keep operator-observed live browser
verification separate and tied to the candidate actually tested.

## References

- Microsoft MSAL native applications clear their token cache without clearing
  the browser session: https://learn.microsoft.com/en-us/entra/msal/dotnet/acquiring-tokens/clear-token-cache
- OpenID Connect standardizes browser-mediated provider logout and an optional
  registered return destination: https://openid.net/specs/openid-connect-rpinitiated-1_0.html
- Auth0 distinguishes application, SSO and upstream-provider session layers:
  https://auth0.com/docs/authenticate/login/logout
