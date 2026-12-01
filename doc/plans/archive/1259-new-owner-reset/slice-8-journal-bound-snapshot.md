# Slice 8 proposal — journal-bound retained package

Status: supervisor approved this bounded opt-in internal scope before implementation. This is not adoption of v3 for future live reset/upgrade handling. L3 persisted recovery evidence, synthetic fixtures only.

## Smallest useful capability

Slice 7 persists exact validated bytes but a fresh reader needs an independently carried handle. Extend the existing file-store owner with opt-in preparation/readback methods that persist the writer-derived handle beside the recorded v2 retained selection in the existing journal file. A new reader receives only the owned recovery root and derives expectations solely from that recorded evidence. No production caller, reset executor or startup change.

## Proposed distinct prepared envelope

Recommend a distinct strict schema v3 **prepared envelope**, not a reinterpretation of v1/v2 reset records. Exact proposed JSON keys: `schemaVersion: 3`, `state: "retentionPrepared"`, `retained: <unchanged complete v2 payload>`, `package: {skinId, bundledAssetKey, byteLength, sha256Hex}`. Every key is required; unknown keys/types, unsupported versions, non-complete retained payloads, invalid bounded length/lowercase digest, and package/selection skinId or packageId mismatch reject. No stage, session, path, secret or execution authority. v1/v2 serialization/transitions remain byte-shape compatible; no upgrade/backfill. The existing generic reader deliberately treats v3 as unreadable, as do older readers; existing admission therefore yields uncertain and existing mutation refuses it. A separate opt-in prepared-envelope reader handles v3. This avoids adding a startup state or claiming reset progress. v3 is internal byte-consistency evidence, not authenticity, authority or cross-build trust.

Alternatives: optional fields in v2 violate strict compatibility; another sidecar adds ownership/commit coordination; new state in the ordinary journal requires admission changes forbidden here; retain caller handle provides no new capability. A prepared envelope at the existing marker filename conservatively blocks ordinary admission without changing admission code. The supervisor approved this exact compatibility choice before implementation, additionally requiring bounded envelope reads before decoding, fully read-only exact retries, real ordinary-admission/mutation-refusal tests and honest historical-reader evidence.

## Publication and failure boundaries

Validate complete selection and acquired source identity before writes. Derive length/digest from acquired validated bytes, never later slot contents. Require an existing owned root and corroborated absence of journal AND journal `.tmp`, using the Slice 7 type/listing ASCII/non-ASCII conservative observation rule (current journal writer absence checks are weaker and cannot be reused unqualified). Preserve package via Slice 7 staging/flush/close/publish/readback first; only then stage/flush/close/publish the prepared envelope, verify exact envelope and package readback, and require staging absence. No overwrite/delete/cleanup on rejection or ambiguous publication. A fully identical envelope retry must verify bytes and may return idempotently; any v1/v2/unknown/mismatched/unreadable journal, occupied staging or unresolved name refuses. Slot-only interruption remains orphan evidence and permits only an explicit identical validated acquisition retry, never automatic reacquisition or fallback. A journal pointing to missing/changed bytes rejects without writes. Directory sync, concurrency/adversarial swaps and power-loss guarantees are not claimed.

## Observable slice acceptance

1. A writer using actual synthetic clean-source acquisition and existing retained selection produces the exact prepared envelope only after verified slot publication. Expectations originate in acquisition; identities bind to recorded selection.
2. A newly constructed reader supplied only the owned recovery root (no prior object, handle, original bytes/bundle, or fixture expectations as inputs) reads the recorded selection and bounded exact snapshot, then existing normal installation/qualification succeeds with an unavailable old bundle. Flat/wrapped positive controls distinguish this from Slice 7.
3. Strict v3 fixtures reject malformed/unknown/mismatched evidence. v1/v2 real-file fixtures remain unchanged and explicitly incomplete for this capability; current and frozen older generic readers fail closed on v3; ordinary admission is uncertain, with no reset/ready advancement.
4. Inject faults at package and journal open/write/flush/close/rename/readback boundaries, including committed-then-threw and copy-with-staging-left states. Occupied/unresolved journal and `.tmp` entries, missing/different bytes, stale staging, and no-list/bounded-read seams reject preserving all evidence and live/unrelated canaries. No write on precondition rejection; no deletion anywhere.
5. No production integration, startup/normal operation change, destructive stage, ready transition, cleanup/deletion, UI/API/reset trigger, live data, account/secret/cloud/native/hardware action, automatic fallback/reacquisition or cross-upgrade trust. Reset remains disabled and #1259 open.

## Implementation boundary and proof

One worker, one writer: `lib/src/services/storage/new_owner_reset_journal.dart` and new `test/unit/services/storage/new_owner_retained_recovery_test.dart`; existing journal/admission tests only if needed for compatibility proof. No WebUI implementation change. Lead pure-text planning/archive/inventory/storage/skin docs and private PR evidence. Test first with focused `flutter test --no-pub test/unit/services/storage/new_owner_retained_recovery_test.dart`, pin SDK from CI, retain red/green. Final frozen-candidate checks: changed-Dart format; focused storage/skins/preflight/admission tests; `flutter analyze --no-pub`; full `flutter test --no-pub --machine --concurrency=4`; timing summary and 20000ms active threshold; applicable local CI checks. Executable candidate counterexamples plus two different-model independent reviews and one cross-exam. Archive this design and retain candidate-to-commit mapping.

## Implementation and evidence boundaries

The existing file-store owner exposes `prepareRetainedRecovery` and
`readPreparedRetainedRecovery`. The opt-in methods derive the fixed marker path
from the supplied root and reject a differently addressed store before I/O.
The prepared envelope is capped at 64 KiB before writes and before read decoding;
package reads retain the recorded-length and 32 MiB bounds. The canonical marker
and its `.tmp` use Slice 7's corroborated absence, not the ordinary journal
writer's weaker checks. Existing v1/v2 parsing, serialization, mutation and
production admission code remain unchanged.

Lead inspection required a second worker pass: fixed-slot path binding,
outgoing envelope bounds, and final pair verification after marker publication.
Pre-marker package verification alone cannot establish the pair at return.
The new final check requires a regular marker with exact bounded bytes, both
staging names corroborated absent, and exact package readback. Fault tests
change/truncate/remove the package or leave package staging during marker
publication; these fail rather than report success, preserving all evidence.
The ordinary slot-only interruption case explicitly observes normal startup
admission while the marker is absent. This window is not guarded recovery.

Test-first evidence covers initial missing persisted identity and the second-pass
behavioral failures; final candidate-bound gates and disposable counterexamples
are retained privately under `.lane/evidence` and the frozen candidate packet.
Tests use actual synthetic clean-source acquisition and normal installation with
an empty old bundle, plus strict fixtures, bounded/no-list seams, both open and
write/flush/close/rename/readback boundaries, exact retries, conflicts and
ordinary admission/mutation refusal. Historical-reader checks are explicitly
against frozen base `abcaf3c0`, not a claim about all older releases. No running
application, account, device or live reset is exercised.

## Decisions deliberately unresolved

Cross-version install/trust and native durability/loss policy remain operator work. No digest proves authenticity or execution safety. This slice proves synthetic owner reconstruction and byte consistency on macOS only; no restart-safe destructive operation, native power-loss, Android/device or full reset acceptance. If prepared-v3 compatibility is not approved, stop rather than ship isolated extra tests or speculative format.
