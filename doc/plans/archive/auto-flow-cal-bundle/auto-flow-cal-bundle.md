# #1291 — Bundle Auto Flow Calibration 2.1.1

## Scope

Bundle the pinned `tadelv/decaid-de1-autocal-plugin` `v2.1.1` release as
`auto-flow-cal.reaplugin` using the existing bundled-plugin lifecycle. Keep the
change at Shot Upload parity; no new shared installer, provenance, permission or
recovery architecture.

## Pinned artifact

- Repository: `tadelv/decaid-de1-autocal-plugin`
- Tag: `v2.1.1`
- Asset: `auto-flow-cal-v2.1.1.zip`
- SHA-256: `5df3c73284f4a7220a13b536824033682316dd725b6a3076fdc28f6932146b39`
- Plugin id: `auto-flow-cal.reaplugin`
- Manifest version: `2.1.1`; API version: `1`
- Reviewed permissions: `log`, `api`, `emit`, `pluginStorage`,
  `events.workflow`, `events.shots`, `events.machine`
- Consumed archive entries: `auto-flow-cal.reaplugin/manifest.json` and
  `auto-flow-cal.reaplugin/plugin.js` (plus the optional root directory entry).

## Changes

1. Add `scripts/fetch_auto_flow_cal_plugin.py` with fixed canonical pin, exact
   archive layout and manifest validation, safe staging next to the destination,
   atomic promotion with previous-copy restore, and failure cleanup. No device,
   environment or CLI override of repository, tag, asset or checksum.
2. Extend `tool/ci/flutter_ci_provenance.py` plugin measurement and its tests
   for the new bundle.
3. Add the asset directory to `pubspec.yaml`, scoped ignore rules including
   staging/previous names, `lib/src/plugins/plugin_loader_service.dart` bundled
   path list, and the canonical repository entry in
   `lib/src/plugins/plugin_source.dart`.
4. Wire every Shot Upload acquisition point in `pr-checks.yml`; run the fetch
   test in the Python tools job; add Python 3 to the Linux build image; invoke
   the fetch from `flutter_with_commit.sh` when the repository scripts
   directory is present. Release and development build jobs all run through
   that wrapper, so they acquire the pinned plugin without a duplicate fetch
   step.
5. Add focused tests: fetch validation/promotion failures, bundled manifest and
   new lifecycle fixture coverage in
   `test/plugins/auto_flow_calibration_bundled_test.dart`, canonical source and
   versioned ZIP update selection, alternative-source handling, and provenance
   fixtures.
6. Document acquisition and worktree verification in `AGENTS.md`,
   `doc/Plugins.md` and `doc/AI_TESTING_NOTES.md`.

## Deliberate non-changes

- No change to `plugin_source_service.dart` release asset selection: the
  canonical release has one `.zip` asset, so the existing single-ZIP selector
  already accepts the versioned `auto-flow-cal-<version>.zip` name.
- No duplicate plugin fetch step is added to `release.yml` or
  `develop-builds.yml`; their build steps invoke `flutter_with_commit.sh`,
  which acquires the same pinned plugin once per build.
- No change to shared loader replacement, permission-grant persistence or
  recovery behavior; those remain baseline behavior.
- No change to upstream plugin behavior, calibration algorithms, endpoints or
  other bundled plugins.

## Verification

- Unit tests for archive and manifest validation, traversal/non-regular
  rejection, checksum and download failures, staging cleanup, promotion rollback
  and scoped ignore rules.
- Fixture tests for bundled discovery, default-disabled calibration and no
  calibration writes, explicit machine-control and calibration opt-ins, upgrade
  and retention semantics, restart, canonical source seeding, versioned release
  update and alternative-source permission policy.
- `flutter test` on touched plugin tests and Python tool suites, then full
  `flutter test`, targeted `dart format`, `flutter analyze`, and actual pinned
  fetch with byte digests.
