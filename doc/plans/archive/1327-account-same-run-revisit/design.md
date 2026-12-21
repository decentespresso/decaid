# #1327 — skipped account presentation within the current run

## Approved behavior

The operator explicitly approved reopening skipped, unlinked sign-in within the current onboarding run: Import → Back → login → Back → Welcome → forward → login → skip → Import. System Back uses the existing visible Back owner. A new production flow/controller or cold launch must still respect the saved account-step decision; the existing explicit presentation reset may re-arm it. Linked accounts and completed onboarding remain genuinely hidden. This narrowly supersedes the former account once contract, not other prompts or consent choices.

## Why the change is account-local

The account factory remembers only that its own real builder presented the screen in this flow. Its predicate continues to read current linked/completed state. Persisted viewed/skipped history is not current-run evidence. Production assembly explicitly gives login an account-only forward-completion exception, while other presentation descriptors keep their once policy. A predicate-only fix would repair Back but forward would still bypass the completed login.

The existing account-step flag is still written before advancing. A fresh production assembly has no local presentation flag and therefore still suppresses a saved skip. No preference, schema, generic controller rule, side-effect lease, consent, account service or Back owner changes. Startup/readiness, permission, scan and import contracts remain with their current owners. The paired settings/progress write-order assumption is unchanged: manually inconsistent records with a closed login but a false account-step flag are not a newly specified recovery mode.

## Verification boundary

The regression assembles production descriptors and the genuine login builder/predicate with the real view/controller; unrelated builders are bounded-entry stubs, not permission/storage execution proof. Existing lease, failed-write, readiness and replay tests supply those adjacent controls. A new settings/controller assembly verifies the saved skip and explicit reset. Executable faults independently remove the current-run predicate exception and restore the old forward once policy. Parent-owned private actual-main Android verification covers the native user loop, cold skip and existing navigation-bar handoff. No public photograph/artifact or full original-issue acceptance is implied.
