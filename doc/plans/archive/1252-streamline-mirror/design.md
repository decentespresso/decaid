# #1252 — mirror-first Streamline release resolution

Accepted G1/L3 scope: implement the shared release-only resolver and managed skin integration; Streamline alone is enabled. No app/plugin consumers, production changes, publication or #1253 work.

## Design choices

- A typed immutable allowlist, independent of the catalogue and plugin repositories, binds exact repository/kind/platform/asset template. Disabled entries reserve only the accepted Decaid platforms. Repository/platform opt-out may disable but never enable entries.
- Reuse the versioned release-request boundary, adding an opt-in strict mirror policy without changing legacy direct consumers. Reject unexpected destinations before a send; only the selected mirror URL, exact immutable GitHub URL and expected release delivery hosts are eligible. No caller auth/cookies flow into this boundary.
- Parse bounded static JSON with an injected clock. Require `sync_status: ok` and UTC `last_successful_sync_at` no older than two hours. Allow at most five minutes of future clock skew, documented and boundary-tested. Never use generated_at, HTTP 304 or publication age as reconciliation proof.
- Carry validated tag/asset/size/hash into transfer. Transport fallback is pinned to the same immutable GitHub asset with the same checks; integrity rejection never enters discovery fallback. Buffer bounded bytes before existing archive validation/staging, preserving atomic replacement and identity checks.
- Use existing direct GitHub discovery on metadata failure, keeping credential/rate-limit/cooldown behavior. Preserve already-current handling without fetching artifacts.

## Sequenced implementation and proof

1. Worker pass: typed resolver, strict network boundary, controlled-clock metadata/redirect/integrity/credential tests. Focused red-to-green resolver and release-request tests.
2. Worker pass: initial install plus catalogued/persisted update integration and compatibility/rollback tests; update Skins documentation. No adjacent refactoring.
3. Lead: verify bundled manifests and pinned CI Flutter; rerun focused checks; retain read-only live stable/beta/immutable transfer evidence. Attempt isolated simulated running-app managed install/update/current regression. A missing deployed reconciliation advance or platform/runtime proof remains a merge hold, not a fixture-based claim.
4. Lead: freeze exact candidate; run changed-file formatter idempotence, analyze, full suite, executable security counterexamples via candidate receipts. Independent two-model security panel plus one cross-exam; resolve blockers through a fresh worker/candidate/gates/review if needed.
5. Lead: archive this design rationale, complete local PR-template body and acceptance matrix, commit locally, map reviewed tree, write closeout. Parent owns publication and integration/merge decisions.

## Observations

2026-12-07: live issue body matches the lane copy; no open design decision. Read-only mirror metadata responds 200 with both reconciliation fields, stable/beta v0.2.38 and declared size/hash. This first sample does not prove a successful unchanged reconciliation advances its timestamp. Final runtime and deployment evidence will distinguish observed proof from gaps.
