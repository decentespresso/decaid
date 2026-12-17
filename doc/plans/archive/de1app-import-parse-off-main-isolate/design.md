# de1app import: parse shots off the main isolate (#1388)

## Problem

`De1appImporter.import()` parses every shot file on the main isolate. For 2,000 synthetic shots on
macOS, parsing took 2.15 s of a 6.95 s import (`test/import/de1app_import_benchmark_test.dart`).
This is independent of the per-shot plugin event cost tracked in #1388. This change does not alter
the plugin event contract or how shots are stored.

## Design

- Group shot sources into chunks of 50 and parse each chunk with `Isolate.run`. Keep a sliding
  window of `processors - 1` workers, between 1 and 4.
- A worker receives only the chunk's `File`s and the injected v2 parse function, and reads files
  synchronously. It returns candidates, `ImportError`s and log entries. Errors and stack traces
  cross as strings, and the main isolate logs them, because a worker isolate has no logging handlers.
- Consume chunks in source order, so `_mergeCandidates` sees candidates in the same order as before.
- Report `shots` progress once per chunk. `current` stays monotonic and ends at `total`.
- The candidate list returns through `Isolate.exit`, so no copy is made on the main isolate.

## Measured (macOS, `flutter test`, 2,000 shots, 200 samples per shot)

| | Before | Parse offload |
|---|---|---|
| Import, no listener | 6.95 s | 5.44 s |
| Parse phase | 2.15 s | 0.63 s |
| Main-isolate stalls over 16 ms, no listener | 11 / 343 ms | 8 / 268 ms |
| Import, with shot-fetch listener | 10.7 s | 9.4 s |
| Stalls over 16 ms, with listener | 6 / 506 ms | 8 / 589 ms |

## Considered and parked: batched storing with off-isolate row mapping

A `ShotBatchStorage.storeShots` path mapped companions in a worker isolate and inserted 50 shots
per Drift batch. It is not part of this change. It cut the
storing phase from 4.65 s to 3.78 s, but:

- With a `shotStored` listener (DYE2 in the app), stalls rose to 68 (5.9 s in total, worst 213 ms).
  The 50 events per committed chunk start 50 shot fetches at once, so their decoding and encoding
  land on the main isolate together.
- Copying 50 records into the mapping worker is itself a main-isolate block. Without a listener,
  stalls rose from 11 to 15.
- `workflowJson` is still encoded on the main isolate by `JsonMapConverter` when Drift binds the
  insert.

Revisit it after #1388 replaces per-shot events during bulk import. Consider encoding
`measurementsJson` in the parse worker, since measurements do not change during entity linking.
That removes the second copy.

## Compatibility

- `ImportResult`, `ImportError`s, the `storing shots` progress and `shotStored` events are unchanged.
- `shots` progress is coarser: one callback per 50 sources rather than per source.

## Verification

- Importer tests: v2 parsing runs off the calling isolate; a parse failure is still reported per
  file; progress over 120 shots is monotonic for `shots` and `storing shots` and ends at total.
- Existing importer tests (merge order, duplicates, legacy fallback, storage errors) pass unchanged.
- Benchmark at 2,000 shots before and after, as above.
