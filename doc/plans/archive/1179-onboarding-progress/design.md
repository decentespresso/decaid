# #1179 — onboarding graph and presentation progress

## Refinement

Risk L3: persisted presentation progress crosses startup readiness, account consent and device navigation. The refreshed issue and #1259 closure override the parent tracker's stale destructive-reset wording. No product decision blocks implementation. Hardware is not authorized; use deterministic and simulated checks until the supervisor supplies permission and verified identities.
## Existing boundaries

`OnboardingController` owns position, not services. `AppStartupCoordinator.ensureInitialized()` coalesces startup per root; failed core attempts use explicit retry. Device/WebUI core work precedes scan/import; optional plugin initialization and remote skin refresh remain nonblocking. Existing initialization/recovery views and scan navigation lease/cancellation remain authoritative. Core degraded status does not establish embedded WebView readiness or a live connection. Permissions remain contextual and must precede permission-requiring startup.

## Minimal design

Extend `OnboardingStep` with typed optional prerequisites/readiness and navigation metadata, retaining existing constructors/builders/shouldShow. The single code-local descriptor list defines order. Validate IDs, dependencies, cycles and ordering before any widget or service action. Distinguish current visibility/eligibility from viewed/completed/skipped status and recoverable errors.

Keep pure progress separate from durable user settings. Persist one versioned JSON presentation record via the existing settings service, with current stable ID and step statuses, no secrets/device identities/OS grants. Reconcile known IDs on restart; ignore removed IDs and conservatively handle missing/corrupt/unsupported progress without changing real configuration. Legacy completion remains authoritative for already-completed installs unless explicit force/replay. Required startup/connection steps still run each root; stored wizard state never certifies readiness.

Serialize transitions and publish position/completion only after successful persistence. Give callbacks a visit identity so old results (including same-step revisit) cannot advance a newer visit. Safe steps can be revisited; permissions, initialization, scan and import must not replay side effects merely through Back. Reevaluate conditional predicates at safe transitions, avoiding hidden/skipped loops. Expose accessible in-wizard/system Back without changing existing screen presentation.

Overall completion belongs to the terminal transition (including skipped/unavailable import and empty flow), not import exit. Native reset arms only a cold-launch request; consumption resets presentation/step-ID progress before acknowledging the request. Preserve migration-before-replay, force/bypass precedence, real account/configuration and all accepted/denied/pending consent/plugin values. Failed writes must remain retryable and never claim saved transitions.

## Verification and compatibility

Worker test-first: invalid graph, safe back/revisit/skip, changing/empty flow, account/upload eligibility, interrupted stable-ID resume, version reconciliation, failed saves, stale callbacks and disposal. Preserve startup, permissions, scan/cancel, login, upload and backup/import regressions and assert underlying values/side-effect counts. Lead runs candidate-bound changed-Dart format, analyze, full suite, timing guard and executable invariant/counterexample/control probes before independent frozen-candidate review. Use simulated running-app personas where supported; record platform/WebView gaps separately. No API changes, new service lifecycle, selection UI, workflow DSL, destructive reset or publication.

Archive this design before final capture/commit. Fill local PR-template evidence and acceptance matrix; no PR is authorized.

## Implementation choices taken (2026-12-02)

Non-blocking decisions made during the single implementation pass, recorded here
as the *why*:

1. **Step metadata lives on `OnboardingStep`**, in `onboarding_controller.dart`,
   not in a separate descriptor type. Every existing factory and test keeps
   working with defaults, and the production list is one `buildOnboardingSteps`
   function in `app.dart`.
2. **The progress record has its own store**, not a `SettingsService` method.
   Adding abstract members to `SettingsService` would break every
   `implements SettingsService` fake outside this lane's file scope, and the
   record is presentation state rather than a user setting. The store is
   injected on the controller and attached to `SettingsController` by `main()`
   so replay/force can clear it.
3. **Replay and `--force-onboarding` clear the record**; `--bypass-onboarding`
   does not need to because its steps are hidden by `onboardingCompleted`. Force
   must clear it or a stored position would resume past a step the operator just
   re-armed.
4. **The readiness gate is installed from `AppStartupCoordinator.status`** and
   enforced on every entry, including the initial/resumed one. A resumed position
   does not skip readiness: the entry walks back to the earliest open
   `always`/granting stage up to the stored id, and a step whose own readiness is
   unmet re-enters the closest earlier stage that grants it. When no active stage
   provides it, the entry is refused and recoverable through `retry()` rather than
   presenting a screen that needs an absent capability. The guarded stage views
   keep showing waiting/retry while a real startup is still running.
5. **Skip is its own durable transition.** `skipCurrent(visit, onAccepted)`
   records `skipped`, never `completed`, and runs `onAccepted` only after the
   record was saved. The import source Skip and the scan exit use it; a finished
   import or a successful connection still `advance()`. The scan skip intent is
   therefore remembered only for an accepted skip, which is what suppresses the
   automatic skin (preserving the previous launcher-hero behaviour).
6. **`advance()` takes an optional `StepVisit`** instead of a new method, so
   existing overrides in tests only need the matching signature.
7. **Forward replay is session-scoped, and "ran" means resolved.** A
   side-effect stage counts as performed for this controller instance only once
   its transition was durably accepted; entry alone never marks it, so a stage
   whose work failed or never resolved is offered again. A new root has no such
   history. Persisted progress never suppresses a permission, startup or scan
   stage; navigation and completion policy are separate fields, so `import` keeps
   `once` even though it is `sideEffectOnly`.
8. **Accepted writes hold a lease for the whole action.**
   `beginStepAction`/`endStepAction` refuse navigation (Back included) while a
   consent/account/import write is committing and reject claims from an earlier
   visit, so navigation cannot supersede an accepted decision. The permission
   stage leases all awaited requests and re-checks `isCurrentVisit` between them;
   import leases copying/scanning/import writes; login leases from before
   `accountService.login` through the post-login commit via the optional
   `DecentLoginForm` hooks. Because `OnboardingView` and `ScanFlowView` both
   install a `PopScope` on the same route, a single system Back asks for two
   transitions and only the accepted one applies its side effect.
9. **Unreadable predicates, unmet readiness and step-write failures are
   recoverable errors, not hidden steps.**
   `_evaluateActive` records `failedStepId` and refuses to start, advance or
   complete; a blocked target keeps `blockedStepId`; a step whose accepted write
   throws calls `failStepAction`. All three count as `hasRecoverableError` and
   `retry()` repeats the refused transition. `OnboardingView` shows a minimal
   message plus Retry, and keeps the same `PopScope(canPop: false)` containment
   so Back cannot escape through a storage failure.
10. **The terminal record keeps the last status.** Completion is written with the
   leaving step's completed/skipped status and the published sets are only
   replaced after the save and handler succeed, so a failed terminal transition
   cannot publish progress it did not persist.
11. **`SettingsController` presentation flags write before caching**
   (`onboardingCompleted`, `accountStepSeen`, `shotUploadStepSeen`,
   `androidWarningDismissed`), so a failed save leaves the cached value unchanged
   and the retry performs a real write instead of short-circuiting on equality.

12. **A legacy `onboardingCompleted` hides the first-run choices by itself.**
   `login` and `shot-upload` treat overall completion as authoritative alongside
   their seen flag, so a migrated installation with absent seen flags (linked or
   unlinked) resumes readiness and device setup. Nothing is inferred from that
   flag: no seen flag is written and no consent is assumed.
13. **Explanatory comments were removed from the new orchestration code** per
   `AGENTS.md`; the rationale lives here and in `doc/onboarding.md`.
