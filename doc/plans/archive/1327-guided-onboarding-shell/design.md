# #1327 — bounded guided onboarding shell

## Scope and authority

L2 presentation-only: preserve the controller, registration order, persistence, leases, replay, startup, service ownership and all existing approved welcome copy/actions. Only welcome adopts the new composition. Legacy pages remain unchanged and OnboardingView remains the sole Back owner. Use decent-dev for implementation/gates and decent-app verification for running-app evidence; the parent owns Android runtime/captures and must preserve app data.

## Visual API/layout decisions

- Composition slots: hero, typed local eyebrow/title/subtitle/supporting copy, optional content/status, primary/secondary action, controller-derived progress. No layout DSL or new framework.
- Wide landscape: photo/content split with content wider. Portrait including 800×1340: compact photo above scrollable content. Respect SafeArea; welcome disables Scaffold keyboard resize because shell consumes keyboard insets itself. Keep footer outside body scroll where it fits; below 420 logical pixels usable height or above 130% text scale, allow header/photo/content/actions to share one scroll rather than clip or overlap. Large text deliberately prioritizes reachability over a split composition. The photo variant follows the actual resulting composition, not the physical device orientation.
- Reserve a text-scaled top band for the existing wizard Back owner in both layouts. Header content always participates in the body scroll: in split mode it sits above copy in the wider content column; in stacked mode header, compact hero and copy share the scroll. Pinning a dense step list consumed nearly all usable height on the actual P80X fixture with toolbar/status/navigation chrome, even without an overflow. The final regression proves a usable body area, not merely absence of RenderFlex errors.
- Independent adversarial checks also reproduced overlap in landscape without the Back band and a 174-pixel dense-fixture overflow when the header remained pinned at 200%; regression tests exercise these combinations.
- Reuse Shad and Decent themes; no animation is necessary, so reduced motion has no extra transition.
- Navigation derives only from controller.activeSteps, currentStepId, statusOf and canGoToStepId/goToStepId. No duplicate progress state or Back affordance. Step labels are presentation metadata with readable fallback for unmigrated IDs.
- Only cards required for preview fixtures: choice/status presentation; fixtures are visibly marked nonfunctional and are not registered in production. Informational choice cards and forbidden/current step rows must remain readable static presentations with disabled/selected semantics, not disabled buttons whose opacity fades essential text. Only permitted controller jumps and actual supplied card actions become buttons. Independent review identified the disabled-button legibility failure in actual light/dark tablet captures; onboarding-local foreground tokens preserve readable content without enabling preview actions.
- Actual Basecamp v31 HTML received privately (comment 10555098819, attachment 921646527). Operator decision: keep photographs private/local only. Do not commit any photo bytes, derived bytes, base64 or private HTML. Public shell must use readable nonblocking fallback. Extract welcome and at most one representative preview pair only under ignored .lane for local verification; preserve metadata catalogue without shipping photographs. Record sizes/provenance and explicitly defer photo-bundling acceptance. Local private builds may add only ignored asset inputs through a disposable pubspec overlay, never required missing assets in the committed pubspec.
- v31 stepHero selects widePhoto plus wide focal alignment for compact stacked portrait/phone hero, and photo plus portrait alignment for the landscape split; names describe image shape, not device orientation.

## Verification design

Test first: breakpoint/large text/keyboard/short-height layout, footer reachability, image fallback, dark/light, semantics and disabled navigation. Regression: real welcome → existing legacy page → sole system Back → welcome; duplicate action/stale visit safety and no additional side effects. Add screenshot/golden evidence for representative shell states and retain running captures outside tracked repository.

Final gates use pinned SDK from CI: changed-file dart format, flutter analyze, focused flutter test test/onboarding, full flutter test. Capture exact candidate before final gates, bind receipts, execute invariant/counterexample/adjacent-control probes in disposable fixtures, independent read-only review, local conventional commit only. Parent supplies physical Android walkthrough: non-destructive Advanced → Reset onboarding cold replay, welcome transition/back plus dense/recovery/negative preview captures. M50Mini-specific hardware pass is not inferred from connected P80X.

## Evidence limitations

Goldens use Flutter's deterministic Ahem test font and prove geometry rather than text legibility. They are macOS-renderer-specific; ordinary widget tests remain cross-platform. Running-app captures must establish actual font readability. Local-only photo APKs use a disposable build copy with the same product code and private asset registration; normal committed builds retain the readable fallback.

No product decision needed for layout thresholds: choose smallest responsive constraints verified at accepted sizes. Artwork bundling was explicitly denied by operator; photo-bundling acceptance remains blocked/deferred, so this slice cannot be reported as full #1327 completion or visual parity.
