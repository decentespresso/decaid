# Slice 6 proposal: reacquire an exact clean bundled skin archive

Status: supervisor approved this bounded scope before worker dispatch; no reset, trust-policy or durability approval. Risk L3: installer/package identity and a future persisted-retention prerequisite.

## Smallest useful dependency

Slice 5 records a selected skin ID and qualified asset key, not package bytes. Add one opt-in WebUIStorage operation to reacquire that exact currently bundled source and revalidate its complete archive in memory. It must not depend on the old installed directory (which eventual cleanup would remove), search for a replacement, or equate an asset basename with the declared skin ID. No production caller is added.

The existing owner already injects an AssetBundle, reads its bounded source manifest, scans safe normalized archive layouts and validates decompression/CRC through the Slice 4 helpers. Reuse those helpers and the current normal installer in disposable test roots; do not introduce a second parser, package store, journal field or lifecycle owner.

## Proposed contract / acceptance criteria

1. Given the exact selected skin ID and bundled asset key carried by the existing journal reference, the owner reacquires only that listed build asset, validates its declared package identity independently of its filename, and returns a typed acquired/rejected result. Invalid IDs/keys, unavailable manifests/assets, unlisted sources, declared-ID mismatch and malformed/unsafe payloads reject; no fallback source or URL access.
2. An acquired result holds a defensive in-memory copy of the complete validated ZIP bytes and exact skin ID/asset key. The returned bytes must be the same bounded snapshot that was validated, with no mutable caller alias; a different key declaring the same skin ID must never substitute for the requested source. Validate every file's actual size/CRC and a nonempty runnable index.html through existing qualification helpers and resource/path limits. Returned bytes do not confer reset authority, authenticated provenance, durable retention or availability across upgrades.
3. Reacquisition reads only current build assets. It neither reads nor modifies managed installations, preferences, registry, journal or arbitrary filesystem paths; no initialization, copying/extraction, install, startup/reset wiring, marker arming or cleanup occurs in the new operation. Existing installation/qualification/preflight/journal behavior stays unchanged.
4. Positive evidence uses a different asset filename and declared skin ID, reconstructs the existing journal reference, reacquires without an old installed package, installs the returned archive through the real normal installer into a disposable owned root, then qualifies the resulting exact selected package. Cover flat and single-wrapper layouts; include unavailable/mismatched sources, corrupt non-manifest content, malformed layout, empty/missing entrypoint, and byte-alias mutation controls. All seeded live-root/preference/journal canaries remain unchanged.
5. Destructive reset remains disabled and #1259 remains open. Custom/updated-skin support policy, trust model, retention/durability and platform behavior are not changed.

## Bounded files

Worker: `lib/src/webui_support/webui_storage.dart` and new `test/webui_support/webui_retained_source_acquisition_test.dart`. Lead: this archived design and a narrow `doc/Skins.md` observation-limit note, plus private `.lane` evidence/PR draft. If complete validation cannot reuse current helpers with a small owner-local delta, stop and narrow rather than add machinery.

Focused iteration: `flutter test --no-pub test/webui_support/webui_retained_source_acquisition_test.dart test/webui_support/webui_retention_source_test.dart`. Require test-first red/green. Baseline/final compatibility also covers retention preflight and journal/storage/admission tests.

## Verification and boundaries

Pinned Flutter 3.47.9 / Dart 3.13.7 matches current PR CI; ignored bundled inputs exist. Final candidate-bound gates: changed-Dart format idempotence; focused and storage compatibility tests; `flutter analyze --no-pub`; full `flutter test --no-pub --machine --concurrency=4` plus the current CI timing summary and `--max-active-ms 20000`; relevant current-main CI checks (test-wait guard, release-alias/docs and Apple privacy checks). Run executable counterexamples for identity binding and complete payload validation. Freeze sanitized evidence under private `.lane`, obtain independent two-model review/cross-exam, and map the local conventional commit to the reviewed candidate. Linux build/AppImage smoke cannot run natively on macOS and is explicitly not tested; no platform code changes.

This inactive owner operation needs no running app/device: real filesystem installer/qualification behavior is tested only with disposable fixtures. No live app data, accounts, credentials, hardware, cloud, native purge or physical Android reset/handoff is exercised. Current bundle reacquisition is not escrow, historical byte equality or guaranteed future recovery; persisted source identity/content pinning across upgrades remains unresolved. A future guarded executor must re-observe and preserve/revalidate packages with an explicitly approved durability and trust contract.

## PR #1287 corrective delta

The bounded correction shares the ordinary installer's pure nullable-string manifest validation with clean-source reading, preserving installer precedence and ID semantics. Exact acquisition still requires an independent declared ID, never a filename-derived identity. Non-string name, description and version each receive separate negative coverage, with omitted/null and flat/wrapped real-installer controls.

Inspect archive 4.0.9's parsed `ZipFile` contract: its size fields are populated from central metadata for ordinary entries and replaced by descriptor values for bit-3 entries; its CRC is likewise replaced by the descriptor CRC for bit-3 entries. Compare these decoder-provided descriptor fields to the central header before clean-source qualification/acquisition. Preserve the existing local-header/layout/inflation/content checks and the ordinary installer. Negative tests operate only on inert parsed metadata, one differing field at a time; a normal valid descriptor ZIP establishes real reader/installer wiring. No malformed descriptor archive or bypass recipe is part of this work.

Consider the acquired-status/null-fields invariant only through a small API-local constructor change. No escrow, lifecycle integration, reset authority, platform durability, human attestation or external G4 approval is added. Re-run the existing gates, executable safe counterexamples and independent two-model review/cross-exam against a new frozen candidate based on published SHA `327122db1834c2560d1c3c8188c37cd4649de162`. Preserve original evidence; store the separate corrective closeout and sanitized packet privately under `.lane`.

Non-goals from #1259: backend data deletion, actual machine reset, OS factory reset, an MDM/provisioning protocol, remote API, onboarding-v2 visual redesign.
