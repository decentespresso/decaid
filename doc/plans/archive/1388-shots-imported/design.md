# 1388: Batch de1app import notifications with `shotsImported`

## Problem

Every successful de1app history import write emits `shotStored`. Plugins that
react to each shot rebuild indexes and fetch full records repeatedly, which
stalls onboarding and Data Management on large histories. Suppressing the events
alone leaves plugin indexes stale.

## Decision

Replace per-shot `shotStored` delivery for de1app history import writes with one
`shotsImported` event for all authorized plugins:

```json
{
  "name": "shotsImported",
  "payload": {
    "source": "de1app",
    "ids": ["de1app-123", "de1app-456"]
  }
}
```

- `PersistenceController.storeShot` gains an independent `notifyPlugins` flag
  (matching `updateShot`). De1app import writes pass `notifyPlugins: false`;
  the existing `notifyApplication` flag keeps its own meaning.
- The importer records only successfully stored IDs in order and notifies once
  after the storage loop when the list is non-empty. Empty, all-duplicate and
  all-failed imports emit neither event.
- `PersistenceController.notifyShotsImported` invokes an optional
  `onShotsImported` callback and catches callback failures so plugin delivery
  errors cannot fail or alter the import result.
- `main.dart` wires `onShotsImported` to
  `PluginManager.broadcastEvent('shotsImported', ...)`.
- `PluginManager.dispatchEvent` maps `shotsImported` to `events.shots`, so
  denied or revoked permission prevents delivery.

## Preserved behaviour

Live shots, backup imports, Settings JSON imports, `shotUpdated`, application
change notifications, import counts, errors, duplicate skips, entity links and
progress phases keep their existing semantics. Single-shot writes during an
import continue to emit `shotStored` on their own write.

## Compatibility

This intentionally breaks the import notification contract documented in
`doc/Plugins.md`. `doc/Plugins.md` documents the event, permission and
migration. `doc/RELEASE.md` records the 0.9.6 breaking change, the DYE2 release
prerequisite (latest DYE2 v0.1.49 has no `shotsImported` support) and the
stale-index risk for an older plugin on a new host.

## Verification

Focused Flutter tests cover batch contents, partial failure, duplicates, empty
and all-failed imports, a concurrent live shot, callback error protection,
`notifyPlugins` persistence semantics, and permissions with an actual plugin
subscriber. Existing backup and Settings JSON event tests remain unchanged and
must stay green. The DYE2 integration, #1409 benchmark fixture and runtime
checks are handled outside this host change.
