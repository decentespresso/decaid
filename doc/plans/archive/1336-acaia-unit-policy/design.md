# Acaia unit policy

## Scope

Fix #1336: Acaia scales report weight in the unit shown on the display, and Decaid published
ounce and kilogram readings as grams. Keep the change inside the native Acaia driver.

## Decisions

Grams stay the internal contract. Drivers convert before publishing; `ScaleController` and
`ShotSequencer` never learn the scale's unit.

The driver withholds all weight until a status message reports a recognised unit, for grams
users too. Treating weight as grams until a status arrives was rejected in review: a scale in
ounces would publish 1.27 for 36 g, and the later correction would reach the control flow
estimator as a step that can trigger stop-at-weight early.

Withholding is bounded rather than silent. The driver requests settings after initialization
and on every heartbeat until a recognised unit arrives, retries failed writes on the next
heartbeat, and logs one warning 10 s into a connection that still has no unit. The scale stays
connected so tare and reconnection behave as before. Receipt of a status message and knowing
the unit are tracked separately, so an unrecognised first code still triggers the request and a
later unrecognised code never replaces a recognised unit.

## Rejected: a generic measurement-discontinuity mechanism

A design for mid-connection unit changes added an optional scale interface whose events would
restart `ScaleController`'s measurement series and, by reusing `connectionGeneration`, disable
stop-at-weight for the current shot (#1371, PR #1372). The maintainer withdrew it on
2026-12-10: changing the unit during a shot is not a use case Decaid supports, and it did not
justify a shared controller interface, a change to what `connectionGeneration` means, or a
plugin API addition. Mid-shot unit changes are documented as unsupported in
`doc/device-notes/scales.md`.

## Plugin

The Acaia plugin follows the same policy without a host change: no publication until a
recognised unit, and requests repeat until one arrives.

## Verification

Unit tests cover both BLE protocols for the withheld startup, unknown and malformed status,
failed requests, missing and delayed replies, reconnect and negative non-gram weights, plus the
`ScaleController` boundary. Physical verification on Lunar and Pearl in grams, ounces and
kilograms, including the startup settings response and stop-at-weight, is required before
merge.
