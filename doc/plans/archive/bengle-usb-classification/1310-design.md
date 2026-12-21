# Bengle desktop USB interface classification (#1310)

## Refinement

Risk: L3. Discovery chooses the endpoint receiving machine commands. The accepted issue is fully specified; no product decision is blocking implementation.

Use the existing exact Bengle product name and interface metadata in the shared desktop detection path. Keep the strict existing EBus Tap predicate and its transport settings; reject Microprint and all other known nonzero Bengle interfaces before allocating transport ownership. Missing, negative, or failed interface metadata retains the legacy machine fallback with an ambiguity diagnostic. No active ambiguity probe or identity redesign.

Preserve canonical IDs and tty/cu aliases. For competing same-ID Bengle candidates prefer positively identified interface 0 over unknown metadata, without changing unrelated devices or suffix identities. Keep alias endpoint preference where compatible with positive classification; cover mixed metadata explicitly.

## Verification design

Production-service regressions inject listPorts/createPort/closePort and assert inventory, identity, port activity and handle lifetime. The negative matrix includes auxiliary rejection in scan and remembered quick-connect, invalid tap metadata, unknown interface fallback, permutations, aliases and reconciliation. Existing identity/lifecycle tests protect adjacent discovery behavior. Disposable copied-fixture counterexamples disable classification without mutating the live candidate, with primary/tap controls to distinguish semantic failures from setup errors. Final gates and independent review bind to a single frozen candidate.

## Scope and limits

No Microprint support, EBus Tap protocol change, identity redesign, firmware/serial worker changes or fragmentation work. No Android/BLE/iOS/API/schema/persistence/dependency changes.

Host is macOS ARM64 with the CI-pinned Flutter SDK. Attempt macOS debug build locally. Linux build/native-serial CI and Windows build require their respective platforms; record availability and any baseline inability separately. Physical Raspberry Pi ARM64 acceptance and macOS/Windows hardware checks are pending: no hardware access authorized. Existing #1274 results are baseline only.
