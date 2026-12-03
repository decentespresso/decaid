# #1282 APK validation diagnostics refinement

## Scope and evidence

Risk L3: installer identity/signature validation and Android API 28 compatibility. The current native validator returns false for every failure and silently catches exceptions. Dart also rejects missing/empty files without a reason. The downloader enforces Content-Length when present but logs only the destination, not byte count. These diagnostic gaps are confirmed by inspection; none identifies the reporter's failing check. Successful manual installation does not establish why in-app validation failed.

## Smallest implementation

Preserve the boolean MethodChannel contract, package identity checks, current signer equality and forward signer-rotation handling. Add bounded, actionable rejection diagnostics, exception type/stage information without unsafe exception messages or paths, and actual downloaded size plus declared length (and a local SHA-256 if inexpensive). No speculative compatibility fallback or signing-policy change. Investigate available reporter evidence; document the Teclast cause as unresolved unless a specific check is established.

Use native Android validation tests with benign metadata/signatures, including API 28 and a newer API where possible. Keep permission/coordinator/UI production code untouched. Add focused Dart log assertions and retain existing invalid-before-permission ordering tests. Test-first red/green evidence must name the diagnostic assertions that fail before implementation.

## Verification

Focused: APK installer, Android updater download/install, coordinator and Android update-dialog regression suites; native Gradle unit tests for validator positive/negative signer and parser cases. Parent runs changed-file dart format, flutter analyze, full flutter test and native validation coverage through the exact-candidate helper. Executable disposable counterexamples must prove rejection protections are actually asserted. Independent security-shaped panel review follows against one frozen candidate. No physical devices, production signing credentials, publication or issue closure.

## Decisions and outstanding verification

No blocking product choice: the brief expressly allows unresolved root cause to be handed off. Native rejection reasons remain logs, not a new public API. Hardware acceptance criteria remain not tested: an authorized maintainer must capture the failing reason, update in place with a production-signed APK on original Teclast and newer Android, and compare settings/data before/after. Local synthetic tests are not physical evidence. Archive this design rationale before commit; keep raw/customer evidence outside tracked source.
