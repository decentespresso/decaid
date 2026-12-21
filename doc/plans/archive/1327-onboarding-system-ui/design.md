# #1327 — onboarding-scoped Android navigation bar

Additive to the responsive welcome shell at8078f60e. L2 presentation only: no new Back owner, journey/persistence/service changes, global fullscreen policy, SDK change, edge-to-edge opt-out or kiosk behavior.

## Why a narrow native boundary

The pinned Flutter3.47.9 SDK (`c197ca5199`) documents that on Android15/API35 with target35, non-edge-to-edge SystemUiMode values require an opt-out; Android16 removes that escape. This app targets35 without an opt-out. Repeating Dart `manual([top])` cannot promise modern-device behavior, and immersiveSticky hides both bars. Existing main.dart startup manual-top policy and SkinView immersiveSticky/edgeToEdge ownership stay unchanged.

The Activity bridge calls WindowInsetsControllerCompat.hide(navigationBars()) with BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE, never statusBars()/systemBars() or decor-fits/layout changes. Compat implements older API28/29 flags; newer Android uses WindowInsetsController. The same bottom-only mask is used on both paths.

References:
- https://docs.flutter.dev/release/breaking-changes/default-systemuimode-edge-to-edge
- https://developer.android.com/develop/ui/views/layout/immersive
- https://developer.android.com/about/versions/15/behavior-changes-15#edge-to-edge
- Pinned embedding PlatformPlugin.updateSystemUiOverlays and public FlutterFragment.updateSystemUiOverlays (`c197ca5199`).

## Scoped ownership and restoration

OnboardingView acquires one process-unique lease across loading/recovery/legacy/shell states. Completion releases synchronously before onComplete; disposal is idempotent fallback. Route coverage releases the override even while the outgoing widget remains mounted; returning re-acquires. Non-Android emits no platform calls.

Native end/reapply rejects stale tokens. End clears the active token before showing navigation and replaying the latest actual Flutter policy through public FlutterFragment.updateSystemUiOverlays, in one platform handler turn. It does not invent a SystemChrome getter or restore a captured stale mode. The successor remains owner of its requested policy.

A covering SkinView can dispose after onboarding becomes current again and request edgeToEdge late. One lease/current-route/mounted guarded post-frame reapply at actual route animation completion handles that existing-owner sequence. Listeners detach on disposal; no global navigator observer, polling or guessed transition delay. This is verified for the app's MaterialPageRoute transitions, not every custom route/hero implementation.

## OS reveal, keyboard and lifecycle

Operator explicitly chose **standard reveal**: transient system navigation may briefly cover part of the footer until platform auto-hide. No permanent blank bottom padding/stable-inset API is added. A full48px target is NOT claimed to remain exposed during the transient overlay. No persistent stranding or hide/reveal fighting is accepted. Steady visible bars and keyboard continue to use normal safe-area/scroll layout.

The OS owns gesture reveal/auto-hide; no app timer watches visibility. Focus return re-applies once while the current lease is active and IME is not visible. Dart samples keyboard insets at attachment and metrics transitions. A dismissal records a monotonic1100ms deadline, respecting Flutter's documented >=1-second Android cooldown. Coverage/pause cancel execution but retain that deadline: rapid return/resume schedules one guarded attempt after the remaining cooldown, rather than losing recovery when Android rejects an early hide. End/dispose clear it. A visible IME suppresses reapply. Async channel failures are logged without stranding controls.

Independent review reproduced a combined dismiss→cover→rapid-return race despite separate timing/cancellation tests passing. The regression uses a platform model that rejects premature hide requests; a final executable mutation that drops the retained deadline must fail while ordinary keyboard recovery still works.

## Discriminating evidence and limits

Test-first evidence covers entering all wizard branches, non-Android, route coverage/return, completion-before-navigation, pending calls/disposal, bounded keyboard timing (including an IME already visible at mount), late skin-dispose policy and stale callbacks. Native tests cover API29 flags preserving status/layout, latest-policy replay/reentrant focus and stale-token guards; modern SDK logic uses explicit seams, not a physical-device claim.

Lead adversarial tests reproduced missed initial-IME dismissal and late edgeToEdge disposal; both became regression tests before fixes. Final executable probes remove completion release or violate keyboard cooldown in disposable fixtures, with targeted assertions and adjacent controls. Final gates/review bind the exact follow-up candidate against baseline8078, never reuse the previous shell's8654-pass receipt.

Parent alone operates the P80X Android10 tablet; no lead/worker adb. Private isolated native-main and service-free labelled policy fixtures preserve original0.9.3 data and private photographs. Original app is not upgraded/reset/uninstalled, and any real-main run needs parent radio/USB isolation because simulate1 only adds mocks. Public photo approval/bundling remains deferred.

No Android11–16/gesture-device hardware, M50Mini, OEM/foldable/multiwindow or quantitative timing/contrast claim follows from Android10/Robolectric. Modern hide/reveal/restore behavior remains a device-validation gap. The fixture demonstrates the actual OnboardingView/bridge over synthetic steps, not account/permission/device business workflows.
