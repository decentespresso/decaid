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
  they establish live readiness. `login` is `always` for a narrower reason and
  only within one run: the account factory sets a local "presented in this run"
  flag when its own builder runs, so back and forward reach the sign-in screen
  again while a new controller or cold launch still hides it whenever
  `accountStepSeen`, `hasLinkedAccount()` or `onboardingCompleted` says so. That
  flag is not persisted and adds no preference, key or schema version; persisted
  `viewed`/`skipped` history from an earlier run never re-arms the account screen,
  and only the explicit replay or `--force-onboarding` reset clears
  `accountStepSeen`.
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

## Presentation shell (welcome slice, #1327)

`GuidedOnboardingShell` is the reusable composition for native onboarding steps
that adopt the v31 photo-led layout. It owns layout only: no navigation, no
`PopScope`, no Back control, no persistence. Slots are `eyebrow`, `header`,
`heroBuilder`, `title`, `subtitle`, `supportingCopy`, `content`, `status`,
`primaryAction` and `secondaryAction`.

- **Wide/landscape** (`width >= 720`, width greater than a bounded height): two
  columns. The 5/12 hero column uses the portrait crop and fills the available
  body height; the 7/12 content column scrolls the eyebrow, header, title, copy,
  content and status together. The footer is pinned below both.
- **Phone/portrait tablet**: one scroll containing the eyebrow, header, a compact
  banner (140-230 logical px) using the wide crop and the copy, then the pinned
  footer.
- **Short viewport or scaled text** (usable height below 420, text scaled above
  130%, or a parent that leaves the height unbounded): one scroll containing the
  header band, hero, copy and footer, and no `Expanded`, so nothing overflows and
  no illegal flex is measured in an unbounded parent. Joining the three regions
  when text is scaled keeps a tall scaled header plus a banner hero plus two
  scaled actions from exceeding a phone viewport; the footer is then reached by
  scrolling rather than pinned over the copy.
- The header never pins above the body. A dense step list (`showStepList`) is
  about 370 logical px tall, so pinning it on a 1280x800 landscape window that
  also carries an app toolbar left a 36 logical px photograph and a single
  visible title row on hardware. Scrolling the header with the copy keeps the
  body usable at every size instead of relying on a header-height heuristic; the
  regression case is
  `GuidedOnboardingShell usable body keeps a usable body under a fixture toolbar
  and a dense step list at 1280x800` in
  `test/onboarding/guided_onboarding_shell_test.dart`.
- `SafeArea` plus `viewInsets.bottom` padding; a step that wraps the shell in a
  `Scaffold` sets `resizeToAvoidBottomInset: false` so the keyboard inset is
  applied once.
- `reserveBackButtonSpace` keeps a top band clear for the wizard's single Back
  overlay instead of reserving a horizontal gutter that a scaled Back label can
  outgrow. The band is a fixed top inset outside the scroll in every layout, so
  the hero, the header and any scrolled content stay below the overlay and the
  reservation does not depend on the optional `eyebrow` or `header` slots. Its
  height follows the ambient text scale, so the progress label never starts under
  the Back overlay. The welcome step passes `controller.canGoBack`, which is false
  on the first step, so the band is only paid for when Back can appear. The
  single-scroll reserve is `min(scaled band, max(56px band, height / 2))`: the
  whole scaled band whenever the viewport has room, and never less than the
  fixed 56px band when it does not, so the scroll viewport stays below the real
  Back overlay (its outer target is 48 logical px including its padding) at every
  text scale. The cap only decides how far the scaled band compresses, and no
  layout puts interactive content under the overlay. The remaining physical limit
  is explicit: below a usable height of the Back overlay plus a 48px touch
  viewport, a scaled 48px action cannot be shown whole, and only the scroll
  remainder is reachable.
- Footer actions are constrained to at least 48 logical px. Steps should build
  their buttons with the shadcn child-sizing idiom (`height: 0`) so multi-line
  labels at 200% text grow instead of clipping.
- No animation is added, so reduced-motion needs no branch.

`welcome_step.dart` is the first real step on the shell. Its copy, semantics
label, primary action label and artwork metadata live in
`onboarding_presentation.dart` (`onboardingPresentationFor('welcome')`), so a copy
edit does not touch layout. The view captures `controller.currentVisit` when the
builder runs and calls `advance(visit: visit)`; a double tap, a stale queued tap
or a tap after Back is rejected by the controller lease rather than advancing
twice. Mounting the step writes no progress and requests no startup. Other steps
still render through `OnboardingScaffold`, and both presentation styles coexist
under the same `OnboardingView` Back owner.

`OnboardingProgressHeader` derives its label, bar value, statuses and jump
affordances from `activeSteps`, `currentStepId`, `statusOf` and `canGoToStepId`;
it never counts a fixed prototype list. Step rows wrap (`Column` plus `Wrap`
instead of an ellipsised row), keep at least 48 logical px, and are only enabled
when `canGoToStepId` permits. The header rebinds its controller subscriptions in
`didUpdateWidget` and cancels them on dispose, so it can be reused with a
replacement controller. The step list stays optional and is used by preview
fixtures and tests, not by the production welcome step.

Visual fixtures live in `preview/guided_onboarding_fixtures.dart` (loading,
body-only, error and dense states, each labelled as a visual preview). Golden
coverage is in `test/onboarding/guided_onboarding_golden_test.dart`: portrait
800x1340, landscape 1280x800, phone 393x852 at 200% text, phone body-only in dark,
and a scrolled dense desktop case. Flutter rasterises goldens on the host that
generated them, so the comparison runs on macOS and is skipped elsewhere; the
files are generated with `flutter test test/onboarding/guided_onboarding_golden_test.dart --update-goldens`.

The approved v31 photographs are bundled under `assets/onboarding/`: 14 pairs
of portrait/wide WebP images, with Welcome using its existing crop metadata.
See `doc/onboarding-visual-assets.md` for the catalogue, approval, provenance
and integrity checks. The reference HTML and runtime captures remain private.

## Android system-UI ownership

System-bar policy has three owners, and onboarding is the only one it adds.

- **App baseline**: `main.dart` asks once for `SystemUiMode.manual` with
  `overlays: [SystemUiOverlay.top]` before `runApp`, so the status bar stays and
  the navigation bar is hidden by Flutter's legacy overlay flags.
- **Skin**: `SkinView` asks for `immersiveSticky` while a skin is mounted and
  falls back to `edgeToEdge` when the last one leaves. Unchanged by onboarding.
- **Onboarding**: `OnboardingSystemUi` (Dart) plus `OnboardingSystemUiBridge`
  (Kotlin) hide `WindowInsetsCompat.Type.navigationBars()` only, with
  `BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE`, for as long as `OnboardingView` owns
  the foreground. The onboarding override does not call `SystemChrome`, so the
  status-bar policy above is untouched and the skin's own sequence is neither
  replaced nor globalised.

Dart cannot express this reliably on its own: Android 15/API35 enforces
edge-to-edge for `targetSdk 35`, and non-edge-to-edge `SystemUiMode` values need the global
`windowOptOutEdgeToEdgeEnforcement` style opt-out, which is out of scope. The
insets-controller path is also the only one whose reveal/auto-hide is owned by
the platform, so no app timer watches for a reveal. The operator chose standard
reveal: transient OS navigation can briefly cover part of the footer until
platform auto-hide. No permanent bottom space is reserved and no full48px target
is claimed while the transient overlay is visible; persistent stranding is not
accepted. Steady visible bars and keyboard retain normal safe-area/scroll layout. Acquisition and re-apply behaviour is device-verified on Android 10 (API 29) only, which still uses the compatibility path; the handoff seam below is also exercised against Android 14 in JVM tests, and gesture reveal plus the system server's translation of legacy flags remain for device confirmation.

Acquisition is per `OnboardingView` mount and covers every branch of the view
(loading, recovery, legacy `OnboardingScaffold` steps and the v31 shell).
`initState` acquires unless the controller is already completed; the completion
listener releases synchronously before `onComplete` so `LauncherView` or
`SkinView` cannot be handed a stale override; `dispose` releases again as an
idempotent fallback. While another route covers onboarding,
`didChangeDependencies` observes `ModalRoute.isCurrentOf` and releases, then
re-acquires on return. Leaving the foreground (`inactive`/`paused`/`hidden`)
cancels any pending re-apply but keeps the lease, so returning from a system or
permission dialog uses one native focus re-apply instead of a transition.

Restoration is a replay, not a guess: the bridge calls
`FlutterFragment.updateSystemUiOverlays()`, which re-applies the policy Flutter
last requested (the cached overlays, or edge-to-edge). Dart has no API to read
the active `SystemUiMode`, so no baseline is invented. The replayed policy then
decides whether the navigation bar is shown: the bar is shown only when the
replay left it visible, because the replay's own legacy flags are the only
policy statement the bridge can read. A construction without a replay callback
still shows the bar, which is the standalone default.

The order matters, and showing first was #1327. A modern
`WindowInsetsController.show(navigationBars())` does not reveal the bar
immediately: Android 11+ `InsetsController` records the requested visibility and
`ViewRootImpl.updateCompatSysUiVisibility` queues a
`MSG_DISPATCH_SYSTEM_UI_VISIBILITY` that clears the app's cached legacy
`SYSTEM_UI_FLAG_HIDE_NAVIGATION` when it runs. A skin that has just asked for
`immersiveSticky` writes those legacy flags in that window, and the queued clear
runs after it and strips `HIDE_NAVIGATION` again — the newest policy request is
the one that loses. The bar stays requested visible with
`HIDE_NAVIGATION` stripped from the window flags until the activity is
recreated or resumed, which is exactly what the operator saw after onboarding
completed. Replaying first, and skipping the modern show whenever the replayed
policy itself hides navigation, never arms that clear against a hidden policy.
The show still runs for an edge-to-edge or visible destination, where
`PlatformPlugin` only clears the flags and makes the window non-fitting, so
the bar would otherwise stay requested hidden. Tokens are process-unique and
monotonic; the native bridge ignores a stale `end` or `reapply`, and it clears
the active token before replaying and showing so a re-entrant focus callback
cannot re-hide over the successor.

`OnboardingSystemUiBridgeTest` pins this seam on Android 14: the pinned
`PlatformPlugin` is driven by the JSON `SystemChrome` method the framework sends,
and the bridge replays through `PlatformPlugin.updateSystemUiOverlays` while the
real window, `InsetsController` and main looper run. Robolectric's default
`ShadowInsetsController` replaces `show` and `hide` and never touches the
compatibility bookkeeping, so that test replaces it with an empty shadow; the
assertions read the framework's requested visibility and the public window
flags. There is no system-server round trip in the JVM, so the server-side
translation of legacy flags is not claimed there and the device remains the
final evidence.

Returning is not finished when the route becomes current again. A route that
owns its own policy restores it from `State.dispose`, and that runs after the
pop has already made onboarding current, so a plain re-acquire would be
overwritten by the outgoing owner's normal policy. The view therefore listens to
the enclosing `ModalRoute`: `secondaryAnimation` reaching `dismissed` (the
covering route finished popping) or `animation` reaching `completed`
(onboarding finished being pushed, for example over a skin) queues one
`addPostFrameCallback`. The callback re-applies only while the view is still
mounted, the same lease is current, the route is still current and the flow is
not completed, so a transition that ends in coverage, completion or disposal
queues nothing that survives it. The listeners are removed in `dispose`; there
is no retry, no duration guess and no navigator observer.

The keyboard is not fought: `didChangeDependencies` snapshots
`viewInsets.bottom` when the view attaches, so an IME that is already up before
mount counts as visible instead of waiting for a metrics callback;
`didChangeMetrics` then reports the actual transitions. A visible keyboard
suppresses every re-apply, and a dismissal records a 1100 ms cooldown deadline
and arms at most one cancellable re-apply. The deadline is what decides: while
it is still in the future the owner arms a single timer for the time that is
left and sends nothing, and once it has passed a hide is sent immediately
instead of deferred. Coverage, pause, release and dispose cancel the timer while
the deadline survives, so a route that covers onboarding and returns inside the
cooldown still hides the bar once the platform's post-IME lockout has expired. A
visible keyboard, a completed flow and disposal drop the deadline, and
re-acquisition re-arms from the retained deadline instead of restarting the
whole cooldown. There is no periodic timer and no polling.
