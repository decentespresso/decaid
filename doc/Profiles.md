# REA Profiles API

## Overview

Decent espresso machines support loading dynamic profiles with either pressure or flow-based steps. The JSON profile format is based on [Jeff Kletsky's v2 specification](https://pyde1.readthedocs.io/en/latest/profile_json.html).

REA supports loading profiles to the espresso machine either directly through the `/machine/profile` endpoint or by updating the `/workflow` endpoint (recommended for updating the complete brewing setup).

The REA Profile data object definition lives in `lib/src/models/data/profile.dart`.

## Workflow Numeric Settings

Workflow `SteamSettings`, `HotWaterData`, and `RinseData` numeric fields keep
finite values as supplied. Editor and skin control ranges are recommendations,
not REST or hardware validity constraints. In particular, the hot-water flow
control offers 1–10 ml/s, including the model default of 10 ml/s, and Decaid
does not rewrite a preserved workflow value outside that range. The REST schemas do
not declare guessed numeric bounds. The full evidence inventory, including
unsigned-byte wire capacities and conditional steam semantics, is in
[workflow-numeric-limits.md](workflow-numeric-limits.md).

## Workflow Final Targets

`WorkflowContext.targetYield` is beverage output weight in grams and drives scale-based stop-at-weight. `WorkflowContext.targetWaterVolume` is DE1-integrated machine water volume in milliliters and overrides `Profile.targetVolume` only for the existing volumetric fallback when no usable scale stop is available. A null workflow water target inherits the profile target; `0` disables volumetric stopping for that workflow. These quantities are never converted or used as fallbacks for each other.

Step transitions can be owned by either the DE1 firmware or the app. Firmware
owns pressure/flow `exit` conditions because they are encoded into the profile
sent to the machine. The app owns per-step `weight` exits because only the
tablet sees the external scale.

If a step defines both `weight` and `exit`, either condition can trigger the
transition. To avoid a race where the tablet's `skipStep` command arrives after
firmware already advanced the frame (accidentally skipping the *next* step),
the app checks proximity to the firmware exit threshold before acting:

- **Far from threshold** — the app sends `skipStep` immediately (no race risk).
- **Near threshold** — the app defers for up to 3 snapshot frames, checking
  whether the sensor is trending toward the firmware exit. If firmware advances
  the frame during this window, the app does nothing. If the deferral cap is
  reached, the app fires `skipStep` regardless.
- **Exit value ≤ 0** — treated as weight-only (no meaningful firmware exit).

## Key Capabilities

- List, create, update, and delete profiles via REST API
- Import and export the entire profile library
- Content-based hash IDs for automatic deduplication across devices
- Version tracking through parent-child relationships
- Default profile protection (bundled profiles cannot be permanently deleted)
- Pluggable storage backend (currently Drift/SQLite, swappable behind the `ProfileStorageService` interface)

## Architecture

The implementation follows REA's standard layered architecture with clear separation of concerns:

```
┌─────────────────────────────────────┐
│      REST API (ProfileHandler)      │  ← 11 endpoints
├─────────────────────────────────────┤
│   Business Logic (ProfileController)│  ← Validation, versioning, defaults
├─────────────────────────────────────┤
│  Storage Interface                  │  ← Abstract interface
│  (ProfileStorageService)            │
├─────────────────────────────────────┤
│  Storage Implementation             │  ← Drift/SQLite implementation
│  (DriftProfileStorageService)       │
└─────────────────────────────────────┘
```

#### Key Components

**ProfileRecord** (`lib/src/models/data/profile_record.dart`)
- Envelope around `Profile` with metadata
- Fields: `id` (profile hash), `profile`, `metadataHash`, `compoundHash`, `parentId`, `visibility`, `isDefault`, `createdAt`, `updatedAt`, `metadata`
- Uses content-based hashing for ID (see "Content-Based Hash IDs" section below)
- Immutable with `copyWith` support
- Full JSON serialization
- Hash recalculation on profile changes

**Visibility States**
- `visible`: Normal state, shown in UI
- `hidden`: Hidden from UI but not deleted (default profiles can only be hidden, not deleted)
- `deleted`: Soft delete state (user profiles only, can be purged later)

**ProfileStorageService** (`lib/src/services/storage/profile_storage_service.dart`)
- Abstract interface defining all storage operations
- Allows swapping implementations (Drift/SQLite, or others)
- Methods: `store`, `get`, `getAll`, `update`, `replace`, `delete`, `getByParentId`, `storeAll`, `count`
- `replace` atomically stores an ID-changing replacement and removes the old record; an existing target ID rejects the update without changing either record

**DriftProfileStorageService** (`lib/src/services/storage/drift_profile_storage.dart`)
- Active implementation, backed by the shared Drift `AppDatabase` (SQLite)
- Delegates to `ProfileDao` (`lib/src/services/database/daos/profile_dao.dart`) over the `ProfileRecords` table (`lib/src/services/database/tables/profile_tables.dart`)
- Row shape via `ProfileMapper` (`lib/src/services/database/mappers/profile_mapper.dart`): `id`/`metadataHash`/`compoundHash`/`parentId`/`visibility`/`isDefault`/`createdAt`/`updatedAt` as columns, full profile stored in the `profileJson` column
- Supports visibility filtering and batch import/export

**ProfileController** (`lib/src/controllers/profile_controller.dart`)
- Business logic and validation layer
- Auto-loads default profiles from `assets/defaultProfiles/` on every startup (idempotent: seeds new ones, skips existing by content hash). Seeding **preserves the stored visibility** of an existing default, so a default the user hid stays hidden across restarts (re-show it with `POST /api/v1/profiles/restore/{filename}`)
- **Bundled provenance**: a default profile JSON may carry `"parent_id": "profile:…"` (the immutable content-hash id of the parent bundled profile); seeding then sets that record's `parentId` to the fixed id (after validating the parent exists, idempotent). `best_practice_v3.json` links back to `best_practice.json`'s exact content version, and both appear in the v3 lineage. A fixed id (not a filename) keeps lineage stable even if the parent file's content changes in a future release
- **Curation upkeep** (so edits to bundled defaults reach existing installs): refreshes a default's presentation fields (title/author/notes) when the bundled `metadataHash` changes but content is unchanged; and `_retireStaleDefaults` hides any default whose `metadata.filename` left the manifest, or whose stored id no longer matches the current bundled version (content changed). Retired defaults are hidden, never deleted
- Enforces default profile protection (cannot be deleted, only hidden; cannot modify execution fields)
- Validates parent profile existence before creating children
- **Automatic deduplication**: Identical profiles share the same hash-based ID
- **Smart updates**: When execution fields change, the new hash record replaces the old record in one Drift transaction. A target-ID collision rejects the update and preserves both existing records
- Profile lineage tracking via `getLineage()`
- Import/export with detailed results (imported/skipped/failed counts)
- Exposes `profileCount` stream for UI updates

**ProfileHandler** (`lib/src/services/webserver/profile_handler.dart`)
- REST API endpoints with comprehensive error handling
- Request validation and proper HTTP status codes
- Logging for all operations

### Content-Based Hash IDs

REA uses **content-based hashing** for profile identification instead of random UUIDs or custom IDs. This provides:
- **Automatic deduplication**: Identical profiles have identical IDs across all installations
- **Cloud sync support**: Same profile content = same ID everywhere
- **Conflict-free merging**: No manual conflict resolution needed
- **Provable identity**: ID proves the profile content hasn't changed

#### Parsing Strictness

`Profile.fromJson` requires a non-empty `title`, a non-empty `steps` array,
`tank_temperature`, and `target_volume_count_start`. It backs the profile
library, `POST`/`PUT /api/v1/profiles`, and DE1 profile upload, so a profile that
cannot be brewed is rejected at the boundary.

`Profile.fromRecordedJson` relaxes those requirements and is reached only
through `Workflow.fromRecordedJson`, which `ShotMapper.fromRow` and
`ShotRecord.fromRecordedJson` use to read the profile embedded in a stored
shot's workflow. A shot's profile is a
record of what happened. Missing or empty titles read back as `Unknown profile`;
missing numeric fields read back as `0`. Never use it to load a profile the user
can brew from.

#### Hash Types

Profiles use three SHA-256 hashes:

**1. Profile Hash (Primary ID)**
- Calculated from execution-relevant fields:
  - `beverage_type`, `steps`, `tank_temperature`, `target_weight`, `target_volume`, `target_volume_count_start`, `version`
- Format: `profile:<first_20_chars_of_hash>`
- Example: `profile:a3f2c8b4d1e6f9a21c7d`
- Used as the profile record's unique ID

**2. Metadata Hash**
- Calculated from presentation fields:
  - `title`, `author`, `notes`
- Full 64-character SHA-256 hash
- Detects cosmetic changes (title translations, author attribution, etc.)

**3. Compound Hash**
- Hash of (profile_hash + metadata_hash)
- Detects ANY changes to the profile
- Useful for sync conflict detection

#### Where profile hashes surface

The workflow exposes the profile hash (the primary ID), not the metadata or
compound hash. Current workflow JSON carries it as a top-level `profileHash`,
derived on every response from the `profile` embedded in that same object: `GET` and
`PUT /api/v1/workflow`, the `/ws/v1/app/events` `workflow` payload and the
plugin `workflowUpdated` event all carry the same value. It is read-only and
never stored as authority — the host ignores any `profileHash` supplied by a
client and recomputes it — and it is not a workflow ID, a metadata hash, a
compound hash or a lookup of a stored record, so unsaved and edited workflows
are covered too. Presentation edits keep it and execution edits change it; see
[Api.md](Api.md#workflow-profile-hash).

#### How It Works

```dart
// Two profiles with same execution but different metadata
Profile profile1 = Profile(
  title: "Espresso",
  author: "Alice",
  steps: [...],
  tankTemperature: 93.0,
  ...
);

Profile profile2 = Profile(
  title: "Espresso Classico",  // Different title
  author: "Bob",                // Different author
  steps: [...],                 // Same execution
  tankTemperature: 93.0,        // Same settings
  ...
);

// Both get the SAME profile hash (ID)
record1.id == record2.id  // true! 

// But different metadata hashes
record1.metadataHash != record2.metadataHash  // true

// And different compound hashes
record1.compoundHash != record2.compoundHash  // true
```

This enables REA to:
- Identify functionally identical profiles regardless of name/author
- Detect cosmetic changes without creating duplicate entries
- Merge profile libraries from multiple sources automatically

#### Default Profiles

Default profiles are bundled in `assets/defaultProfiles/`:
- `manifest.json`: Simple list of filenames
- Individual `.json` files for each profile
- Loaded automatically on first startup
- IDs calculated from content (same calculation everywhere)
- Marked with `isDefault: true`
- Cannot be permanently deleted (only hidden)
- Can be restored via `/api/v1/profiles/restore/{filename}` endpoint

Manifest structure:
```json
{
  "version": "1.0.0",
  "description": "Default espresso profiles bundled with Decaid",
  "profiles": [
    "best_practice.json",
    "cremina.json",
    "manual_flow.json"
  ]
}
```

#### Migration from Old Installations

**Clean slate approach**: Existing installations with UUID-based profiles should either:
1. **Reinstall** - Fresh install with hash-based IDs
2. **Database reset** - Clear profiles (shot history preserved separately)

No automatic migration is provided since hash-based IDs fundamentally change the identity model.

### Profile Versioning

Profiles support version tracking through parent-child relationships:

```
Original Profile (id: A, parentId: null)
  ├── Modified v1 (id: B, parentId: A)
  └── Modified v2 (id: C, parentId: A)
        └── Modified v2.1 (id: D, parentId: C)
```

Use the `/api/v1/profiles/{id}/lineage` endpoint to retrieve the full version tree (all parents and children).

### API Endpoints

All endpoints return JSON and use appropriate HTTP status codes.

#### List Profiles
```http
GET /api/v1/profiles
```

Query parameters:
- `visibility`: Filter by visibility state (`visible`, `hidden`, `deleted`)
- `includeHidden`: Include hidden profiles (boolean)
- `parentId`: Filter by parent ID (for version tracking)

Response: Array of `ProfileRecord` objects

#### Get Single Profile
```http
GET /api/v1/profiles/{id}
```

Response: Single `ProfileRecord` object or 404 if not found

#### Create Profile
```http
POST /api/v1/profiles
Content-Type: application/json

{
  "profile": { /* Profile object */ },
  "parentId": "optional-parent-uuid",
  "metadata": { /* optional metadata */ }
}
```

Response: Created `ProfileRecord` (201) or validation error (400)

#### Update Profile
```http
PUT /api/v1/profiles/{id}
Content-Type: application/json

{
  "profile": { /* Updated Profile object */ },
  "metadata": { /* optional metadata */ }
}
```

Omitted fields are preserved. Set `metadata` to `null` to clear stored metadata, or pass an object to replace it. The `profile` field is non-nullable; explicit `null` returns 400.

Cannot modify the `profile` field of default profiles (only metadata). If execution changes produce a new ID, replacement is atomic. If that ID already exists, the update is rejected and both profiles remain unchanged.

Response: Updated `ProfileRecord` (200) or error (400/404)

#### Delete Profile
```http
DELETE /api/v1/profiles/{id}
```

Behavior:
- Default profiles: Changes visibility to `hidden`
- User profiles: Changes visibility to `deleted` (soft delete)

Response: Success message with profile ID (200) or error (404)

#### Change Visibility
```http
PUT /api/v1/profiles/{id}/visibility
Content-Type: application/json

{
  "visibility": "visible" | "hidden" | "deleted"
}
```

Note: Cannot set default profiles to `deleted` state.

Response: Updated `ProfileRecord` (200) or error (400/404)

#### Get Profile Lineage
```http
GET /api/v1/profiles/{id}/lineage
```

Returns the full version history/tree (all parents and children).

Response: Array of `ProfileRecord` objects in lineage order

#### Permanently Delete Profile
```http
DELETE /api/v1/profiles/{id}/purge
```

**Warning**: Permanently removes profile from storage. Cannot purge default profiles.

Response: Success message (200) or error (400/404)

#### Import Profiles
```http
POST /api/v1/profiles/import
Content-Type: application/json

[
  { /* ProfileRecord */ },
  { /* ProfileRecord */ },
  ...
]
```

Batch import from backup. Skips profiles that already exist.

Response:
```json
{
  "imported": 10,
  "skipped": 2,
  "failed": 0,
  "errors": []
}
```

#### Export Profiles
```http
GET /api/v1/profiles/export?includeHidden=false&includeDeleted=false
```

Query parameters:
- `includeHidden`: Include hidden profiles (boolean, default: false)
- `includeDeleted`: Include deleted profiles (boolean, default: false)

Response: JSON array of all `ProfileRecord` objects

#### Restore Default Profile
```http
POST /api/v1/profiles/restore/{filename}
```

Restores a bundled default profile from assets by filename (e.g., `Default1.json`). Use `GET /api/v1/profiles/defaults` (below) to discover valid filenames.

Response: Restored `ProfileRecord` (200) or error (404)

#### List Bundled Defaults
```http
GET /api/v1/profiles/defaults
```

Lists every entry from the bundled defaults manifest with its metadata. Each element:

```json
{
  "filename": "Default1.json",
  "title": "Default 1",
  "author": "Decent",
  "notes": "...",
  "beverageType": "espresso"
}
```

Use the `filename` from any entry as the `{filename}` path parameter for `POST /api/v1/profiles/restore/{filename}`.

Returns an empty array if the manifest is missing or unreadable. Per-file parse failures are skipped server-side and logged.

Response: `200` with array of descriptors.

### Usage Examples

**Create a new profile:**
```bash
curl -X POST http://localhost:8080/api/v1/profiles \
  -H "Content-Type: application/json" \
  -d '{
    "profile": {
      "version": "2",
      "title": "My Custom Profile",
      "author": "Jane Doe",
      "beverage_type": "espresso",
      "steps": [...],
      "tank_temperature": 93
    }
  }'
```

**Create a modified version (child profile):**
```bash
curl -X POST http://localhost:8080/api/v1/profiles \
  -H "Content-Type: application/json" \
  -d '{
    "profile": {...},
    "parentId": "profile:a3f2c8b4d1e6f9a2"
  }'
```

**Hide a default profile:**
```bash
curl -X DELETE http://localhost:8080/api/v1/profiles/{id}
```

**Restore a hidden default profile:**
```bash
curl -X PUT http://localhost:8080/api/v1/profiles/{id}/visibility \
  -H "Content-Type: application/json" \
  -d '{"visibility": "visible"}'
```

**Export all profiles for backup:**
```bash
curl http://localhost:8080/api/v1/profiles/export > profiles_backup.json
```

**Import profiles from backup:**
```bash
curl -X POST http://localhost:8080/api/v1/profiles/import \
  -H "Content-Type: application/json" \
  -d @profiles_backup.json
```

**Discover and restore a bundled default:**
```bash
# 1. Discover available defaults
curl http://localhost:8080/api/v1/profiles/defaults | jq '.[].title'

# 2. Restore one by filename
filename=$(curl -s http://localhost:8080/api/v1/profiles/defaults | jq -r '.[0].filename')
curl -X POST "http://localhost:8080/api/v1/profiles/restore/${filename}"
```

### Testing

Unit tests are located in `test/profile_test.dart` with 21 comprehensive tests covering:

**Hash Mechanism Tests:**
- Consistent hash calculation from execution fields
- Different execution fields produce different hashes
- Metadata hash calculation and consistency
- All three hashes calculated together
- Hash stability across serialization

**ProfileRecord Tests:**
- Hash-based ID generation
- Identical profiles produce identical IDs (deduplication)
- Same execution + different metadata = same profile ID
- JSON serialization/deserialization with hashes
- Hash recalculation in copyWith()

**Storage Tests:**
- Store and retrieve by hash ID
- Automatic deduplication with hash-based IDs
- Visibility filtering

**Versioning Tests:**
- Version tree creation with parent ID references
- Profile lineage tracking

**Default Profile Protection:**
- isDefault flag persistence
- Soft delete vs hide behavior

**Hash Update Mechanics:**
- Metadata-only updates keep same profile ID
- Execution field updates change profile ID
- Combined updates change all hashes
- Cross-user/device deduplication
- Serialization stability
- Beverage type changes update profile hash

Run tests with:
```bash
flutter test test/profile_test.dart
```

### Storage Details

**Why Hive?**
- Already integrated in REA
- Native Dart/Flutter support
- Excellent for document-oriented JSON storage
- Fast key-value operations
- No SQL migration complexity
- Cross-platform support (all required platforms except web)

**Performance Characteristics:**
- Hive is fast for < 10,000 records
- Profile libraries unlikely to exceed 1,000 profiles
- No in-memory caching needed initially
- Filtering by visibility is efficient enough
- Batch operations optimize import/export

**Future Considerations:**
If storage needs change (e.g., complex queries, relationships), the abstract `ProfileStorageService` interface allows easy migration to SQLite or other systems without changing controller or API code.

### Integration with Workflow API

To use a profile with the DE1 machine, either:

1. **Direct upload to machine:**
```bash
curl -X POST http://localhost:8080/api/v1/machine/profile \
  -H "Content-Type: application/json" \
  -d '{...profile...}'
```

2. **Via Workflow API (recommended):**
```bash
# Get the profile
PROFILE=$(curl http://localhost:8080/api/v1/profiles/{id})

# Update workflow with the profile
curl -X PUT http://localhost:8080/api/v1/workflow \
  -H "Content-Type: application/json" \
  -d "{\"profile\": $(echo $PROFILE | jq '.profile')}"
```

The Workflow API approach updates the workflow's `profile` and leaves the rest of the context alone. A profile-only PUT does not populate or update `grinderRpm` or `context.extras`, and any values already recorded there are retained. When a client does send them, `grinderRpm` is an optional non-negative integer and grinder preparation values live in namespaced `context.extras`; both are recorded workflow configuration, not connected-grinder telemetry.

### Error Handling

All endpoints follow consistent error handling:

**400 Bad Request:**
- Invalid visibility value
- Missing required fields
- Invalid parent ID
- Attempting to delete/modify default profile incorrectly

**404 Not Found:**
- Profile ID doesn't exist
- Default profile filename not found

**500 Internal Server Error:**
- Storage failures
- Unexpected exceptions
- Includes error message and stack trace in logs

Example error response:
```json
{
  "error": "Profile not found",
  "id": "profile-uuid"
}
```

### Simulated shot execution (MockDe1 / MockBengle)

See [`device-notes/simulators.md`](device-notes/simulators.md#simulated-shot-execution).

### Profile Wire Format

Profile uploads encode flow and pressure values at a machine-specific resolution.
The app selects the format based on the connected device implementation.

| Field | DE1 (v1) | Bengle (v2) |
|-------|----------|-------------|
| Header version | 1 | 2 |
| Flow/pressure scale | 1/16 | 1/10 (U8D1) |
| Header max flow byte | 12 × 16 = 192 (`0xC0`) | 12 × 10 = 120 (`0x78`) |

Affected fields: header minimum pressure, header maximum flow, frame target,
frame trigger, extension limiter value, extension limiter range. All other
fields (temperature, duration, volume, flags, tail) are identical across
formats.

#### Default flow limit on pressure steps

A pressure-controlled step whose limiter is missing, `null`, or has a value of
`0` is uploaded with a requested wire flow limiter of **8.0 mL/s** and a
limiter range of **1.0 mL/s**. This applies to both DE1 and Bengle and to every
upload path — workflow synchronization, reconnect and profile re-upload, and
`POST /api/v1/machine/profile`. Bundled profiles were written against the DE1's
natural pump ceiling; the default changes only the limiter the machine is
asked to honour. It is not a global flow cap, and the resulting hydraulic
behaviour (flow, pressure, shot time) has not been verified.

- An authored positive limiter range is preserved — the shared Adaptive v2
  profile keeps its `0.6` mL/s range. A missing, zero, negative, non-finite or
  protocol-unrepresentable range becomes `1.0 mL/s`.
- An explicit nonzero limiter value and range are sent unchanged, including an
  explicit range of `0`. To request a different flow limit, author an explicit
  limiter within the machine's supported limits (for example `20.0` mL/s on
  Bengle). Explicit malformed limiters keep their existing encoding behaviour.
- Flow-controlled steps are never defaulted: a flow step with no limiter stays
  unlimited, and a flow step with a `0` limiter still sends no limiter frame.
- Beverage type does not exempt a user-selectable profile: cleaning,
  calibration, manual, pourover and test profiles are defaulted like espresso
  profiles.
- Authored and stored profiles are not modified. Profile JSON from
  `GET /api/v1/profiles/{id}`, stored workflow records and profile content
  hashes keep showing the unset limiter; only the generated extension frames
  carry the default.

Internally generated maintenance profiles (`onestep_cold`, used by the cold
maintenance workaround) are uploaded through a private maintenance path that is
exempt and keeps its pre-existing wire frames. The exemption follows that
internal upload path, not a profile title or beverage type: a user profile
named `onestep_cold` is defaulted.

#### Pump shaping slots on Bengle

A non-null in-memory `PumpShaping` is written as four extra slot frames after
every step and limiter extension frame and before the tail frame. Slots use
frame indices 21-24, so a shaped upload to a capable Bengle requires 1 to 20
steps; shaped uploads outside that range abort before the header.

Before the header frame, a shaped Bengle upload probes CurveShaper v2 support.
If the machine does not advertise support (older firmware replies with zeros),
the profile uploads unchanged without slot frames and the omission is logged.
If the probe fails or returns a malformed response, the upload aborts before
the header so no speculative slots are sent.

An ordinary profile upload with a valid header clears all pump shaping slots;
clearing a shape means uploading a profile with no `PumpShaping`. `PumpShaping`
is strictly in-memory and is not part of profile JSON, the REST or WebSocket
API, or stored profile records.

### Profile Synchronization with Hardware

#### Ownership

`WorkflowDeviceSync` owns profile uploads caused by workflow changes and
machine connect/reconnect. `De1Controller` no longer uploads the profile
as part of startup defaults — `POST /api/v1/machine/profile` remains a
direct machine operation outside workflow synchronization.

#### Two Cache Layers

| Cache | Location | Cleared on | Effect |
|-------|----------|------------|--------|
| `_lastPushedProfile` | `WorkflowDeviceSync` | Disconnect, upload failure | Prevents redundant uploads within one connection |
| `_currentProfile` | `UnifiedDe1` | Every `onConnect()`, every upload start | Prevents redundant uploads within one device session |

Both must be cleared on connection edges. The sync cache is cleared when
the machine disconnects; the device cache is cleared in `onConnect()`
before the `_info` guard so every connection edge forces a complete
physical upload.

#### Retry and Failure Behavior

- Failed workflow profile uploads retry with capped backoff (3s, 10s, 30s).
- Intermediate workflow changes coalesce — only the latest profile is
  pushed when the current upload finishes.
- `profileUploadFailed` is surfaced on `ConnectionManager.status` while
  retries are active. It persists across phase transitions and is cleared
  when a retry lands, the machine disconnects, or the sync is disposed.
- See `doc/plans/archive/profile-upload-recovery/design.md` for the full
  design rationale.

### de1app Legacy `.shot` History Import

de1app dual-writes every finished shot to both `history/*.shot` (legacy) and
`history_v2/*.json` (`save_this_espresso_to_history`). Basenames only pair
candidate files; **shot id (`de1app-<clock>`) is the sole merge key**, and two
records are merged only once both parse to the same id:

- v2 only, or legacy only: that file is the source.
- Both, same id: the v2 shot supplies the profile and measurements, and the
  legacy shot fills only the metadata fields the v2 shot leaves empty (`null`,
  empty string, or `0` for dose, yield, tds, ey and enjoyment, which de1app
  writes as `0` when unset). A value the v2 shot already has is never replaced.
- Both, different ids (a renamed or hand-copied file): two separate shots, no
  metadata crosses between them.
- Both, with the v2 file unreadable: the legacy shot is used whole.
- Two files of the same format for one shot id (a renamed copy, say): merged
  the same way and stored once.

Discovery order never decides the outcome: `Directory.list()` makes no ordering
promise, so candidates are sorted by basename before parsing. For a conflict
between two same-format records of one id, the lexicographically first basename
wins each field it has, and the other only fills that record's gaps.

Modification times are deliberately not consulted. `SafFolderCopier` stages the
import through `safStream.copyToLocalFile`, which stamps every destination with
the copy time, so the mtime of a staged file says nothing about which of the two
is fresher.

A legacy `.shot` carries the complete v2 profile as JSON under its top-level
`profile` key. `TclShotParser` locates that block with a JSON-string-aware brace
scan, decodes it directly, and **cuts it out of the text before the generic
`TclParser` pass runs**, so the JSON is read once and its braces can never be
counted as Tcl structure. That matters for a record whose `profile` block
precedes `settings`: a brace inside a JSON string value is unbalanced as Tcl and
would otherwise swallow the `settings` block whole. The parser falls back to a
step-less profile titled from `settings profile_title` when the JSON is absent
or unparseable.
Braces, escaped quotes and escaped backslashes inside JSON string values do not
disturb the scan. `TclParser`'s own brace counting follows the Tcl rule that a
backslash-escaped brace does not nest, which matters because de1app writes each
settings value through `[list $v]`.

Only `espresso_elapsed` and the machine series bound the measurement count; the
scale series never do. The canonical writer emits `espresso_weight` and
`espresso_flow_weight` inside `catch` blocks, so a shot recorded without a scale
has neither, and a scale that connected late or dropped out mid-shot leaves them
shorter than the machine trace. Either way every machine sample survives, and
`ShotSnapshot.scale` is null for the samples the scale does not cover. The v2
parser treats `totals.weight` and `flow.by_weight` the same way.

`profileFrame` comes from the recorded `espresso_state_change` series (v2:
`state_change`), which de1app flips in sign at every frame change the machine
reports, so conditional early exits land on the right frame. The choice is made
once per shot: the recorded series is used only when it covers every sample,
otherwise cumulative step durations are used for the whole shot. The two are
never mixed within one shot, which would let the frame number jump backwards
mid-record. The duration fallback assumes each step runs to its configured
maximum and is wrong for any profile that exits early on pressure, flow or
weight.

A sign flip records only that the machine's frame number changed, not its new
value, so a profile step the machine skips outright (a step-skip, or an exit
condition that jumps more than one frame) counts as a single advance and every
later `profileFrame` is that much low. Nothing in either file format records the
absolute frame number per sample, so that undercount cannot be recovered here.

For a shot present in both formats, the legacy sibling is parsed in
`metadataOnly` mode: sample lines are skipped, no snapshots are built, and the
embedded profile is not scanned, because the merge takes neither from legacy.
That is the parse that runs for most paired shots, and it costs about 1/16th of
a full legacy parse (`test/import/de1app_parse_benchmark_test.dart` prints both).
A full legacy parse only happens when there is no v2 sibling, when the v2 file
is unreadable, or when the ids turn out to differ.

See `doc/plans/archive/de1app-shot-merge-v1-v2/design.md` for the full
root-cause writeup.

### de1app Legacy `.tcl` Profile Import

de1app dual-writes every profile save to both `profiles/*.tcl` (legacy) and
`profiles_v2/*.json`. The de1app import (`De1appImporter`,
`lib/src/import/de1app_importer.dart`) prefers the v2 file for a given
basename and falls back to `TclProfileParser`
(`lib/src/import/parsers/tcl_profile_parser.dart`) only for profiles that
predate a user's dual-write era and exist solely as legacy `.tcl`. See
`doc/plans/archive/de1app-history-profile-merge/design.md` for the full
root-cause writeup.

**Supported profile type:** only `settings_profile_type settings_2c`
("advanced", frame-based) profiles import. de1app's own `fix_profile_type`
normalization is applied first, so these are also accepted as aliases of
`settings_2c`:

| Legacy/pre-alias value | Normalizes to |
|---|---|
| `settings_profile_advanced` | `settings_2c` |
| `settings_2c2` | `settings_2c` |

**Rejected profile types** (`UnsupportedProfileTypeException`): `settings_2a`
(basic pressure) and `settings_2b` (basic flow), including their pre-alias
names `settings_2`/`settings_profile_pressure` (→ `settings_2a`) and
`settings_profile_flow` (→ `settings_2b`), plus any value that isn't one of
the above. de1app's stored `advanced_shot` for basic pressure/flow profiles
is a snapshot of whatever the pressure/flow UI last generated, not an
authoritative source; decaid does not reimplement that generator. This
mirrors `tools/ingest_profiles.py`'s existing `settings_2a`/`settings_2b`
rejection (see `doc/AI_STORAGE_NOTES.md`'s "Legacy Profile Corpus Ingestion"
section).

**Beverage type mapping:** de1app's `tea`, `filter`, and `tea_portafilter`
map to `pourover`; `descale` maps to `cleaning` (matching
`tools/ingest_profiles.py`'s `BEVERAGE_TYPE_MAP`). Any other value that
isn't already a valid `BeverageType` name is rejected
(`UnsupportedBeverageTypeException`) rather than silently defaulting to
`espresso`.

**Malformed `advanced_shot` frames** (too few tokens, or an odd trailing key
with no value) reject the whole profile (`MalformedProfileFrameException`)
rather than silently importing a shorter or truncated recipe. All three
exceptions surface as a per-file `ImportError` from `De1appImporter.import`,
so one bad profile doesn't abort the rest of the import.

### Future Enhancements

- **Cloud Sync**:

  Hash-based IDs make conflict-free cloud sync straightforward
  - Same content = same ID everywhere (no merge conflicts)
  - Sync compound hashes to detect any changes
  - Implement three-way merge using parent IDs
- **Change Tracking**: Detailed diff between profile versions
  - Use metadata hash to detect cosmetic-only changes
  - Show execution vs presentation changes separately
- **Tags/Categories**: Organize profiles by category, beverage type, etc.
- **Search**: Full-text search in profile metadata and content
- **Sharing**: Share profiles with other users (export as shareable link)
  - Hash ID proves authenticity (content hasn't been tampered)
- **Auto-cleanup**: Configurable purge of old deleted profiles (e.g., 30 days)
- **Profile Templates**: Pre-configured templates for common brewing styles
- **Smart Import**: When importing, use compound hash to detect duplicates with different IDs from old UUID-based exports
