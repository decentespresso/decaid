# Onboarding visual assets (v31 reference)

`Decaid-Guided-Onboarding-v31.html` is the visual reference for the guided
onboarding shell shipped under `lib/src/onboarding_feature/widgets/`. It is a
private team attachment (Basecamp comment 10555098819, 2026-11-29) and is **not**
part of this repository.

## Approved usage and provenance

- The maintainer explicitly approved the v31 visual assets for the public
  repository and release builds, clarifying that the earlier restriction was
  intended for screenshots in the PR body. This supersedes the private-only
  photo decision recorded during #1327.
- All 28 original WebP files (14 portrait/wide pairs) are included under
  `assets/onboarding/` and registered in `pubspec.yaml`. Welcome now loads its
  photographs from the normal app bundle, without local build overlays.
- The reference HTML remains private and is not committed. Runtime captures,
  PR screenshots and private review artefacts are not part of this asset import.
- Source: Basecamp comment `10555098819`, attachment `921646527`,
  `Decaid-Guided-Onboarding-v31.html` (14,004,600 bytes).
  SHA-256: `10553330316f381eee6bbbfab4153a396a6c5e6f8d1013995a64e19d08455261`.
- Approval does not assert that the photographs are original Decent artwork or
  that hardware in them matches a shipping configuration.

## The 14 `stepImages` entries

Transcribed from the reference `stepImages` object. `portrait`/`wide` are the
reference `object-position` values; the app converts them to an `Alignment` with
`onboardingFocalPointFromPercent`. Portrait assets are used by the tall column of
the wide/split layout; wide assets are used by the compact stacked banner, which
matches the reference's own `source media` swap.

| v31 key | portrait asset | wide asset | alt text | portrait focal | wide focal |
| --- | --- | --- | --- | --- | --- |
| `welcome` | `welcome-portrait` | `welcome-wide` | White DE1 on a sunlit wooden table | `50% 50%` | `55% 52%` |
| `import` | `import-portrait` | `import-wide` | Black DE1 with its tablet displaying shot data | `50% 50%` | `50% 25%` |
| `nearby` | `nearby-portrait` | `nearby-wide` | White and oak DE1 on a sunlit stone counter | `50% 50%` | `50% 50%` |
| `bluetooth` | `bluetooth-portrait` | `bluetooth-wide` | White and oak Decent DE1 with its mounted tablet displaying shot data | `50% 50%` | `50% 50%` |
| `bluetoothGuide` | `bluetoothGuide-portrait` | `bluetoothGuide-wide` | White and oak DE1 with its grouphead and brewing light illuminated | `50% 50%` | `50% 50%` |
| `location` | `location-portrait` | `location-wide` | White and oak DE1 with mounted tablet | `50% 50%` | `50% 50%` |
| `notifications` | `notifications-portrait` | `notifications-wide` | Tablet displaying shot curves on a white and oak DE1 | `50% 50%` | `50% 25%` |
| `battery` | `battery-portrait` | `battery-wide` | Black DE1 beside its separate tablet running espresso software | `80% 75%` | `70% 85%` |
| `account` | `account-portrait` | `account-wide` | A person working with a real black Decent DE1 | `68% 50%` | `50% 50%` |
| `devices` | `devices-portrait` | `devices-wide` | Digital espresso scale on the drip tray of a black DE1 | `22% 95%` | `50% 90%` |
| `skin` | `skin-portrait` | `skin-wide` | Three white Decent espresso machines with different finishes | `50% 50%` | `50% 50%` |
| `plugins` | `plugins-portrait` | `plugins-wide` | A person selecting a plugin on a tablet with a Decent DE1 espresso machine in the background | `50% 50%` | `50% 50%` |
| `learn` | `learn-portrait` | `learn-wide` | Two DE1 machines with tablets showing live espresso curves | `50% 50%` | `50% 20%` |
| `ready` | `ready-portrait` | `ready-wide` | Espresso flowing directly from an exposed bottomless portafilter with its handle visible | `60% 0%` | `60% 0%` |

## Decaid step mapping

The v31 flow ids are not the production step ids. This is the mapping for future
step migrations; only `welcome` is migrated in this slice.

| Decaid step id | v31 key | Status |
| --- | --- | --- |
| `androidWarning` | - | No reference photo; stays on the legacy scaffold. |
| `welcome` | `welcome` | Migrated to `GuidedOnboardingShell`. |
| `login` | `account` | Legacy step; candidate for a later slice. |
| `shot-upload` | - | No reference photo; approved existing copy stays unchanged. |
| `permissions` | `notifications`, `battery`, `location`, `bluetooth`, `bluetoothGuide` | Out of scope (#819 and the permission follow-ups). |
| `initialization` | - | Legacy step. |
| `import` | `import` | Legacy step; candidate for a later slice. |
| `scan` | `nearby`, `devices` | Legacy stage; #1141 owns discovery UX. |
| - | `skin`, `plugins`, `learn`, `ready` | Not production steps in this slice. |

## Committed asset contract

`lib/src/onboarding_feature/onboarding_presentation.dart` holds one
`OnboardingStepPresentation` per step id: readable label, optional semantics
label, title/body/support/action copy and the `OnboardingHeroArt` entry (asset
paths, alt text and both focal points). `OnboardingHero` loads the bundled asset
when a caller supplies artwork metadata. It retains a non-blocking
`Photo unavailable` placeholder when art is absent or fails to load, and the step
actions stay available. Bundling the catalogue does not migrate the remaining
legacy steps or add new stages.

`test/onboarding/onboarding_assets_test.dart` checks that all 28 expected paths
are in Flutter's asset manifest and decode successfully. Hero tests verify actual
Welcome image rendering in both layouts and retain missing-image fallback tests.
Welcome goldens wait for decoded images before capture.

## Extraction integrity

All 28 files were decoded from the reference `photoAssets` WebP data URIs, for a
total of 7,654,950 bytes. The four hashes recorded during the original private
preview match the bundled files:

| file | bytes | pixels | sha256 |
| --- | --- | --- | --- |
| `welcome-portrait.webp` | 537822 | 1187x1065 | `1c846673d0c10e4be22e0299cccf09416204dc1d516d79e5e1985824c21c79d7` |
| `welcome-wide.webp` | 500916 | 1495x794 | `8d3c739b2cf8c3fe5973b5f32a6f337c2559431cfa2eb6ce1d38900687438479` |
| `devices-portrait.webp` | 422592 | 1392x1201 | `044fac7044efb98d10edee93556e2202a48ee7e702be930775e13c2b30e5c14e` |
| `devices-wide.webp` | 309870 | 1638x696 | `7084f0e16f4635c1fc64275718a74637cbf7ec68f470464382b60da33e42774a` |

Original bytes are preserved; nothing was re-cropped or re-encoded. Cropping is
applied at render time by `BoxFit.cover` plus the reference focal alignment, so
the same file serves the portrait and wide compositions.

No private HTML, base64 payloads, preview APKs or runtime screenshots are needed
to build or test the bundled artwork.
