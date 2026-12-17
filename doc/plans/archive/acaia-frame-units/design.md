# Native Acaia weight units (#1439, #1443)

The regression is in unit selection, not BLE discovery or framing. Keep the native parser, its 64-byte limit, partial-frame recovery and [receive-checksum compatibility](../scale-protocol-integrity/design.md). A strict SDK parser would introduce a new device compatibility requirement without older-firmware evidence. This change does not claim SDK framing parity.

Select a policy at connection time from the untrimmed raw device name, not service UUID or sanitized display name. Frame-scaled models publish signed grams immediately from each accepted weight: 0–2 decimals mean grams, 3–5 mean ounces, and larger exponents are rejected. This supersedes #1439's original exponent restriction with maintainer approval. Do not request settings solely for the legacy unit gate. Preserve battery updates. Use the latest status unit only for reporting a mismatch once per connection, never conversion. Status can lag unit changes. Missing names, original Pyxis, Cinco and unknowns keep the 1–4 gate, status conversion and retries.

[Acaia SDK §§2.1, 6.2, 6.5, 6.7 and 7](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/protocol/acaia-open-protocol.md) specifies payload offset 2 for Lunar and Pearl variants including ambiguous PROCHBT and INFOS, offset 4 for ACAIAS (including ACAIAS-P), COSMO and UMBRA, and no unit for ACAIAM-O. Never use checksum bytes as status. Neither a cached OS name nor a remembered quick-connect name proves a fresh advertisement. No matching, discovery, FE40, controller, plugin, storage or API changes.

## Native magnitude limit

The protocol carries an unsigned 32-bit magnitude. Decaid decodes 24 bits. On frame-scaled models reject a nonzero fourth byte before accepting the item, rather than wrapping the reading. This can discard a genuine large measurement (at five decimals the first unsupported magnitude is about 4756.26 g). This is a decoder limit, not a claim about hardware capacity.

The high-byte guard applies only to frame-scaled models. The legacy path already rejects exponent 5 in the example below. Applying the guard there would also reject samples that original Pyxis, Cinco and unknown models previously decoded from the low 24 bits at exponents 1–4.

## Notification boundaries

A truncated direct prefix `EF DD 0C 08 05` followed by the 20.68 g packet `EF DD 0C 0A 05 14 08 00 00 02 00 06 5D 26 6A` can form an apparent weight `EF DD 0C 0A 05 14`. Its checksum matches, but ignoring the high byte would publish 239.06 g. Rejecting that body lets existing resynchronization recover 20.68 g. The direct and wrapped incomplete-body examples recover 20.68 g when split at the prefix, concatenated or delivered bytewise.

Recovery differs when only the last checksum byte is missing. In the following cases the missing byte is `EF`, also the start of the next 42 g frame (`EF DD 0C 08 05 A4 01 00 00 01 00 AD 06`). If the next notification starts with that full frame, `_partialWeightHeader` sees `EF DD` at the boundary and recovers 42 g. In one notification, or bytewise when `EF` arrives before `DD`, the parser can consume `EF` as part of the preceding frame and lose the next weight.

| Prefix before the 42 g frame | Split at prefix | Single notification or bytewise |
| --- | --- | --- |
| `EF DD 0C 08 05 00 EA 00 00 06 00 0E` | 42 g | No reading |
| `EF DD 0C 0B 0B 00 00 05 DE 01 00 00 06 00 11` | 42 g | No reading |
| `EF DD 0C 0B 0B 00 00 05 E3 01 00 00 01 00 11` | 42 g | 48.3 g only |

These are synthetic replays of a pre-existing limitation, not observations on hardware.

## Verification

Check both native services, raw-name forwarding, per-frame transitions, warning resets, old status paths, short statuses and invalid frames. Exercise native checksum compatibility, magnitude boundaries, readiness, liveness and the truncation replays above. Verify focused BLE and controller tests, full suite, analysis, targeted counterexamples and independent review. Before recommending hardware release, collect firmware, host, service and build SHA for supervised checks on affected Lunar and original Pearl units: known weights, reconnect, tare, water-only stop-at-weight without bypassing safeguards. #1414 remains unconfirmed.
