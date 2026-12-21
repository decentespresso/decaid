# Connection-scoped serial UTF-8

## Scope

Fix issue1331 independently of the sensor lifecycle work in PR1329. Runtime Android/desktop text decoding must tolerate native chunk boundaries and malformed text without altering raw bytes, transport interfaces, reader latency or discovery order.

## Design

Use one small serial read-session helper at the production byte-input seam. It forwards each raw chunk unchanged and, when text decoding is enabled, feeds the standard Dart incremental UTF-8 decoder with malformed-character replacement. Its output sink emits text immediately rather than buffering lines. Closing a session invalidates it before decoder finalization, discards incomplete prior-session text and prevents delayed callbacks from emitting into a replacement. Decoder state is bounded by the standard converter, not accumulated read history.

Each adapter creates a fresh session per successful reader/connection and closes it synchronously at teardown. Keep native lifecycle mechanics intact; guard Android callbacks by the existing connection revision and the owning session, matching desktop's existing reader-identity guards. Decode discovery's already-aggregated bytes once rather than decoding captures independently.

## Verification

First reproduce loss through the real Android adapter with a fake USB byte stream and mocked platform-control methods, keeping strict reviewed production decoding unchanged. Cover every split, bytewise/coalesced Unicode, malformed recovery, raw-only/no-text-subscriber behavior, reconnect, failed connect and stale callback isolation. Then test the exact shared production byte-input seam used by both adapters, plus discovery helper behavior and existing transport/sensor/runtime regressions. Use deterministic controlled events, no nonzero sleeps.

Retain raw red/green logs, run changed-file formatting, analysis, full tests and the CI test-time guard, and obtain an independent reviewed-SHA recommendation before publication. No device use or old native USB evidence substitution. Keep private serial notes and device-specific operational material out of this public change. Assess composition with1329 separately without merging either PR.
