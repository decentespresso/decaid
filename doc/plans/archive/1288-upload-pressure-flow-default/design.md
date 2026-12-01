# #1288 — upload-time pressure flow default

## Refinement

The revised accepted G1 in `.lane/issue.md` is authoritative; the historical settings/load-time proposal is not implemented. This is L3 machine-control compatibility work. No specification decision blocks implementation. Physical comparison is explicitly prohibited for this lane and remains a human-validation gap, not a software pass.

The shared encoder currently skips every null/zero limiter and uses scale 16 for DE1 and 10 for Bengle. WorkflowDeviceSync and direct machine REST uploads both reach setProfile. The only internal profile upload found is the cold-maintenance onestep_cold workaround, which currently also reaches setProfile. Its exemption must therefore be carried on a private upload path, through the existing queue and cache, not inferred from title or beverage type.

## Smallest implementation

- Generate 8.0 / 1.0 at extension-frame encoding only for pressure steps with no limiter or value zero. Preserve positive finite protocol-representable ranges; use 1.0 otherwise. Existing explicit nonzero values/ranges and flow steps take exactly the old branch.
- Carry an internal private upload policy through the existing serialized upload path for maintenance. Include the policy in cache identity so a user profile identical to the maintenance profile cannot inherit its exemption. Preserve public signatures and queue/retry/guard behavior.
- Update profile/API descriptions, not schemas. Do not edit authored, bundled, persisted or historical data, settings or editor logic.

## Verification sequence

1. Worker writes focused transport tests before product edits and records genuine red then green. Check exact outgoing bytes on BLE and serial for both machine implementations; bundled Default and Adaptive v2; explicit/flow controls; range bounds; maintenance; queue/cache/retry/link-loss behavior.
2. Exercise real workflow synchronization and direct REST handler paths to the actual encoder/transport boundary, retaining baseline/candidate traces and known-before authored/stored/API/hash/shot values. Tests must not infer wire frames from MockDe1 simulation logs.
3. Lead runs candidate-bound changed-file format, focused tests, analyze, full suite, test-time guard, and executable invariant/counterexample/control probes. Run an isolated loopback HTTP harness with production request/controller/encoder paths and fake transports, label what is and is not measured, and retain traces.
4. Independent frozen-candidate A-Team review; fix blockers with one writer at a time; local commit and mapping only. Archive this design rationale before capture. No hardware connections, publishing, PR or issue comments.

## Verification refinement

The supervisor authorized a loopback HTTP harness instead of stock `sb-dev`: simulation enables real BLE/serial discovery, which conflicts with the lane's hardware prohibition. The harness binds only 127.0.0.1, injects fake transports and empty discovery before initialization, and uses in-memory SQLite/settings. It is not full native startup or firmware acceptance evidence. The later brief confirms deterministic baseline/candidate outgoing-frame comparison is sufficient for the upload promise; tablet work is not a prerequisite and is not performed.

Persistence verification uses production profile/workflow/shot handlers and Drift storage with known-before authored values and asset digests. Workflow selection may persist a new selected profile normally, but must persist its authored limiter, not the upload-only default. Explicit transport payload events replace added wall-clock waits. Counterexamples use a disposable source copy and explicit package mapping, preserving the live candidate.

## Nonblocking choices and limitations

Use existing fake transports and controller/handler harnesses rather than adding a production effective-profile or simulator encoding feature. Simulated pump/shot timing is not evidence that real extraction matches. An operator-authorized later DE1/Bengle comparison should record representative Default and Adaptive profiles, same recipe/grind, flow/pressure/weight traces and extraction timing; John's report is context, not a threshold. #795 is independent; malformed explicit nonzero inputs retain existing behavior.
