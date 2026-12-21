# Consent delivery boundary correction

Corrective delta for #1297, related to #1259, atop
`a0d25a2d8f9e9ba5785ae593a9c437eaebcdeb86`.

## Decision

Recheck the captured consent-store reset generation at each awaiting
`AccountConsentGate.requireConsent` caller's return boundary. Both pending
branches must await the shared decision locally; the initiating caller must
also compare after awaiting its decision. Return the checked Boolean directly,
without another asynchronous helper handoff after the comparison.

A shared decision can complete before each individual awaiting request has
returned. A reset requested by one completed caller must deny another request
still awaiting its own decision. Checking only inside the shared prompt and
persistence operation is not the same delivery boundary. The existing
post-read known-decision check, store serialization, synchronous generation
increment on reset invocation, conditional writes, session trust, and
identity-based pending cleanup remain unchanged.

## Verification design

Use an isolated mock consent store and controllable futures, without timers,
network, protected actions, credentials or production services. Pin Dart async
ordering with assertions that distinguish pending entry, pending-after-read,
and initiating request continuations. Cover reset on one caller's completion,
remaining stale denial, normal coalescing, fresh-generation allow, and denied
decisions. Keep existing store/gate/reset tests intact. Candidate-bound proof
includes regression and adjacent controls using only disposable synthetic
fixtures, focused suites, analyzer, applicable host CI, and an exclusive full
machine suite with the unchanged 20000ms active-suite budget.

## Limits and integration follow-up

This does not recall a Boolean already returned to a caller, cancel or drain
network work, invalidate another store instance, revoke CLI session trust, or
establish native durable erasure. It adds no reset call site or enablement.
Reset orchestration must still guard sensitive work, quiesce direct writers,
drain already-authorized work, and handle failed cleanup/recovery.

Previous design/evidence artifacts are preserved. Integration should read this
correction alongside the earlier account-consent owner design: its description
of shared prompt/persistence checks alone is not the complete final-delivery
contract. Shared inventory and support documentation remain integration work.
No device, native-store, cloud, physical Android, Linux build, hosted CI, or
three-head integration acceptance is implied by these synthetic checks.
