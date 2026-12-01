# SQLite-owner lane: bounded new-owner SQLite reset

Status: worker implementation for the isolated SQLite/Drift slice of [#1259](https://github.com/decentespresso/decaid/issues/1259). No production caller, no reset enablement, no startup/journal/admission change. Destructive reset for the whole installation stays disabled and #1259 stays open.

This file is the only place that carries the rationale for the code: repository policy keeps explanatory comments out of the implementation and the tests, so every "why" below is deliberate documentation rather than a duplicate of a code comment.

## Outcome

`DatabaseReset.resetOwnedDatabase()` is the missing capability: reset exactly one **closed** SQLite
database below an explicitly owned root, then let the caller reopen the same path through the normal
owners. The existing `DatabaseReset.run()` keeps its semantics and call site; its basename-prefix
quarantine reclaim, recursive directory deletion and type-lookup-as-absence are unchanged, because
they are not an unrestricted new-owner contract. `run()` is used only as the counterexample candidate
in the probes below.

## Assumption this lane is built on

The caller owns the root and has already quiesced it: no concurrent or adversarial writer, no other
process creating or replacing entries, and no live handle on the database or its sidecars. Every
check below observes one listing and acts on it; nothing here claims anything about a root that
changes underneath the reset.

## Contract

Owner: `lib/src/services/storage/database_recovery.dart`. Additive static method plus
`DatabaseOwnerResetReport`, `DatabaseOwnerResetStatus` and `DatabaseOwnerResetFailure`.

```dart
static Future<DatabaseOwnerResetReport> resetOwnedDatabase({
  required String root,
  required String databaseFileName,
})
```

### Owned names

Owned names are derived only from `databaseFileName`: `<name>`, `<name>-wal`, `<name>-shm`,
`<name>-journal`, plus the fixed quarantine directory `.` + `<name>` + `.owner-reset` that this owner
alone writes (`DatabaseReset.ownedQuarantinePath`). Nothing else below `root` is deleted.

The report lists only what the owner acted on: `removedPaths` (live files this call removed) and
`reclaimedPaths` (validated quarantine entries this call reclaimed), plus stable failure codes.
Ordinary unambiguous siblings are neither touched nor listed anywhere in the report; the owner does
not enumerate them or describe them back to the caller. Risk arising from a sibling is expressed only
by refusing, with `nonAsciiEntryName`, `legacyQuarantinePresent` or `ambiguousOwnedName`.

### Required database file name

`databaseFileName` has to satisfy the supported-name contract: ASCII only, shape
`^[A-Za-z0-9_-][A-Za-z0-9._-]*$` (no leading dot, no path separator, no whitespace, no colon), no
trailing period, and a stem (before the first `.`) that is not a Windows reserved device name
(`con`, `prn`, `aux`, `nul`, `com1`-`com9`, `lpt1`-`lpt9`, ASCII-case-insensitive). Everything else is
`invalidDatabaseFileName` with no mutation, which covers traversal, absolute paths, backslash
separators, alternate-data-stream colons, trailing dot/space and reserved names.

`AppDirectories.driftFile` resolves to `streamline_bridge.sqlite` and satisfies the contract. Because
this lane has no callers, the check is deliberately a minimal supported-Decaid-name contract rather
than a general-purpose portable-name validator: it does not model length limits, 8.3 short-name
aliases, or reserved names outside the Windows set above. Non-ASCII names are refused outright rather
than normalised.

### Legacy quarantines are unresolved, never deletable

`DatabaseReset.run()` reclaims quarantine by basename prefix: `<target>.reset-<timestamp>` for the
database and for each of its `-wal`/`-shm`/`-journal` sidecars. A direct entry whose ASCII-folded name
starts with any of those four prefixes is therefore a **possible** quarantine from an earlier
`run()`. The new owner cannot prove provenance for it, so:

- a prefix match makes the result `refused` with `legacyQuarantinePresent`, before any mutation, and
  the entry is preserved byte for byte whether it is a file or a directory;
- a prefix is never authority to delete, and a possible legacy quarantine makes the result
  unresolved rather than `alreadyClean`;
- only the single new quarantine slot `.` + `<name>` + `.owner-reset` is reclaimable, and only after a
  listing shows exclusively regular files whose names are exactly the owned names. Mixed retained
  contents (an expected entry beside an unexpected one), a link, a directory, an unexpected name or a
  non-ASCII name in that slot refuses untouched;
- ordinary unambiguous siblings (another database and its sidecars, `logs/`, `plugins/`, the Hive
  `store/`) are left untouched and do **not** block success.

This costs recoverability for an installation that already has a `run()`-style quarantine on disk:
the new owner refuses until that entry is removed by an explicit decision. Over-rejection is
deliberate, because the alternative is deleting bytes whose provenance cannot be established.

### Name identity is ASCII-only and fails closed

Every direct entry name in the root and in the new quarantine slot must be ASCII. Any non-ASCII name
makes the result `refused` with `nonAsciiEntryName` and nothing is mutated.

The reason is in `doc/AI_STORAGE_NOTES.md`: macOS resolves the retained-package long-s form
`retained-ſkin-package.zip` to `retained-skin-package.zip` while `toLowerCase()` keeps the long s
distinct, so ASCII case folding cannot establish name identity against a non-ASCII sibling. The host
probe in the evidence directory confirms the same for this owner's file name: with only
`ſtreamline_bridge.sqlite` present, `streamline_bridge.sqlite` resolves to it through the filesystem.
Without the check the same fixture reported `alreadyClean` while an entry the OS resolves as the
database path was present - a false clean that would hand the caller the factory database it meant to
reset.

Availability tradeoff: an unrelated non-ASCII sibling blocks the reset until someone removes it. A
portable Unicode name-equivalence model is not established here, so the owner refuses instead of
claiming an equivalence it cannot prove. Nothing is deleted to restore availability.

### Preflight, absence and interruption

- Presence and absence both come from one nonrecursive, non-following directory listing rather than
  `FileSystemEntity.type`, because the pinned SDK reports `notFound` for a lookup that failed and for
  a present entry it cannot classify. A listing failure is `rootUnlistable`/`quarantineUnlistable`,
  never an empty listing.
- Fail closed with status `refused` and no mutation at all for: a database file name outside the
  contract; a missing root, a symlinked root, a root that is not a directory, an unlistable root; a
  non-ASCII direct entry name; a possible legacy quarantine prefix; an owned path that is a link, a
  directory or not a regular file (fifo, socket, device); a direct entry whose name differs from an
  owned name or from the quarantine name only by ASCII case; a quarantine path that is a link, not a
  directory or unlistable; a quarantine entry outside the owned name set or not a regular file.
- Interrupted attempts are attributed exactly: quarantine entries are deleted by exact owned name
  only and the quarantine directory is removed nonrecursively after checked file deletions.
  Live-reset success requires a fresh root listing with no owned name or ambiguous equivalent.
  `alreadyClean` relies on the complete initial observation of no live owned entries plus successful
  quarantine cleanup, under the serialized-root assumption. A database rename failure stops before
  sidecars move; sidecar failures permit further exact-owned progress but always return `incomplete`.
- Statuses: `reset` (live files removed and absence corroborated), `alreadyClean` (no live owned
  entry; may reclaim a stranded new-owner quarantine), `incomplete` (stable failure codes,
  retryable, never reported as success), `refused` (preflight failure, nothing touched). `isClean` is
  true only for `reset` and `alreadyClean`.

## What SQLite alone guarantees, and what it does not

Reset guarantees a recreated schema at the production path with no factory rows. It does not, and
cannot, restore stock content on its own:

- Stock profiles are seeded by `ProfileController.initialize()` from `assets/defaultProfiles/*`
  through `DriftProfileStorageService`, on every start, for a fresh or reset database. A clean install
  therefore ends with exactly the bundled defaults, and the test compares the reset installation with
  a separately created clean-install database on the same build.
- Workflows are guaranteed empty in SQL and stock in memory. After the reset, `workflows` holds 0 rows
  and `WorkflowDao.loadCurrentWorkflow()` returns null, because only `WorkflowDao.saveCurrentWorkflow`
  ever writes that row and nothing seeds one from bundled assets. The stock workflow comes from the
  in-memory owner: `main.dart` constructs `WorkflowController()` (whose field initialiser builds the
  stock workflow with a fresh UUID) and calls `setWorkflow` only when
  `PersistenceController.loadWorkflow()` returns non-null. The test mirrors that sequence -
  `WorkflowController` plus `PersistenceController(DriftStorageService(db))` on the reopened database
  - asserts the load returns null, and compares `currentWorkflow.toJson()` minus `id` against the
  same sequence on a separately created clean installation. The UUIDs differ by construction and are
  the only excluded field.
- Everything else the issue inventories (accounts, credentials, consents, plugin stores, skins,
  Hive, preferences, logs, markers) is outside this owner and outside this lane.

## Tests

`test/unit/services/storage/database_new_owner_reset_test.dart`: 31 passing cases and 1 case-variant
case skipped on this case-insensitive macOS host. Six of the 31 are negative controls, which run in
normal mode like any other test. Six cases are gated on POSIX permissions or `mkfifo` (the
case-variant case also skips on a case-insensitive host), and the long-s case self-skips on a host
that cannot hold or resolve that name; on this host it runs and passes.

- Provisioned installation at the production file name, seeded through the shared companions and
  `DriftProfileStorageService`: shots with and without `annotations.extras.uploaded_to_decent`,
  steams, beans + batches, grinders, the current workflow, one authored factory profile and one
  factory edit of a bundled default (execution content changed, so its content hash differs).
  Reset, then reopen with `AppDatabase` + `ProfileController` and compare content rows and table
  counts against a clean-install database created in a second root. The factory profiles and the
  edited default are gone; the pristine bundled default is back under its own id.
- Workflow freshness through the production owners, as described above: empty `workflows` table, null
  stored workflow, and matching stock workflow content versus a separate clean installation with the
  UUID excluded.
- Real SQLite sidecars: WAL mode is enabled through the running database, the live `-wal`/`-shm`
  bytes are captured and restored after a clean close (the on-disk state an unclean exit leaves),
  and a real hot `-journal` is captured from an open `BEGIN IMMEDIATE` transaction through `sqlite3`.
  Both are removed. Plain-file sidecar shapes are a separate, clearly labelled fixture control that
  proves only exact-name handling.
- Refusals: missing/link/file/unlistable root; nineteen database file names spanning empty, `.`, `..`,
  leading dot, trailing dot, leading/trailing space, segment colon, stream colon, relative traversal,
  absolute path, backslash separator, five Windows reserved-device-name cases, and a non-ASCII
  name; symlinked/directory/fifo owned path; symlinked/not-a-directory/unlistable/non-regular
  quarantine entry; mixed quarantine retained contents; four legacy-quarantine prefixes (database and
  each sidecar) plus a legacy quarantine directory; a non-ASCII sibling on every platform; and a
  host-resolved long-s variant of the database name. Each asserts the failure code, that the owned
  path and the canary are untouched, and that no removal or reclaim was reported.
- Failure and retry: an unremovable quarantine (POSIX `chmod 500`) reports `incomplete` with
  `deleteFailed` and leaves the live database; after `chmod 700` the retry reclaims and resets, and a
  third call is `alreadyClean`. An unwritable root reports `quarantineCreateFailed` and leaves the
  database until a retry succeeds.
- Isolation: an unrelated database and its `-wal`, `logs/`, `plugins/` and a real Hive box under
  `store/` all survive a successful reset, and the Hive box reopens from disk with its value. The
  legacy-looking sibling that used to sit in this test is now its own refusal case, because preserving
  it is no longer compatible with reporting success.

## Negative controls and probe protocol

There is no production fault flag. The guard is read only inside the test file, from
`Platform.environment['NEW_OWNER_RESET_PROBE_GUARD']`; production code cannot see it.

Shape of every probe pair:

- **Normal run** (no guard): the invariant test and its adjacent control both execute the bounded
  `resetOwnedDatabase` behaviour and pass. Nothing is skipped, so the invariants are exercised on
  every full run.
- **Guarded invariant run** (`NEW_OWNER_RESET_PROBE_GUARD=<guard>`): the same invariant test executes
  the real legacy `DatabaseReset.run()` on the same fixture instead of the bounded owner, the
  invariant it asserts is violated, and the run exits 1 with a unique
  `NEGATIVE_CONTROL_FAILED:<guard>` marker. Assertions are filesystem- and report-based, not
  compile-time, so the probe can only fail behaviourally.
- **Guarded adjacent control run** (same guard): the same broken candidate and the same guard, on an
  adjacent VALID fixture - an ordinary owned root, a real directory root, a known existing root -
  still passes and exits 0. That separates "the invariant is load bearing" from "the fixture or the
  injected candidate breaks everything".

The candidate selection lives in the single test helper `runResetCandidate`, and each invariant test
additionally asserts the bounded status/failure codes whenever the guard is inactive, so a wrong code
path is caught in the normal run too.

| Guard | Invariant test (guarded: exit 1, marker) | Adjacent control (guarded: exit 0) |
|---|---|---|
| `legacy_quarantine` | `a possible legacy quarantine is never deleted` - `run()` reclaims the `<name>.reset-…` sibling by basename prefix | `the guarded candidate still resets an ordinary owned root` - the database and `-wal` in a prefix-free root are removed and the result is clean |
| `root_link` | `a linked root is not an ownership boundary` - `run()` follows a symlinked root and removes the database in the link target | `the guarded candidate still resets a real directory root` - a plain root resets and reports clean |
| `absent_root` | `a missing root is not a clean result` - `run()` reports `isClean == true` for a root it never listed | `the guarded candidate still reports a known existing root clean` - an existing empty root is clean without mutation |

Exact commands (all six were executed by this worker; logs in the ignored
`.lane/evidence/sqlite-worker-fix/` directory):

```bash
flutter test --no-pub test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=legacy_quarantine flutter test --no-pub --plain-name "a possible legacy quarantine is never deleted" test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=legacy_quarantine flutter test --no-pub --plain-name "the guarded candidate still resets an ordinary owned root" test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=root_link flutter test --no-pub --plain-name "a linked root is not an ownership boundary" test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=root_link flutter test --no-pub --plain-name "the guarded candidate still resets a real directory root" test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=absent_root flutter test --no-pub --plain-name "a missing root is not a clean result" test/unit/services/storage/database_new_owner_reset_test.dart
NEW_OWNER_RESET_PROBE_GUARD=absent_root flutter test --no-pub --plain-name "the guarded candidate still reports a known existing root clean" test/unit/services/storage/database_new_owner_reset_test.dart
```

Observed: invariants exit 1 with
`NEGATIVE_CONTROL_FAILED:legacy_quarantine: a basename prefix was treated as authority to delete a
possible legacy quarantine (isClean=true)`,
`NEGATIVE_CONTROL_FAILED:root_link: a symlinked root was treated as an ownership boundary and the
database behind it was removed (isClean=true)` and
`NEGATIVE_CONTROL_FAILED:absent_root: a root that was never listed was reported clean`; all three
adjacent controls exit 0.

## Verification performed here

Only the focused iteration requested for this pass was run; the full suite, the timing gate and CI
belong to the lead's isolated gate.

- `flutter test --no-pub test/unit/services/storage/database_new_owner_reset_test.dart
  test/unit/services/storage/database_recovery_test.dart` - 36 passed, 1 skipped
  (31 + 1 skipped in the new suite, 5 in the unchanged recovery suite).
- Red then green for each behaviour change, by temporarily restoring the previous code and re-running
  the new cases: legacy-quarantine refusal (isolated test reported `reset` instead of `refused`),
  non-ASCII refusal (non-ASCII sibling reported `incomplete`, long-s fixture reported `alreadyClean`),
  and the file-name contract (a leading-dot name reported `alreadyClean`). The previous code was then
  restored and the focused suite re-ran green.
- `flutter analyze --no-pub` on both changed Dart files: no issues.
- `dart format --set-exit-if-changed` on both changed Dart files: no changes.
- Host probe of long-s resolution in an ordinary temporary directory: with only
  `retained-ſkin-package.zip` and `ſtreamline_bridge.sqlite` present, `retained-skin-package.zip`,
  `streamline_bridge.sqlite` and `StreamLine_Bridge.sqlite` all resolve.

## Limits and residual risk

- Reopening uses `AppDatabase(NativeDatabase(File(path)))`, i.e. the production database class,
  migration strategy, DAOs and file, but not `AppDatabase.defaults()`'s `drift_flutter` background
  isolate and `AppDirectories` platform lookup. Workflow and profile loading go through the production
  controllers (`WorkflowController`, `PersistenceController`, `ProfileController`), but the resolved
  host path and the isolate wiring remain fixtures at the host-path edge; the production entrypoint
  path is not exercised here.
- No live-writer behaviour is claimed or tested; the contract requires caller quiescence. There is no
  lock probe and no forced close, and no concurrency or adversarial-writer test.
- The ASCII case-fold refusal is exercised only on a case-sensitive filesystem: this macOS host is
  case-insensitive and cannot create the fixture, so that case reports skipped here and runs on the
  Linux CI runner. Name identity beyond ASCII is not modelled at all - non-ASCII direct entry names
  are refused, which is stricter than any equivalence claim.
- The long-s canary is a host-resolved case; on a host that does not resolve the alias, it self-skips
  and only the all-platform non-ASCII sibling case covers the refusal.
- `absenceUnconfirmed` (a fresh verification listing that still shows an owned name or an ASCII-case
  equivalent, or fails) is reached only when the filesystem changes between the reset and its
  readback, so no case asserts it; it is inspection-only cover for a false-success window.
- A possible legacy quarantine is never reclaimed by this owner, so an installation carrying one stays
  refused until a human decides. That is a deliberate availability cost, not a bug.
- All observed filesystem behaviour is local macOS with real SQLite files. No Android, iOS, Windows or
  Linux execution, no power-loss or process-death injection and no durability/directory-fsync claim.
  Rename-and-delete is recoverable by retry, not a crash-safe transaction.
- Nothing here resets Hive, preferences, secure stores, plugins, skins, logs, credentials, consents or
  markers, and nothing wires the reset into the app lifecycle, startup admission, UI or API.

## Issue criteria mapping

| # | Criterion | This lane |
|---|---|---|
| 1 | Two reset modes, destructive confirmation, no external API | not implemented (parent/lane) |
| 2 | Provisioned installation resets to allowlist + fresh defaults | SQLite/Drift store contributed and proven; all other stores outstanding |
| 3 | Machine/scale/skin retention, OS permissions unchanged | not implemented (parent/lane) |
| 4 | New-owner onboarding, consent and account isolation | not implemented (parent/lane) |
| 5 | Fresh bundled profiles/workflows via normal owners | SQLite part proven: profiles reseeded by `ProfileController`, empty `workflows` table plus stock workflow from `WorkflowController`; plugins/skins outstanding |
| 6 | Deterministic failure injection, blocked startup, retryable errors | SQLite refusal/incomplete/retry/no-false-success contributed; marker, process death, other stores and startup admission outstanding |
| 7 | Physical Android end-to-end plus other platform stores | not implemented: no device run, no platform verification |
| 8 | Support/operator docs, inventory update, format/analyze/full suite, review | focused format/analyze/tests only; full suite, timing gate, CI and shared inventory/doc updates left to the lead |
