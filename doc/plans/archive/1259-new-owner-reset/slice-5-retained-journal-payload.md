# Slice 5 proposal: lossless retained configuration in the existing journal

Status: supervisor approved this bounded engineering scope before worker dispatch; no production integration or destructive-reset approval.
Risk: L3, persisted recovery data and future cross-owner retention boundary.

## Objective and smallest useful delta

Slice 4 qualifies clean build-bundled skin bytes, read-only. Slice 3 observes the device/skin allowlist. The existing journal can already persist IDs and a generic skin package reference, but cannot carry Slice 3's necessary selected-device implementation/transport metadata. It also has no typed bridge that refuses rejected or mismatched skin observations. Add that missing representation/bridge inside the existing journal owner, not a new escrow store or lifecycle owner.

This is **retained journal payload readiness**, not completed retention escrow. Persistence is exercised only through existing journal APIs in disposable tests. No production caller writes or arms a marker. No clean ZIP bytes are preserved and an asset key is not a durable package handle. A future guarded operation still needs package acquisition, revalidation and platform durability.

## Confirmed source facts

- `new_owner_reset_journal.dart`: schema v1 already owns `NewOwnerResetRetainedConfiguration` (preferred machine/scale IDs and optional `RetainedSkinReference(skinId, packageId)`); `beginReset` writes it before advancing existing stages. It has no reconnect metadata fields.
- `new_owner_retention_preflight.dart`: accepted allowlist carries nullable selected IDs, nullable typed implementation/transport metadata, and selected managed skin ID/directory observation. Null automatic selection and `usb-hds:any` deliberately carry no metadata; manual WiFi and owner-built Bengle scale IDs retain their existing semantics.
- `webui_storage.dart`: `CleanSkinSourceQualification` carries only qualified skin ID and bundled asset key or rejection. It guarantees neither atomicity nor preserved bytes.
- Existing file-store replacement/flush, ambiguity classification, lease/claim and startup admission remain authoritative. File flush does not sync directory metadata; power-loss durability is not established.

These are inspection findings at base `75d490f4`, not new execution evidence. No live app data or credentials were inspected.

## Proposed in scope

1. Extend the existing retained configuration with optional typed selected-machine/scale reconnect metadata (implementation and transport only). Reuse the preflight metadata type rather than creating a parallel model. Keep IDs and skin reference in their current owners.
2. Add a narrow pure conversion factory on the retained configuration from the existing preflight result and clean-source qualification. It rejects rejected observations, mismatched selected skin IDs, blank IDs, incomplete/contradictory ID-to-metadata presence, and invalid bundled asset references. It stores only selected IDs, selected reconnect enums, selected skin ID and the qualified bundled asset key in the existing `packageId` field. Do not persist managed-directory names, runtime paths, names, manifests, accounts, registries, credentials or payload bytes.
3. Introduce strict schema v2 serialization for the additional fields. Read strict v1 fixtures without inventing missing metadata or asserting restore readiness; preserve the original version on round-trip/transition of legacy records so missing metadata is never silently upgraded into complete retention. New typed payloads use v2. Unknown versions/keys/types/enums and inconsistent v2 fields reject as unreadable. No eager migration/write on load. Older builds reject v2 conservatively.
4. Test production file-store round trips/reconstruction, transitions, refusal-before-write, legacy compatibility and failure preservation on disposable roots. No new persistence API or marker state.

The worker may narrow implementation details if the representation can be made smaller while satisfying these requirements, but must escalate any owner/schema/policy expansion.

## Observable acceptance criteria

1. Existing allowlist + same-ID qualified clean bundled source converts losslessly into the existing retained configuration, including selected reconnect metadata and null/USB selector semantics. Only allowlisted fields serialize.
2. Rejected/mismatched/unqualified observations and incomplete/contradictory ID-to-metadata presence cannot produce a new complete payload or write any journal. Asset keys cannot become arbitrary paths/URLs. No package-preservation or reset-readiness claim follows conversion.
3. Schema v2 is strict at all nested levels; unknown keys/types/enum values or inconsistent ID/metadata combinations fail closed. Existing strict v1 records remain readable and explicitly legacy/incomplete, preserve their version on transition, and are never silently upgraded or overwritten on failed reads.
4. Existing journal file persistence reconstructs complete v2 payloads unchanged; staged-write failures, stale/released owners and unreadable state preserve existing conservative behavior and canaries. Existing transition/admission/preflight/source suites remain green.
5. No production integration, recovery-marker arming, deletion, copy/extraction, restore execution, lifecycle owner, startup/replay/CLI change, UI/API, consent/account/cloud/native/device action. Destructive reset stays disabled and #1259 stays open.

## Exact proposed file boundary

Product: `lib/src/services/storage/new_owner_reset_journal.dart` only, reusing existing imported result/model types. Tests: `test/unit/services/storage/new_owner_reset_journal_test.dart` only. Lead may archive this design and update the existing inventory/journal design documentation with the new representation boundary under the pure-text exception. No WebUI/preflight behavior change is planned.

## Verification

Baseline: existing journal and retention preflight suites. Focused red-to-green: new journal conversion/schema/real-file cases fail on the base, then pass unchanged after implementation. Parent reruns them. Final frozen-candidate gates: changed-file formatting; journal + preflight + clean-source + storage/admission focused suites; `flutter analyze`; full `flutter test --machine` recording `build/test-results/flutter-events.json`; timing summary and `--max-active-ms 20000`. Match CI SDK. Executable counterexamples must remove metadata preservation/strict validation and demonstrate discriminating failures. Independent two-model review and cross-exam inspect the same candidate and receipts.

Tests use synthetic canaries and owned temporary directories only. No hardware/runtime app is required for this inactive representation. Normal startup and owners are unchanged; runtime/native behavior is not inferred from unit tests.

## Structural completeness, not execution authority

The existing constructor remains legacy/incomplete; `fromPreflight` produces complete v2 payloads only after strict serialization validation. `isComplete` describes the payload shape, not eligibility to erase or restore. v2 checks known enum names and exact ID-to-metadata presence rules, including automatic selection and the USB selector. The existing preflight remains the owner of role/implementation/transport compatibility; its private support table is not duplicated. Constructible result objects and an editable journal are not authenticated authority. A future guarded executor must re-observe through the actual owners and revalidate semantics and package availability before using this data. No current production path executes such data.

Lead validation found and returned three gaps for a second single-writer pass: conversion previously returned structurally invalid payloads, arbitrary relative asset keys were accepted, and direct retained decoding did not reject unknown versions. The fixes and discriminating regression evidence are retained privately with the lane.

## Compatibility and remaining blockers

Strict v1 compatibility retains recovery admission and all old transitions without pretending legacy IDs alone are a complete new payload. Downgrading a v2 marker to an old build fails closed. No Drift migration or public API/spec change.

Still unimplemented: clean package acquisition/preservation across app changes, custom/updated package provenance policy, a quiesced operation guard and revalidation, recovery-marker arming, directory-sync/power-loss guarantees, all store cleanup/readback, native secret/browser/telemetry purge, race/drain fencing, actual restoration/reconnect invariance, handoff/customer onboarding, destructive UI and physical Android end-to-end evidence. No native/security/durability policy change is proposed.

Non-goals from #1259: backend data deletion, actual machine reset, OS factory reset, an MDM/provisioning protocol, remote API, onboarding-v2 visual redesign.
