# Onboarding orchestration

`OnboardingController` owns first-run **presentation position**, not services. The
Bluetooth, WebUI, plugin and account lifecycles stay with their existing owners;
`AppStartupCoordinator` owns app-lifetime readiness and `ConnectionManager` owns
scans and connections. This document describes the orchestration contract added by
#1179.

## Step graph

`OnboardingStep` keeps `id`, `shouldShow` and `builder`, and adds typed metadata:

| Field | Meaning |
| --- | --- |
| `stage` | Presentation grouping for follow-on UX. Registration order still decides order. |
| `readiness` | Capabilities that must be established before this step may run. |
| `grants` | Capabilities this step establishes for later steps. |
| `prerequisites` | Step ids that must be registered earlier. |
| `isRequired` | A required step cannot be skipped by the flow, only failed and retried. |
| `navigation` | `revisitSafe` (presentation only) or `sideEffectOnly` (back and same-session forward never re-enter it). |
| `completion` | `once` (stays closed after completion) or `always` (re-established every launch). |

The default journey is one list in `lib/src/app.dart` (`buildOnboardingSteps`), in
registration order: `androidWarning` → `welcome` → `login` → `shot-upload` →
`permissions` → `initialization` → `import` → `scan`. Adding, removing or
reordering a stage edits that list and its own factory, never another step widget.

`validateOnboardingFlow` runs in the `OnboardingController` constructor and fails
before any `shouldShow` is evaluated. It checks, in this order: blank ids,
duplicate ids, unknown prerequisites, dependency cycles, prerequisites registered
after the step that needs them, and readiness requirements no earlier step grants.
The production list relies on that ordering check for the capability contract:
`initialization` declares `permissions` as a prerequisite, so registering startup
before the permission conversation is rejected as a `prerequisiteOrder` failure
instead of starting services with permission dialogs still unresolved.

The failure is an `InvalidOnboardingFlowException` carrying an
`OnboardingFlowError`, so a broken definition never presents an impossible screen.

## Status model

Steps are `hidden`, `eligible`, `viewed`, `completed`, `skipped`, `blocked` or
`failed` (`OnboardingStepStatus`). Skipping is deliberately not completion: an
optional step that is skipped records no consent and performs no side effect.
Visibility is re-evaluated from the live `shouldShow` predicates on every safe
transition, so a decision made inside the flow (linking an account, dismissing
the platform warning) changes eligibility without restarting the wizard. The
position is re-located by stable id after re-evaluation, so a step that becomes
ineligible is left forward, never looping. Forward navigation also leaves out
steps already closed by `once` completion and side-effect stages already
performed in this session, and a step that becomes hidden as the last stage
completes the flow instead of reopening an earlier stage.

A `shouldShow` that throws is `failed`, not `hidden`. The flow refuses to start,
advance or complete while any predicate is unreadable, exposes
`failedStepId`/`hasRecoverableError`, and stays on the current step (or on the
recovery screen when no step has been entered yet). `retry()` re-runs the
refused transition, so an unavailable permission or storage read is a
recoverable state rather than an absent prerequisite. A `blocked` target is
recoverable in the same way: `hasRecoverableError` includes `blockedStepId`, so a
readiness gate that is unmet during a later transition shows the Retry action
instead of a stale screen with no way forward.

Skipping is its own transition, not a completion. `skipCurrent()` records the
stage in `skipped`, never in `completed`, and the production list marks the
stages that offer a skip (`import`, `scan`) as `isRequired: false`. The import
source picker's Skip and the scan exit route through it; a finished import or a
successful connection still `advance()` as completion. `skipCurrent` takes an
optional `StepVisit` and an `onAccepted` callback that runs only after the skip
was durably accepted, so a rejected, stale or unsaved skip applies no side effect
of its own. The scan stage uses that to record the device-setup skip only when
the skip really won, which also keeps the launcher's skin handoff decision
truthful.

## Readiness

Readiness is never inferred from stored progress. Before a step is entered the
controller asks the gate for every capability it declares; an unmet capability
keeps the previous step and marks the target `blocked`. A resumed or initial
entry additionally re-enters the stages that establish readiness: the earliest
open `always`/granting stage up to the stored position runs first, so a stored
connection position never skips a now-required permission screen and startup
never begins before it. When the entry step's own readiness is unmet, the
closest earlier stage that grants it runs instead; with no provider in the
active flow the step is refused and recoverable through `retry()`.

`createStartupOnboardingController` supplies the gate from
`AppStartupCoordinator.status`; `ready` and `degraded` both count as ready
because optional plugin or remote-skin failures are not core prerequisites. Any
stage that declares `appStartup` readiness is wrapped in the startup waiting/
retry view, and the entry hook starts `ensureInitialized()` for it, so the
required startup still runs when the explicit `initialization` step is omitted
from the list.

## Navigation

One system Back has exactly one owner inside the wizard, decided by
`canGoBack`. `OnboardingView` installs its own `PopScope(canPop: false)` on the
route and an accessible Back affordance, both calling
`OnboardingController.back()`. `ScanStepView` passes `ownsSystemBack:
!controller.canGoBack` to `ScanFlowView`, so while a previously visited
revisit-safe step exists only the wizard handles the gesture and the scan stage
contributes no second `PopScope`; ownership never depends on entry registration
order. When no safe step exists the wizard Back has no transition, `ScanFlowView`
keeps its own `PopScope(canPop: false)`, and the original scan exit owns the
gesture: it cancels the scan and only then requests
`skipCurrent(visit: visit, onAccepted: ...)`. The explicit **Skip device setup**
control always takes that same skip path, whether or not a safe step exists.
Because the skip has its own side effect it is recorded through `skipCurrent(visit:
visit, onAccepted: ...)` rather than by calling the app callback before asking the
controller, so a refused skip runs no acceptance callback.

`advance()`, `back()`, `goToStepId(id)`, `skipCurrent()`, `canGoBack` and
`canGoToStepId(id)` are the controller surface. `OnboardingView` renders the
affordance only while `canGoBack`, and routes system back through
the same method inside its `PopScope`. Back only ever targets an already visited
`revisitSafe` step, so permissions are not re-requested, scans are not restarted,
imports are not repeated and services are not reinitialized by navigating.

Forward navigation within one session skips `sideEffectOnly` stages that already
ran, so back-then-forward from the device stage to an earlier screen and on again
does not restart the scan, import, permission dialogs or startup. A new root (a
new controller, for example the next cold launch) has no such history, so the
required side-effect stages run again.

A step that awaits a write before advancing claims the visit with
`beginStepAction(visit)` and releases it with `endStepAction(visit)`. While a
claim is held, navigation is refused (Back and `canGoBack` included) and a claim
from an earlier visit is rejected, so an accepted consent or account decision is
never superseded by navigation and no side effect runs for a stale visit.

The claim spans the whole action, not just its callback:

- The permission stage holds it across every awaited permission request, checking
  `isCurrentVisit` between requests, so no further dialog opens after the visit
  moved on or the controller was disposed.
- The import stage holds it across copying, scanning and import writes, so Back
  cannot supersede an import that is already writing. Normal scan cancellation
  keeps the existing `ConnectionManager`/`ScanFlowView` fences and needs no claim.
- Login holds it from before `accountService.login` starts, through the optional
  app-log consent and the account-step commit. `DecentLoginForm` exposes optional
  `onLoginStart`/`onLoginEnd` hooks and awaits `onSuccess`, so the calling step
  owns the claim for the entire accepted sign-in and releases it on failure. The
  form's own `mounted` check cannot protect credentials; only the visit does.

A side-effect-only stage counts as performed for the rest of the session only
once its transition was durably accepted, never merely because it was entered. A
stage that never resolved, or whose work threw, is offered again on the next
forward pass instead of being treated as done.
`advance()` accepts an optional `StepVisit`; a step that awaits work captures
`controller.currentVisit` when it starts and passes it back, so a late result
from an earlier visit, including a previous visit to the same step, cannot move a
newer one. Transitions are serialized so a second call during an in-flight
transition is ignored, and a disposed controller ignores everything.

## Presentation progress

`OnboardingProgressRecord` is a small versioned JSON record keyed by stable step
id: `version`, `currentStepId`, `completed`, `skipped`, `viewed` and
`flowCompleted`. Navigation policy and completion policy are set separately by
`buildOnboardingSteps`, so `import` keeps `once` even though it is
`sideEffectOnly`: a recorded import or import skip is not reopened after a
restart, while `scan` stays `always` so device setup is re-offered on every
launch. It stores no credentials, tokens, consent answers, device
addresses or OS grants. `SharedPreferencesOnboardingProgressStore` persists it
under the `onboardingProgress` preference through the same async preferences as
the app settings; `main()` attaches it to `SettingsController` so the cold-launch
replay can clear it. Tests inject `OnboardingController(progressStore: ...)`.

Rules:

- A transition is published (stream emit plus `currentStep`) only after the record
  was written. A failed write leaves the position unchanged and exposes
  `progressError`, so the same action can be retried.
- The entry position is derived, not chosen, so it is not written. Resuming uses
  the stored `currentStepId` when it is still open, then falls back to the first
  stage that is not closed, and always re-enters the required readiness stages up
  to that position.
- `once` stages stay closed after completion or skip; `always` stages
  (`permissions`, `initialization`, `scan`) are re-entered on every launch because
  they establish live readiness.
- Unknown ids are dropped on load (`reconcile`), so a renamed, removed or
  reordered step never strands progress. An absent, corrupt or unsupported
  `version` is treated as "no usable progress" and starts from the first eligible
  stage. Nothing in the record can authorise a side effect.
- `flowCompleted` is informational: resume and the terminal state are decided by
  the durable `onComplete` settings handler and the stable step ids, so the stored
  field alone never grants readiness or the completed UI.
- A migrated completed installation (`onboardingCompleted`) never sees the
  first-run choices again, and still runs the required readiness and connection
  work. `welcome`/`import` are hidden; `login` and `shot-upload` treat
  `onboardingCompleted` as authoritative too, so a legacy installation whose seen
  flags are absent or false (linked or unlinked account) goes straight to the
  readiness and device stages. Nothing is inferred from that flag: no seen flag
  is written, no consent or side effect is assumed, and the stored configuration
  is left untouched. Only an explicit replay or `--force-onboarding`, which
  clears the presentation flags, re-arms those choices.

## Completion

Overall completion is recorded once, at the terminal transition, by the
`onComplete` handler the app injects (`SettingsController.setOnboardingCompleted`).
The controller awaits it before publishing the completed event, so leaving the
import screen no longer completes onboarding. The record written at that moment
carries `flowCompleted`, the last completed step and the last skipped step, and
the published status sets are only updated after the write succeeded, so a failed
or skipped terminal transition never claims progress it did not save.

An empty active flow, a hidden last stage and a skipped last optional stage all
complete the same way instead of re-entering the same step. A failed terminal
write or handler is recoverable: `progressError`/`hasRecoverableError` are set,
the completed event is not published, `retryCompletion()` or the `OnboardingView`
Retry action repeats the terminal transition, and `SettingsController` keeps its
cached `onboardingCompleted` value until the write succeeds. The scan stage's skip
action also goes through the controller, so skipping device setup persists
completion before the wizard leaves.

## Replay compatibility

`Advanced → Reset onboarding` still only arms `onboardingReplayRequested`; the
running session keeps its state and the request is consumed once per process in
`main()`. `resetOnboardingPresentationProgress()` clears `onboardingCompleted`,
`accountStepSeen`, `androidWarningDismissed`, `shotUploadStepSeen` and the
versioned step record, then updates the cached values. A failure anywhere leaves
the cached progress untouched and the request armed. `--force-onboarding` and
`--bypass-onboarding` keep their precedence, and replay/force never rewrite a
plugin's JSON settings, the recording consent answer, the selected skin or the
saved machine preference.

## Recovery presentation

`OnboardingView` replaces the step with a short recovery message and a Retry
action (`OnboardingView.retryButtonKey`) while `hasRecoverableError` is true. The
recovery screen keeps the same `PopScope(canPop: false)` containment as the step
shell, so a system Back cannot leave the wizard through a storage failure. The
handler calls `controller.retry()`, which repeats the refused transition and clears
the error only once that attempt is accepted, so an unreadable predicate or a
failed terminal save has a visible way forward instead of a stalled wizard.
`hasRecoverableError` therefore covers the in-flight attempt as well as the failed
one: while a delayed progress write or a pending terminal completion handler is
still settling, recovery is on screen and only the wizard owns system Back, a
repeated Retry coalesces into the attempt already running, and only the accepted
attempt unmounts recovery. Once the accepted attempt publishes completion, the
view rebuilds into an inert `PopScope(canPop: false)` shell instead of the step,
so the host's completed handoff, including a `pushNamedAndRemoveUntil`
transition that keeps the outgoing route mounted, cannot remount the side-effect
step. `stateStream` and the completed event drive the rebuild. No new screen,
copy system or navigation is introduced.

## Registering or reordering a step safely

1. Add the factory under `lib/src/onboarding_feature/steps/` and give it a stable
   `id` that is never reused for different content.
2. Register it in `buildOnboardingSteps` in the position you want, and choose its
   `navigation` and `completion` policy explicitly.
3. If it needs a capability, declare `readiness` and make sure an earlier step
   declares the matching `grants`; if it depends on an earlier stage, declare
   `prerequisites`.
4. Keep side-effect stages `sideEffectOnly`. A stage that requests permissions,
   scans, imports or initializes services must not be reachable by back
   navigation or replayed forward in the same session.
5. Give every awaited callback a `StepVisit` (`controller.currentVisit`) and pass
   it to `advance(visit: ...)` or `skipCurrent(visit: ...)`. A callback that
   writes before advancing holds the lease with `beginStepAction`/
   `endStepAction`, and a skip that has its own side effect passes it as
   `onAccepted`. Capture the visit when the widget is built, not when the user
   taps.
6. Run `flutter test test/onboarding`; the validation, navigation, resume and
   replay tests cover the new ordering and any migration consequences.

Rationale lives in this document and in
`doc/plans/archive/1179-onboarding-progress/design.md` rather than as comments in
the orchestration code.
