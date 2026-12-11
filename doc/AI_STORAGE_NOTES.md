# AI Storage Notes

Read this when changing database schema, migrations, persistent settings, SharedPreferences keys, or profile storage. Skip it for changes that only use runtime state.

## Source Of Truth

- Database: `lib/src/database/app_database.dart` (Drift/SQLite via `@Database` annotation).
- DAOs: `lib/src/daos/` (data access objects).
- Mappers: `lib/src/mappers/` (domain ↔ Drift row mapping).
- Profile storage: `lib/src/services/profile_storage_service.dart` → `DriftProfileStorageService` → `ProfileDao` → `ProfileRecords` table.
- Settings: `lib/src/services/settings_service.dart` → `SharedPreferencesSettingsService`.
- Storage service: `lib/src/services/storage_service.dart`.

## Hard Rules

- Schema version is tracked in the Drift `@Database` annotation. Bump it on every migration.
- New tables need a migration entry in the `onUpgrade` callback.
- Domain models and Drift-generated code share class names (`ShotRecord`, `Workflow`, `ProfileRecord`). Use prefixed imports: `import '...shot_record.dart' as domain;` or `hide Workflow` on the database import.
- Profiles go through `ProfileStorageService` interface, not direct DAO access.

## Storage Locations (issue #508)

Internal, non-user-authored data lives under Application Support on desktop (Linux/macOS/Windows). Mobile (Android/iOS) keeps the existing Documents-based layout; the app sandbox already isolates it there.

| Data | Desktop | Mobile |
|------|---------|--------|
| Drift database | `<support>/streamline_bridge.sqlite` | `<docs>/streamline_bridge.sqlite` |
| Hive boxes | `<support>/store` | `<docs>/store` |
| Installed plugins | `<support>/plugins` | `<docs>/plugins` |
| Web UI skins | `<support>/web-ui` | `<docs>/web-ui` |
| Logs (`log.txt`, `webview_console.log`) | `<support>/logs` | `<docs>` |

`AppDirectories` (`lib/src/services/storage/app_directories.dart`) is the single resolver. Consumers must not call `getApplicationDocumentsDirectory()` for internal state. There is no in-app migration: pre-change desktop users export a full backup before upgrading and restore after (rationale: `doc/plans/archive/app-data-out-of-documents/design.md`).

Gotchas:

- `RotatingFileAppender` requires its parent directory to exist at construction; `main()` creates the logs directory explicitly.
- `Hive.init()` does not register the Flutter `ColorAdapter`/`TimeOfDayAdapter` that `Hive.initFlutter()` did; `main()` calls `ensureFlutterTypeAdaptersRegistered()` after `Hive.init()`.
- Web UI downloads/extraction use `Directory.createTemp()` under the temp directory, never fixed names (`/tmp` is shared on Linux).
- Log readers (feedback, export, import report, discovery views) read `<logs>/log.txt` via `AppDirectories.logs`.
- `AppDirectories.logs` is the whole support/Documents root on mobile, so it is **not** a log-only directory: it also holds the database, the Hive store, plugins, and web-ui. Never walk it. Read `log.txt` and `webview_console.log` by literal name (`lib/src/services/export/support_package.dart`).
- CI (`pr-checks.yml` Linux build smoke) runs the app with controlled `XDG_DATA_HOME`/`XDG_CONFIG_HOME`, asserts resolved paths, then fresh-starts the app and requires `log.txt` under `XDG_DATA_HOME`.

## Storage Ownership

| Store | Owner | Purpose |
|-------|-------|---------|
| Drift DB | `AppDatabase` | Shots, workflows, beans, grinders, profiles, settings |
| `SharedPreferences` | `SharedPreferencesSettingsService` | App settings (telemetry consent, feature flags, preferences) |
| Private `SharedPreferences` snapshot | `NotificationCenter` | Retained native notices, action descriptors, order and read status |
| Secure store | `DecentAccountService`, `PluginLoaderService` | Account credentials, API tokens, secure plugin settings |
| File system | `StorageService` | Data export, log files, skin assets |

Keep these stores independent. A settings reset must not clear account credentials unless explicitly requested.

## Plugin Storage Coordination (issue #994)

`StorageOperationCoordinator` (`lib/src/services/storage/storage_operation_coordinator.dart`)
admits every `host.storage` operation and every `/api/v1/store` request, and provides the
maintenance boundary that backup restore uses. `PluginManager` owns the single instance;
`startWebServer` passes it to `KvStoreHandler` and `KvStoreExportSection`. The behaviour is
specified in `doc/Plugins.md` ("Correlated storage results") and `doc/Api.md` (store routes,
data import); this section only records why it is built this way.

- **Keyed by Hive box, not by generation or store instance.** The plugin store and the REST
  store are different `HiveStoreService` instances, but `Hive.openBox` lowercases the name and
  returns the already-open box. Each store's `default` alias is different (`kvStore` for REST,
  `plugins` for the plugin store, reachable by a plugin whose id is `default`), so the
  coordinator cannot canonicalise names on its own: callers pass
  `KeyValueStoreService.namespaceIdentity`, the same function `HiveStoreService` uses to open
  the box. Keys are not folded because Hive keys are case-sensitive.
- **Maintenance drains writes, not reads.** A read cannot change what a restore writes, and a
  read stuck in the backend must not block restoration; admission refuses new reads while the
  namespace is held. No snapshot semantics are offered to reads admitted earlier.
- **A timeout cannot cancel a Hive write.** `KeyValueStoreService` has no cancellation, so a
  write that started and missed its deadline is indeterminate and its key stays quarantined
  until the backend future settles. The coordinator is in-memory, so process restart is the
  only recovery boundary.
- **One deadline bounds everything.** Each operation's timer starts when it is admitted,
  including time spent waiting for capacity or behind earlier writes to the same key. Unload
  drains therefore need no deadline of their own, and maintenance waits one operation deadline:
  by then every write admitted before the guard has settled or is quarantined.
- **Legacy commands wait for capacity, version 2 commands do not.** The legacy events carry no
  error, so refusing a legacy command at the budget silently dropped writes (newest value lost)
  and events. Legacy commands queue FIFO for a slot instead; a freed slot is handed straight to
  the next waiter, so other callers cannot overtake it. The waiting queue is bounded per
  namespace (`maxWaitingPerNamespace`), and overflow is logged as a warning.
- **Key validation.** `hive_ce` only `assert`s the UTF-16 length of a string key but writes its
  UTF-8 length into one byte, so a key over 255 UTF-8 bytes (multibyte keys even in debug
  builds) is written without error and the box then fails to reopen. The coordinator refuses
  such keys with `invalid_key`, and backup restore skips them with a per-entry error.
- **Restore ordering.** `DataExportHandler` imports `store.json` before every other section so
  that a refused maintenance boundary aborts the import before any section is applied. Holding
  the boundary across the whole import was rejected because it would block plugin storage for
  the full duration of shot and profile imports.

## Plugin storage backup contract (issue #1235)

`store.json` retains its `namespaces` map and may add additive `ownership`
metadata containing validated plugin ID/namespace claims. Installed, disabled,
and explicitly recorded previously installed or restored plugins can be
exported without opening their namespace in the current session. Ownership is
explicit and validated: it is not inferred from namespace naming or arbitrary
Hive files. Legacy archives without ownership metadata remain compatible, and
unidentified legacy namespaces remain ordinary storage.

Ordinary plugin storage may contain sensitive values and exported archives must
be handled accordingly. The separate secure credential store, including secure
plugin settings, is excluded from backup and synchronization. In protected
mode, unauthorized exports omit protected plugin storage and expose only the
non-sensitive generic `omissions: ["protected_plugin_storage"]` flag.

An unsafe plugin-storage restore is returned as one session-scoped `202`
pending import with a temporary opaque ID. Only one pending archive is retained;
status and bearer credentials are not persisted across restart. The status and
cancel routes require current authorization. Before execution, authorization,
ownership, eligibility, and safety are revalidated. Outcomes are explicitly
`pending`, `completed`, `cancelled`, or `failed`; omitted or refused plugin
storage and pending, cancelled, or failed synchronization are never reported as
successful completion.

## Legacy Skin Port Assignments

`webUISkinPorts` stores serving-path-to-port assignments. Skin discovery prefers
the canonical directory when duplicate manifest IDs exist, but retains the
same-ID legacy paths in memory. `WebUIService` transfers an existing legacy
assignment to an unassigned canonical path before allocating or binding its
port; `main.dart` wires the storage lookup into the service. The legacy key is
removed from the saved map so ports stay unique. Existing canonical assignments
and unrelated skins are unchanged. Failed persistence leaves the in-memory
assignment usable and the unchanged persisted legacy mapping available for a
retry after restart. No folder, browser profile, preferences key or Drift schema
is migrated or deleted. This preserves the origin, not direct customizations to
files replaced by a skin update.

## Native Notification Snapshot

`NotificationCenter` owns `private.notificationCenter.v1`, a versioned JSON
snapshot in SharedPreferences. `main()` restores it before constructing the
plugin loader. It never uses the generic Hive namespace store or exposes its key
through the skin API. No Drift schema change is involved.

The snapshot includes host/plugin namespace, source identity, local ID, message,
approved action descriptors, content revision and read status in display order.
It excludes executable callbacks, contexts, credentials and runtime generations.
Actions stay disabled after restoration until the current source revalidates
them. Runtime action bindings survive read-state changes but not generation
retirement, content replacement or removal.
The trusted update owner revalidates retained updates before enabling View,
Download or the explicit Skip this version action. Reading never skips a version.
The binding's confirmation state is runtime-only and is not part of the snapshot.
The unconfirmed host-update row offers a manual Check for updates action instead
of its saved View/Download descriptors. It uses the existing update service;
this control and its checking/error state are not persisted or exposed to plugins.

The center serializes writes and updates visible state only after a successful
save. Failed writes retain the previous state and expose a storage error. Invalid
or unknown snapshots block mutations and preserve the raw stored value; there is
no destructive reset fallback. Limits remain five notices per plugin and twenty
plugin notices overall, plus one reserved host-update notice.

Shutdown/reload preserves the snapshot. Explicit unload, disable, uninstall,
notification-permission removal and source resolution remove
the affected notices through the same serialized write path.

The installed
`shared_preferences_windows` 2.4.1 implementation maintains separate whole-file
caches for legacy SharedPreferences and SharedPreferencesAsync. Notification and
plugin writes use the legacy API while app settings use Async. Interleaved writes
previously overwrote retained notifications, read status or a saved skipped
version. Windows startup now calls `initializeWindowsPreferences` before either
API is used. The Async platform adapter delegates to the existing legacy backend,
so both APIs share its one warmed cache and file. Raw prefixed legacy keys and
unprefixed Async keys retain their existing meanings; no migration is required.
The shared adapter serializes reads and mutations. Failed writes restore the
affected backend cache entries before another client can read or save them;
reloading the legacy preferences cache alone does not undo Windows backend
mutations. Failed backend writes/removals throw rather than claiming successful
Async saves.
`windows_preferences_test.dart` uses the actual Windows file backend in a temporary
directory, interleaves both APIs, reconstructs them from disk and checks retained
notifications, read state, skipped versions and unrelated settings. Failure tests
also cover publication, reading, resolution, Async set/remove/clear and a settings
write queued during a failed notification save. This does not
provide cross-process or multi-isolate synchronization; the app's preferences
owners run in its main isolate.

## Recovery Package Destination Rule

The recovery package reads its own app data as sources, so a destination that
aliases a source would let a save destroy the thing it is trying to preserve.
`buildSupportPackage` (`lib/src/services/export/support_package.dart`) rejects a
destination whose directory holds sources:

- the drift file's directory and the log directory are rejected by **equality**,
  because their sources are direct children only (the database, `-wal`, `-shm`,
  and the two log files);
- the Hive directory is rejected by **containment**, because it is enumerated
  recursively, so a nested subdirectory is source territory too.

Directories are compared after `resolveSymbolicLinks`, which resolves symlinked
ancestors and returns the on-disk path, so neither a symlinked parent nor a
case-only difference on a case-insensitive filesystem slips past a lexical check.
Per-file path comparison is not sufficient here and was replaced.

The archive is staged in the app's own temporary directory and then copied onto
the selected path, so no predictable path (`<destination>.part`) is ever opened
for writing. A predictable path is itself a hazard: `FileMode.write` follows an
existing symlink and truncates its target. Staging must not happen beside the
user-selected destination, because the macOS App Sandbox grants only the
selected URL (see `AI_BUILD_NOTES.md` Footgun #6).

`DatabaseReset.run()` also reclaims `<target>.reset-*` quarantine left by an
earlier attempt before it touches the live targets, so a retry cannot report
`isClean` while quarantined data from the previous attempt is still on disk.

## Retained Package Absence Observation

`NewOwnerResetJournalFileStore` publishes and reads `retained-skin-package.zip`
and its `.staging` sibling inside the trusted new-owner recovery root. All four
retained-package and prepared-envelope entrypoints select the terminal directory
boundary from the raw platform spelling before root lookup or child derivation.
They reject raw `..` components, peel only trailing separators and terminal `.`
components while preserving filesystem/volume roots, then inspect the terminal
entity without following links. A linked, missing/unresolved or non-directory
root is refused. Enumeration and subsequent I/O use the validated spelling;
prepared journal binding runs afterward and also refuses raw `..` in the store
path rather than normalizing it into authorization. Ordinary relative roots,
including `.`, remain supported. Ancestors are trusted and callers serialized;
this is not protection against concurrent replacement. See the
[corrective boundary design](plans/archive/1259-new-owner-reset/g4-p2-1296-root-boundary.md).

Its `FileSystemEntity.typeSync(..., followLinks: false)` result is never authority
for absence: the pinned SDK returns `notFound` for a lookup that failed and for
a present entry whose type it cannot represent (a block or character device).
An unsearchable recovery root reproduces the first case with ordinary regular
files only - every child reports `notFound` while the root itself still reports
`directory`.

Every required absence is therefore corroborated by one successful
nonrecursive, non-following listing of the trusted root. The fixed target names
are ASCII, so a listing corroborates an absence only when its direct entry names
hold no name equal to the target name after ASCII case folding and no name
outside ASCII at all. An ASCII case-only difference counts as present because a
case-insensitive filesystem resolves it. Any non-ASCII direct entry name leaves
the required absence unresolved, whether or not it looks like the target: a
portable Unicode name equivalence is not established here, and simple
lowercasing misses real filesystem equivalence - macOS resolves
`retained-ſkin-package.zip` to `retained-skin-package.zip` while
`toLowerCase()` still leaves the long s distinct. A failed
enumeration never becomes an empty listing, `slotAbsent` or a success: it raises
`directoryEnumerationFailed`, injected operations that cannot list raise
`directoryObservationUnavailable`, and a target name that is a direct entry
whose type is unresolved raises `slotPresenceUnresolved` for the slot and
`stagingOccupied` for staging. None of those paths reads, renames, deletes or
overwrites the observed entry, and post-publication success still requires a
corroborated staging absence in addition to the exact readback.

Availability tradeoff: because the staging check runs first, an unrelated
non-ASCII entry in the recovery root makes publication and readback reject as
`stagingOccupied` and post-publication verification reject as
`publicationUnverified` until that name is gone. Over-rejecting is deliberate:
the alternative claims an equivalence this code cannot establish. Nothing is
deleted to restore availability;
removing such an entry stays an explicit future recovery decision. Because the
fixed names are ASCII, ASCII-only recovery roots keep the supported genuine
absence, case-variant and identical-retry paths.

Limit: absence stays an agreement of two sources, so a positive type lookup
still refuses on its own. The name rule is conservative, not a proof of what a
filesystem considers equal: it covers ASCII case equivalence and refuses every
name it cannot reason about. The listing side is source inspection, not native
execution on each platform, and the recovery root is assumed to have no
concurrent writer between the type lookup, the listing and the write. The pinned
listing sources (Dart 3.13.7, revision `416e33b0`; `runtime/bin/directory{.cc,
_macos.cc,_linux.cc,_win.cc}` and `file_{macos,linux,win}.cc`, byte-identical at
tag and revision) neither omit nor truncate those names: POSIX
`DirectoryListingEntry::Next` reports block, character, fifo, socket and regular
entries as files; `DT_UNKNOWN` uses non-following `lstat`/`fstatat`, emitting a
file entry for a successful non-directory/non-link observation and failing the
whole listing on lookup failure. An unexpected `d_type` is fatal, not skipped.
Windows classifies the actual `FindFirstFile` entry name and does not follow
reparse points here; the
sync listing propagates an error instead of returning its partial names.

## Opt-in Prepared Retention Envelope

`NewOwnerResetJournalFileStore.prepareRetainedRecovery` and
`readPreparedRetainedRecovery` use a distinct strict v3 `retentionPrepared`
envelope in the fixed journal slot under the supplied owned recovery root.
The ordinary v1/v2 parser and transitions remain unchanged and reject this
format, making existing admission uncertain; no production caller is added.
The envelope carries the unchanged complete v2 selection plus matching package
skin ID/asset key and writer-acquisition-derived length/SHA-256. Envelope reads
are capped at 64 KiB before decoding; package reads use the recorded length,
capped at 32 MiB. No expected digest is guessed from later slot bytes.

Both journal names use the same conservative absence rule described above;
the older ordinary journal writer's absence checks are not substituted for it.
Package publication and exact readback precede envelope publication. Final
success verifies both contents and absence of both staging names. Exact
retries are read-only; stale, conflicting or unreadable evidence is preserved,
not cleaned up, upgraded or repaired. Slot-only interruption leaves no marker
and therefore no startup guard. Only an explicit identical validated acquisition
can complete that preparation. No automatic fallback/reacquisition occurs.

This is synthetic root-only reconstruction and byte-consistency evidence, not
authenticity, execution authority, directory sync, power-loss survival,
cross-version trust or live-reset readiness. See
[Slice 8 design](plans/archive/1259-new-owner-reset/slice-8-journal-bound-snapshot.md).

## Account Auth State (gh#696)

`DecentAccountService` stores `email` + encrypted password (`cryptpw`, returned by `login_test`) in the secure store. Stored credentials mean **linked**, not **authenticated**: `hasLinkedAccount()` is the presence check; `isLoggedIn()` is auth-aware and returns a cached in-memory state, validated against `/support/api/login_test` (memoized while in flight; only definitive results are sticky — an indeterminate network/5xx outcome sets a 30s cooldown (`retryInterval`) so widget rebuilds and status polls cannot hammer `login_test`, and the next check after the cooldown retries). `login_test` accepts `pw` or `cryptpw` and returns `0` (body `"0\n"`, status 200 — always trim before comparing) on rejection, otherwise the cryptpw. A definitive rejection (401 or `"0"`) marks the account not authenticated; 5xx/network errors are indeterminate and leave the cached state untouched. `DecentProxyService` reports upstream 401s via `onAuthFailure` -> `reportAuthenticationFailure()`. Credentials are kept on 401 — a transient backend failure must not destroy the link; the next session re-validates. Auth state carries a generation counter: login success, logout, and reported auth failures bump it, and an in-flight validation only writes its result if its generation is still current, so a stale validation of old credentials cannot clobber a newer successful login (or resurrect auth after a 401). Failed `login()` attempts never touch stored credentials (a bad replacement login cannot erase a working link).

Plugin settings marked `secure` in the manifest are stored through
`CredentialStore` under a plugin-scoped key. Ordinary plugin settings remain in
SharedPreferences. Reads exposed to UI and REST clients return only `{isSet}`
state for secure fields; `PluginLoaderService` joins the two stores only for
`onLoad`. Legacy cleartext values migrate on first read. `--no-account` uses
process-memory secure plugin values because headless Linux cannot access
libsecret.

## Database Schema

Persistence uses Drift (SQLite) via `AppDatabase`. DAOs in `lib/src/daos/`, mappers in `lib/src/mappers/`.

**Key tables:** `shots`, `steams`, `workflows`, `profiles`, `beans`, `bean_batches`, `grinders`, `settings`.

**Schema migration:** The `@Database` annotation's `version` field is the schema version. Migrations run in `onUpgrade` callback. Each version bump needs a corresponding migration step.

**Schema v5 (shot revision metadata):** `shot_records.createdAt`/`updatedAt` were added as nullable TEXT and backfilled from `timestamp` during the 4→5 migration, so pre-v5 rows carry a real DB-level revision instead of NULL. `ShotMapper.fromRow` still falls back to `timestamp` for any row with NULL fields (e.g. rows inserted without stamps). The revision contract (bookkeeping extras do not advance `updatedAt`, PUT cannot write the fields) is documented in `doc/Api.md` under Shots → Modification tracking.

**Schema v6 (enjoyment scale repair):** `annotations.enjoyment` is Decaid's own 0-10 field. 0-10 was the documented design intent, but no deployed writer had followed it: de1app and Visualizer use 0-100, the older importer and back-sync paths stored that external value unconverted, and DYE2 shipped `stars * 20`. Treat 0-10 as the contract this change establishes, not as one existing data already obeyed.

Rows are rewritten when either holds:

- the value exceeds 10, which cannot be a valid Decaid 0-10 rating; or
- the id starts with `de1app-`, `created_at != timestamp`, and `updated_at <= created_at`, meaning schema-v5 revision stamps were created at import time and no content edit followed.

Both `shot_records.enjoyment` and the `enjoyment` key inside `annotations_json` are divided by 10; an annotations blob that cannot be parsed is left unchanged. Native 0-10 rows are not rescaled.

**Known gap:** a raw external 0-100 value at or below 10 is numerically indistinguishable from a Decaid 0-10 value once provenance is lost. Pre-v5 rows have `created_at`/`updated_at` backfilled from `timestamp`, so an overlapping de1app value on those rows cannot be proven untouched; edited de1app rows and old Visualizer back-sync rows have the same ambiguity. These cases are left unchanged rather than guessed at. `PUT /api/v1/shots/<id>` now rejects values outside 0-10, and the Visualizer plugin converts `* 10` out and `/ 10` in with range clamping.

**Client coupling:** every client that renders or writes the field has to agree on 0-10. DYE2 is the one that does, and its fix is decentespresso/dye2#8, which replaces `stars * 20` and `/ 20` with a halving and doubling. Release the two together. Shipping only the Decaid side means a DYE2 star click writes 80 and is rejected with HTTP 400, and a stored 8 renders as zero stars.

**Recovering a pre-release schema 6 database:** an earlier revision of this branch shipped a different schema 6 that divided by 20 onto a 0-5 scale. Drift keys migrations on `user_version` alone, so a database opened by that revision is already stamped 6 and will never re-run the corrected step; its ratings stay at half the intended value. The two cases cannot be told apart afterwards, since both leave `user_version = 6` with in-range numbers, so there is no sound automatic repair. Schema 6 has never appeared in a release, so this only affects developers and testers who ran the branch: delete the development database, or restore it from a backup taken before that build. Do not renumber a migration that has already shipped for exactly this reason.

**Migration lesson from #811 (0.8.5 startup failures):** Drift only writes `PRAGMA user_version` after `beforeOpen`/`onUpgrade` completes, and the upgrade body is NOT automatically transactional. An interrupted multi-step migration can therefore leave a partially upgraded physical schema (e.g. only `created_at` added) while `user_version` stays at the old value; the next open re-enters the same step and the unconditional `ADD COLUMN` fails with `duplicate column name`. Rules for future migrations:

- Wrap the whole `onUpgrade` body in an explicit Drift `transaction()` so any failed step rolls back atomically and the next open retries from a known state.
- Make each step resume-safe/idempotent where it can reconcile a partial physical schema: inspect `PRAGMA table_info(...)` and apply only the missing work instead of blind `ADD COLUMN`/`CREATE TABLE`. `shot_records` v5 columns (`created_at`/`updated_at`, nullable TEXT) are validated against `PRAGMA table_info` metadata (TEXT, notnull=0, pk=0, no default or an explicit NULL literal default) before being reused.
- Test partially-applied states (each column subset present at the old `user_version`, NULL and non-NULL value mixes), not only clean `N -> N+1` fixtures.
- Unknown/incompatible states fail closed and preserve the DB (no drop/recreate/reset/rename fallback); surface them for assisted recovery instead of silently reshaping user data.

## Profile Storage

Content-based hash IDs for deduplication. `ProfileController` manages the profile library:
- Hash computed from profile content (`Profile.fromJson` → `computeHash`).
- Deduplication: two profiles with identical content get the same hash ID.
- `ProfileStorageService` interface with `DriftProfileStorageService` implementation.
- ID-changing updates use `ProfileStorageService.replace`, which inserts the replacement and deletes the original in one Drift transaction. Target-ID collisions throw `ArgumentError` and leave both records unchanged.

### Recorded Shot Profiles Are Not Executable Profiles

A shot's stored `workflowJson.profile` is a historical record, not something the
app brews from, so `ShotMapper.fromRow` reads it with
`Workflow.fromRecordedJson`, which parses the profile via
`Profile.fromRecordedJson` and allows an empty `steps` array and a missing
title. `Workflow.fromJson` and `Profile.fromJson` stay strict and back the
profile library, the profile and workflow REST handlers, the stored current
workflow, and DE1 upload; a step-less profile must never enter the brewable
library, and `PUT /api/v1/workflow` must keep returning 400 for one (issue
#338).

de1app `.shot` files carry the shot, not the profile that produced it, so
`TclShotParser` and the no-profile branch of `ShotV2JsonParser` store a
placeholder profile with `steps: []`. Before the lenient read path existed, the
strict parser refused to read those rows back, and because
`DriftStorageService.getShotsPaginated` mapped rows with a bare `rows.map(...)`,
a single de1app import made `GET /api/v1/shots` return 500 and hid the entire
history rather than one shot (issue #784).

The same leniency has to hold for every path that re-reads a stored shot as
JSON, not just the row mapper. `PUT /api/v1/shots/<id>` merges the patch into
`existingShot.toJson()` and reparses the result; `ShotImporter`
(`lib/src/util/shot_importer.dart`) reads shots from a standalone backup file;
and `ShotExportSection.importJson` (`lib/src/services/webserver/data_export/shot_export_section.dart`)
is the restore side of the app's own `/backup` archive endpoint. All three use
`ShotRecord.fromRecordedJson`. With the strict parser there, an imported
step-less shot read back fine but could not be annotated, re-imported, or
restored from a `/backup` archive. `ShotRecord.fromJson` stays strict for
everything else.

`ShotMapper.fromRows` now skips and logs a row it cannot map, so any future
corruption costs its own shot instead of the whole list. Single-shot reads
(`getShot`, `getLatestShot`) still surface the error, because there the failing
row is the answer.

`ShotExportSection.exportJson` (wired from `pageShotsForExport` in
`lib/main.dart`) pages through `ShotDao.getShotsForExport` and treats a page
shorter than the requested page size as end-of-stream. Because
`ShotMapper.fromRows` drops unmappable rows, a raw page that happened to
contain one would come back short even with more rows waiting, truncating the
backup. `pageShotsForExport` re-queries past a dropped row, using the raw
row's cursor (not the last successfully mapped shot's) to advance, until it
either fills the requested page or the table is genuinely exhausted.

### Legacy Profile Corpus Ingestion

This DE1-specific conversion constraint is documented in
[`device-notes/de1.md`](device-notes/de1.md#protocol-source-of-truth).

## SharedPreferences Keys

**Onboarding presentation progress (#1179).** The first-run wizard keeps a small
versioned JSON record under the `onboardingProgress` key, written by
`SharedPreferencesOnboardingProgressStore`
(`lib/src/onboarding_feature/onboarding_progress.dart`). It holds only
`version`, `currentStepId`, `completed`, `skipped`, `viewed` and `flowCompleted`
step-id lists: no credentials, tokens, consent answers, device identities or OS
grants. It is wizard presentation state, not user configuration. `main()`
attaches the store to `SettingsController` so `resetOnboardingPresentationProgress()`
can clear it for a cold-launch replay, and `SettingsController` never imports the
record into the API, export or plugin surfaces. A record written by another
`version`, or one that fails to parse, is ignored rather than reinterpreted. See
`doc/onboarding.md` for the state model.

Settings persist via `SharedPreferencesSettingsService`. Key prefixes are flat strings. Feature flags use the `FeatureFlag` enum + `SettingsService.featureFlag/setFeatureFlag` + `SettingsController.isFeatureFlagEnabled/setFeatureFlag`.

**Extension management protection (decaid#1191).** The native `Settings >
Security` toggle persists `requireExtensionManagementAuthorization` through
`SettingsService`. `requireExtensionManagementAuthorization()` reads it as
`?? false`, so an absent key means compatibility mode (the shipped default for
a fresh install and for an upgrade from a build that never stored it) and the
presence of an old `extensions:manage` token is never inferred as protected.
`SettingsController.currentRequireExtensionManagementAuthorization()` wraps that
read:

- it is called fresh for every API request through the
  `requireExtensionManagementAuthorization` callback wired in
  `buildWebServerHandler`, and again when the app resumes, so a toggle change
  applies without a restart;
- it fails closed. A throwing `SharedPreferences` read resolves to `true`
  (protected) and logs a warning; that is the opposite default from a missing
  key on purpose, so a storage fault cannot downgrade security;
- reads and the native write share one serialized operation queue, so an
  overlapping refresh cannot publish a stale value and the write persists
  before it publishes.

The key is native-only. `SettingsExportSection` never emits it and import, pull
and two-way sync never read it, so a restored backup or a peer cannot change
the policy; `POST /api/v1/settings` ignores it as an unknown key;
`extensionManagementSettingsKeys`, `host.localApi` and the plugin KV store
exclude it; `GET /api/v1/settings` does not return it.
`lib/src/settings/security_page.dart` is the only writer.

**First feature flag foundation (PR #371):** "Smart Step Advance" — the pattern for all future feature flags. Flag enum, settings service get/set, controller wrapper, UI toggle in Advanced Settings.

App log sharing consent is stored by `AccountConsentStore` under
`appLogUpload`. The `appLogUpload.` SharedPreferences prefix contains only
presentation state, the cursor, and `appLogUpload.enabledAt` (opt-in time in
epoch milliseconds). Sharing turns itself off 7 days after `enabledAt`; opting
out removes it, and a consent stored without it starts the window at the next
check. The cursor stores the last uploaded log
timestamp plus its line ordinal as one JSON value. Keep the timestamp and
ordinal atomic so capped uploads cannot skip later lines with the same timestamp.
Opting out clears the cursor, so a later opt-in starts with only the previous 24
hours instead of uploading the opt-out gap. Disabled startup also removes a
stale cursor left by an interrupted opt-out.

## Workflow Dual Representation

`Workflow.fromJson()` backfills `WorkflowContext` from legacy fields (`grinderData`, `coffeeData`, `doseData`). UI reads from `context`; API clients can write to either. Always keep both in sync when modifying serialization.

## Migration Checklist

- [ ] Bump schema version in `@Database` annotation.
- [ ] Add migration step in `onUpgrade` callback.
- [ ] Test migration from previous schema version.
- [ ] Test fresh install (no migration needed).
- [ ] Verify DAO and mapper support for new fields/tables.
- [ ] Update domain models if schema changes affect the public API.

## Focused Tests

```sh
flutter test test/daos/
flutter test test/database/
flutter test test/services/storage_service_test.dart
```

## Export Paging (issue #555)

Backup export pages collections instead of calling `getAll...()`. Shots and
steams page via keyset cursors ordered by `(julianday(timestamp), id)`, shots
newest first and steams oldest first (`getShotsForExport` /
`getSteamsForExport`); beans and grinders page by `(createdAt, id)`
(`getBeansForExport` / `getGrindersForExport`). Cursor paging is stable under
concurrent inserts/deletes — no duplicates or omissions — which offset paging
cannot guarantee. The page functions are built in `main.dart` from the DAOs
and carried by `BackupDataSources`; the storage service interfaces are
unchanged.

Export stops at the first page shorter than the page size, so a page must
never come back short while later records exist. Shot and steam pages choose
their ids first and read those rows second (so the large
`measurements_json` is never carried through a sort); `_page()` runs both
reads in one Drift transaction, and Drift runs no other statement until it
ends, so a concurrent delete cannot land between them. `getLatestShot` /
`getLatestSteam` pick the newest id in a subquery of the same statement.
`test/database/export_page_atomicity_test.dart` covers this.

## Shot and Steam Timestamp Order

Timestamps are stored as TEXT (`store_date_time_values_as_text`): UTC values
end in `Z`, local ones carry their offset (`+02:00`), and one table can hold
both. TEXT order is not time order, so every shot and steam ordering uses
`julianday(timestamp)` and then `id`. Two consequences:

- `julianday()` resolves to the millisecond. Moments in the same millisecond
  are ordered by `id`.
- `julianday(timestamp)` cannot use `idx_shot_records_timestamp` /
  `idx_steam_records_timestamp`, so these sorts scan the table's ids. That is
  cheap at current history sizes; measure on a large history before adding an
  expression index or changing the schema.

## Plugin Settings Schema Reconciliation (issue #655 follow-up)

Persisted plugin settings are values of the **current manifest schema**, not
an independent schema-less document. Every read path (Flutter settings UI,
REST GET, plugin load/reload, future frontends) routes through
`PluginLoaderService._storedSettings()`, which reconciles persisted ordinary
and secure settings against the current `PluginManifest`:

- Key no longer declared by the manifest -> dropped (a manifest with
  `settings: {}` therefore drops every previously persisted value).
- Enum value no longer in `values` -> reset to the manifest `default` when
  that default is itself a declared value, otherwise dropped.
- Value incompatible with the declared type (`string`/`number`/`boolean`) ->
  reset to the manifest `default` when the default matches the type,
  otherwise dropped.
- Cleaned state is written back to storage (`plugin.settings.<id>` and the
  secure store) so stale values do not return.
- Settings whose schema has no usable `type` are left untouched (cannot be
  judged).
- **Secure values are not opaque**: the same enum/type reconciliation applies
  to values in secure storage. Reconciliation always happens in secure
  storage only — a value that no longer fits the schema is reset or dropped
  and is never written to ordinary storage.
- Keys that are `secure: true` in the current manifest are migrated out of
  ordinary storage by the legacy migration path. A value whose secure flag
  was removed is never copied back into plaintext and simply reverts to
  unset.

**`_validateSettings()` is unchanged**: caller-supplied keys are still
validated strictly against the current manifest, including the existing
empty-schema early return (a caller may still write to a plugin whose
manifest declares no settings, but the next read reconciles those values
away). Reconciliation only ever touches host-owned persisted state, never
caller payloads.

**Failed installs/updates are transactional**: `installPluginPackage()` and
`updatePluginSource()` snapshot raw persisted settings (ordinary + secure)
before mutating, and `_restorePersistedSettings()` restores them verbatim on
rollback, before the previous version is reloaded. A failed update leaves
both the previous plugin version and its settings exactly as they were
before the attempt.

Renames are not inferred: `OldName -> NewName` behaves as removed + added.

## Keeping Notes Fresh

Add migration gotchas, storage ownership changes, and data integrity rules. Prune when schema versions are retired.
