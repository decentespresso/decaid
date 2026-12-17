# Native Acaia framing prerequisite for #1442

Separate byte-stream recovery from #1439 and #1443 model identification and unit changes. Start from main `2df9ef48`. This change must stand on its own with the existing status gate, 1–4 exponent range and unit conversion. No transport, model routing, controller, plugin, API or hardware changes.

## SDK framing decision

[Acaia Open Protocol §§3.1–3.2](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/protocol/acaia-open-protocol.md#32-receiving-frames) and the [reference assembler](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/python/src/acaia_sdk/_protocol/frame_assembler.py) buffer incomplete frames and retain a final EF. Status and event lengths include the length byte; a 0D timer has two payload bytes, no length. On checksum failure the SDK discards only the header and scans again. A match consumes the entire frame before [event validation](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/python/src/acaia_sdk/_protocol/event_message.py#L213-L222).

The pinned Python assembler matched all 22 [SDK cases](https://github.com/acaia/AcaiaSDK/blob/0078229745e62d36adbc32174f65abb1811af2a3/protocol/vectors/frames.json). Replaying the three checksum-boundary examples below in all two-way splits and bytewise showed that the assembler lost the next event in all three. A genuine checksum mismatch and a short timer both recovered it. This is not a failure the SDK solves: the first byte of a second frame can also be the correct checksum byte of the first frame.

The maintainer selected the SDK's framing rules over a custom overlap policy. A heuristic that preferred apparent successors could discard a real zero or publish a nested 175.9 g reading instead. Do not look for competing markers in a pending or checksum-valid frame. Preserve the final EF of unframed noise, not the last checksum byte of an accepted frame. Reset partial input on reconnect.

This supersedes the [older-device checksum decision](../scale-protocol-integrity/design.md) for Acaia only. Reject incorrect checksums, even for otherwise plausible weights. Use the full nonzero one-byte length range (1–255, up to 260 bytes including framing), not the former 64-byte cap. A corrupt large length can delay delivery until enough bytes arrive. On unlisted types, zero length or checksum failure discard only the opening header and rescan. Bytes after an unknown type can therefore be interpreted as a message even when an older implementation treated them as opaque. Neither cross-device compatibility nor safe operation on a specific machine follows from SDK conformance.

Apply Decaid's existing item validation after framing. A structurally invalid item cannot trigger a rescan of an accepted frame. Do not adopt SDK session semantics: readiness still requires a valid weight, and rejected messages, partial input and standalone timers cannot refresh the watchdog. No changes to the status gate or unit mapping.

## Acceptance

Append `EF DD 0C 08 05 A4 01 00 00 01 00 AD 06` to each prefix below with the existing gram status. In all three streams the assembler consumes the borrowed EF and loses the subsequent 42 g. After existing item validation the first two produce no weight and the third produces 48.3 g. These are known limitations, not successful recoveries. Check whole, every split and bytewise delivery, plus genuine checksum failures and intact controls.

- Direct, invalid exponent: `EF DD 0C 08 05 00 EA 00 00 06 00 0E`.
- Wrapped, invalid exponent: `EF DD 0C 0B 0B 00 00 05 DE 01 00 00 06 00 11`.
- Wrapped, valid exponent: `EF DD 0C 0B 0B 00 00 05 E3 01 00 00 01 00 11`.

Compare against all 22 official streams, including failures and split delivery. Cover genuine embedded markers in accepted status and weight frames, wrapped zero, standalone timers, unknown-type rescan, large lengths, checksum errors and reconnect. Verify targeted tests, counterexamples and controls, analysis, full suite and independent review before layering #1442 on top. Physical device behavior remains unverified; require supervised beta checks separately.
