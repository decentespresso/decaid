# Address-filtered background scale watch on Android (#1335)

## Problem

The background watch for the preferred scale scans unfiltered. Android
suppresses unfiltered scans while the screen is off or the app is in the
background, and moves an unfiltered scan that outlives `scan_timeout_millis` to
opportunistic mode. A preferred scale switched on after machine wake can then go
unseen until Decaid comes to the foreground (#1300, #1006).

## Decision

Maintainer choice on 2026-12-08 (Q1 A): filter the watch by device address at
OS level first; no new direct-connect path. Revisit direct connection only if
filtered scans prove insufficient.

## Design

- **Fork:** `ScanFilter.withDeviceIds` in the pinned `universal_ble` fork.
  Android upper-cases and validates each id, then applies
  `ScanFilter.Builder().setDeviceAddress`. Linux filters in Dart. Apple, Windows
  and Web throw `notSupported` for a non-empty list rather than ignoring it.
- **Address source:** `DeviceWatchFilter.preferredDeviceId` (added for #1334).
  A Bluetooth address is used as is. A plugin scale ID,
  `plugin:<plugin>:<driver>:<address>`, yields its trailing address; driver IDs
  cannot contain `:`, so the split is unambiguous. Anything else is not filtered,
  and the watch logs the reason. No address is ever guessed.
- **Scan filter:** the address replaces the watch's name prefix, because the
  fork moves a name-prefixed scan to its unfiltered software path.
- **Ownership:** unchanged. A sighting under the filter is an ordinary scan
  result and passes plugin and native arbitration before any connection.
- **Lifecycle:** each watch scan start, including the periodic refresh, computes
  the filter again. A `startDeviceWatch` with a different address while the
  watch is active restarts the scan. Burst scans are never address-filtered.
- **Platforms:** the watch only runs where `watchSupportGate` allows, which is
  Android, so other platforms are unaffected.

## Out of scope

Direct connection by remembered ID, burst scan filtering, cache eviction,
default power mode, iOS background scanning, Acaia protocol changes.

## Verification

Unit and in-process discovery tests cover the filter for native, plugin,
missing and unusable preferred IDs, restart on a changed address, refresh,
burst scans, and plugin arbitration under the filter. Fork tests cover the
Android filter construction and validation, the software path, and the Dart
channel. Physical Android 10 or 11 verification with native and plugin scales
remains, per the issue.
