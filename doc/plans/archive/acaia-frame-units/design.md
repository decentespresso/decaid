# Native Acaia weight units (#1439, #1443)

Start from the reviewed SDK framing prerequisite `db1323cb98e4769594f04d0fe0230647d9709151`. This change covers unit routing, status diagnostics, raw BLE name and tests from the #1442 draft. The SDK assembler now owns frame integrity and fragmentation for every route. Never reintroduce the rejected overlapping-frame heuristics. The [framing decision](../acaia-frame-recovery/design.md) records the accepted limitations.

Select a policy at connection time from the untrimmed raw device name, not service UUID or sanitized display name. Frame-scaled models publish signed grams immediately from each accepted weight: 0–2 decimals mean grams, 3–5 mean ounces, and larger exponents are rejected. This supersedes #1439's original exponent restriction with maintainer approval. Do not request settings solely for the legacy unit gate. Preserve battery updates. Use the latest status unit only for reporting a mismatch once per connection, never conversion. Status can lag unit changes. Missing names, original Pyxis, Cinco and unknowns keep the 1–4 gate, status conversion and retries.

[Acaia SDK §§2.1, 6.2, 6.5, 6.7 and 7](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/protocol/acaia-open-protocol.md) specifies payload offset 2 for Lunar and Pearl variants including ambiguous PROCHBT and INFOS, offset 4 for ACAIAS (including ACAIAS-P), COSMO and UMBRA, and no unit for ACAIAM-O. Never use checksum bytes as status. Neither a cached OS name nor a remembered quick-connect name proves a fresh advertisement. No matching, discovery, FE40, controller, plugin, storage or API changes.

## Known collision under SDK framing

With a frame-scaled name, send the truncated direct prefix `EF DD 0C 08 05` then the complete 20.68 g packet `EF DD 0C 0A 05 14 08 00 00 02 00 06 5D 26 6A`. The first 13 bytes form a checksum-valid event (checksum `08 00`). The apparent weight body is `EF DD 0C 0A 05 14`. The SDK assembler consumes it without looking for another header. The existing native 24-bit magnitude and newly valid exponent 5 give 239.0565 g, not 20.68 g. This is a synthetic safety risk distinct from simple loss of a subsequent sample. A hard maximum, 32-bit conversion or other post-framing plausibility policy would need separate scope and evidence.

## Verification

Check both native services, raw-name forwarding, per-frame transitions, warning resets, old status paths, short statuses and invalid frames. Keep all SDK framing tests. Verify focused BLE and controller tests, full suite, analysis, targeted counterexamples and independent review. Before recommending hardware release, collect firmware, host, service and build SHA for supervised checks on affected Lunar and original Pearl units: known weights, reconnect, tare, water-only stop-at-weight without bypassing safeguards. #1414 remains unconfirmed.
