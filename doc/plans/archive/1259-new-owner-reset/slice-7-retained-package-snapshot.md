# Slice 7 proposal: isolated retained package snapshot

Status: supervisor approved the bounded fixed-slot persistence/readback prerequisite before implementation. L3: persisted recovery package bytes; no reset, trust-policy or durability authorization.

## Outcome and smallest useful prerequisite

Slice 6 reacquires a fully validated, defensive ZIP snapshot from current build assets. The next missing capability is keeping exactly those bytes in the existing recovery namespace and reading them with a fresh storage reader after the original AssetBundle is unavailable. This proposal deliberately stops before journal binding or cross-upgrade restore policy.

Owner: extend the existing recovery file-storage owner in `new_owner_reset_journal.dart`, reusing its filesystem operation/fault seam. WebUIStorage remains the only package validator and normal installer. Add opt-in snapshot write/read methods; no caller in production, new store service, archive parser, package manifest format or startup owner.

## Contract proposed for approval

1. Accept only a successful `CleanSkinSourceAcquisition`, bounded to 32 MiB for this inactive operation (larger acquired archives reject without changing normal acquisition/installation). Store its exact defensive bytes in `retained-skin-package.zip` with fixed `.staging` sibling beneath an explicitly supplied, already owned recovery directory. Return a typed handle containing selected skin ID, exact bundled asset key, byte length and SHA-256. No path supplied by a skin or handle becomes a filesystem path. Handle identity labels are caller supplied: digest and length verification authenticate neither those labels nor package provenance.
2. Stage, flush, close, publish and read back before returning success. Reuse existing file-operation injection. A pre-existing different package, stale staging file, non-regular file or ambiguous state rejects without overwriting/deleting evidence. Repeating the identical snapshot is idempotent. Scope assumes a serialized caller under existing recovery ownership; no concurrent-writer or adversarial TOCTOU guarantee.
3. A fresh reader supplied the expected handle reads only the fixed slot, bounds the actual read to the expected length (itself capped at 32 MiB), checks length and digest and returns defensive bytes or a typed rejection. Missing, changed, unreadable, oversized and symlinked bytes fail visibly. No fallback to current assets or installed directories. Digest/CRC are content consistency checks, not authenticity or execution authority.
4. Disposable integration tests acquire a synthetic selected bundled ZIP, preserve it, discard the original reader/assets, reconstruct the handle and fresh storage reader, read back exact bytes, and install/qualify through the existing normal installer. Cover flat/wrapped packages, identical retry, conflicting bytes, interrupted staged writes, readback failure, missing/changed files, path/symlink canaries and unrelated journal/live-root canaries. No malformed archive generation or bypass workflow.
5. Existing journal v1/v2 parsing, serialization, transitions, admission, installer and source qualification stay unchanged. No production writes, marker arming, reset, deletion, lifecycle wiring, settings/UI/API, secrets, cloud or device action.

## Binding and compatibility

The existing journal's `packageId` is a qualified build asset key, not a byte identity. It cannot bind an exact snapshot if a different build reuses that key. The returned handle binds bytes for this isolated operation, but is NOT persisted in the journal in this slice. Fresh-reader proof reconstructs the explicit expected handle in a fixture; it does not demonstrate autonomous restart recovery. A later approved journal binding/version decision is required before any executor may use preserved bytes. No schema change is necessary for this bounded prerequisite; strict v1/v2 remain unchanged and older builds never call these new methods.

Alternatives: (a) embed a digest/length in a new journal schema now: integrates binding but widens compatibility and cross-upgrade decisions before storage behavior is established; (b) sidecar JSON metadata/new package store: duplicates ownership and introduces unnecessary format/commit coordination; (c) only add more acquisition tests: no new recovery capability. Recommend the smallest fixed-slot storage operation, with explicit binding limitation.

## Boundaries and outstanding decisions

Successful readback proves observable filesystem persistence in a disposable macOS test root, not directory durability, power-loss survival, mobile/native behavior or final escrow/restoration. Flush is not directory sync. Failure may leave staging or final bytes; refuse ambiguous state, preserve evidence and require an explicit future recovery policy rather than automatically deleting it. An I/O error after publication must not be reported as a successful write unless exact readback establishes the intended bytes.

Operator decisions remain: cross-upgrade selection and package trust, custom/updated skins, platform/native durability and loss recovery, journal binding/schema compatibility, and every live-reset blocker in capabilities/inventory. Keep destructive reset disabled and #1259 open. Non-goals: backend data deletion, actual machine reset, OS factory reset, an MDM/provisioning protocol, remote API, onboarding-v2 visual redesign.

## Implementation observations

The existing required journal filesystem seam stays unchanged. An additive bounded-read interface is implemented by the existing I/O implementation; snapshot methods reject injected journal-only operations that cannot bound reads, never fall back to unbounded reads. Existing journal serialization and transitions are untouched. Successful identical retries read and verify bytes rather than restage them. Publication requires exact readback and staging absence, including the rename-committed-then-threw case. Copy-to-final with staging left behind rejects and preserves both entities. Write/flush/close/rename/readback failures never trigger cleanup.

Fresh-reader integration uses the independently retained original fixture bytes to construct the expected handle, not slot-derived expectations; an empty recording bundle accompanies normal installation and managed selected-skin resolution. This proves runnable managed installation from returned bytes without bundle reacquisition. It does not authenticate caller labels or prove a trust policy for future builds.

## Files and verification

Worker: `lib/src/services/storage/new_owner_reset_journal.dart`; new `test/unit/services/storage/new_owner_retained_package_test.dart`. Stop for scope review if WebUI changes or more product owners are needed. Lead pure-text exception: this design (archive before completion), inventory and narrow storage/skin documentation, private evidence/PR draft.

Focused iteration: `flutter test --no-pub test/unit/services/storage/new_owner_retained_package_test.dart`. Test first, behavioral pre-fix failure then unchanged passing assertions. Final candidate-bound gates: changed-Dart format, focused storage/skin/admission/preflight suites, `flutter analyze --no-pub`, full `flutter test --no-pub --machine --concurrency=4`, timing summary and 20000ms active threshold, current applicable CI script checks. Pin Flutter to `.github/workflows/pr-checks.yml`. Execute digest/conflict/interrupted-publication counterexamples on disposable fixtures, freeze packet, obtain two independent different-model reviews and one cross-exam, then map local commit to candidate. No Linux build/AppImage acceptance from macOS; no hardware/platform reset acceptance.
