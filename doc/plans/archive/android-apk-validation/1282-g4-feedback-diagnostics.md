# #1282 / PR #1319 G4 diagnostic correction

## Scope and confirmed gap

Current clean HEAD c220287e. The private channel collapses initial validation into a bool; final native revalidation throws a reasonless INVALID_APK error. Native reasons reach logcat, not the normal Logger.root -> RotatingFileAppender -> log.txt -> FeedbackService logs route. The new Dart FileSystemException warning attaches a raw error and stack. Both gaps are confirmed by inspection. Operator direction is authoritative in .lane/g4-diagnostic-correction.md; no product decision is blocking.

## Smallest correction

Keep Dart Future<bool> isValidApk and InvalidApkException/user-message semantics. Add a per-call private channel result for initial validation and safe rejection details for final native revalidation. Use a strict finite diagnostic vocabulary; unknown/malformed/null results, nominal success with bad fields, absent implementation and unfamiliar exception types fail closed with fixed local warnings. Never echo unknown payloads/raw native messages, error details, paths, certs or bytes. No mutable last-error state or logcat scraping. Keep existing unrelated installation errors and permission/cancellation/retry/remote paths unchanged. Do not modify ApkValidator, flags or modern signer policy.

## Contract and privacy proof

Worker tests first, recording behavioral red against c220287e where possible. Cross-language contract evidence must exercise the production native MethodChannel handler/serializer and product Dart decoder, not separate fabricated maps: use deterministic benign shared StandardMethodCodec envelopes/fixtures verified byte-for-byte against production native output and decoded through the real Dart messenger. Cover distinct missing metadata and incompatible signers, safe exceptions including unknown/injection types, positive result, invalid/null/missing/unimplemented bridge, malformed nominal success, final revalidation rejection with zero installer launch, invalid initial result with no permission work, and existing cancel/retry/remote flows. Verify FileSystemException LogRecord message/error/stack contains no raw details using an effective real-record regression. Check real Logger.root/file-appender/FeedbackService propagation with harmless local fixtures, never remote feedback submission.

## Final evidence and boundaries

Lead freezes against pinned base44592b55 with captured parent c220287e, runs changed-Dart format check, focused APK/updater/coordinator/dialog/remote tests, unfiltered native unit tests, analyze, full Flutter suite and executable malformed-response/privacy counterexamples. Fresh independent model-diverse frozen review precedes local commit and receipt-to-commit mapping. Archive this rationale before capture. Update investigation and local PR handoff/matrix, scope previous P80X evidence to c220287e/prior helper, and leave reporter-stock/newer-device/in-place-production-update/data-preservation gates open. Parent alone publishes the correction to the same PR branch and obtains live G4 delta review. No lane hardware, keys, push/PR/closure or CI workflow changes.
