# APK validation investigation for #1282

## Confirmed findings

The updater previously reduced every native validation branch, including package-parser nulls and
unexpected exceptions, to `false` without a reason. Dart preflight rejection of missing or empty
files was also silent. Successful downloads logged only their destination, not the received byte
count or a bounded integrity value. These are confirmed diagnostic defects.

The native validator now records a reason for each rejection and logs the reason without the APK
path or raw exception message. Unexpected exceptions include only the validation stage and
exception type. Download diagnostics include received bytes, declared `Content-Length` when
available, and a SHA-256 digest after a completed download. Package identity, current signer
equality, forward signer rotation, and multi-signer rejection remain enforced. Signer comparisons
use Android `Signature` equality, and signing history is read lazily so a same-signer update does
not depend on the history accessor.

The focused native tests cover missing, empty, wrong-package, incompatible-signer, reverse-rotation,
changed-multi-signer, matching-signer, equal-multisigner, forward-rotation, null/empty signer
metadata, parser-null, and safe archive/installed metadata exception diagnostics. Robolectric
adapter tests exercise the real `PackageManagerMetadataReader` conversion path with synthetic
`Signature`, `SigningInfo`, and `PackageInfo` mappings at API 28 and API 35. They do not parse a
real APK archive or prove cryptographic certificate parsing; the synthetic metadata limitation is
intentional and documented here.

The malformed/truncated test currently supplies non-empty fixture files while faking a null parser
result through `MetadataReader`; it does not claim to exercise Android's real archive parser.

## Reporter evidence and Teclast cause

The reporter evidence was retrieved separately from the implementation work:

- Reporter comments: https://github.com/decentespresso/decaid/issues/1282 (manual official APK
  installation reported at `2026-11-29T12:21:28Z`).
- Attached gist: https://gist.github.com/reaprime-bot/99ba8c7400315733cc6fd20b05f4c38c.

A sanitized targeted extraction of the retrieved gist identified the update from
`0.9.3-beta.2` to `0.9.4-beta.1`, official APK download completion, `InvalidApkException`, and the
`AndroidUpdater.installUpdate` stack location. It contained no native rejection reason and no
file-size diagnostic. The manual installer success proves Android's installer accepted the APK,
but it does not identify which in-app validation check failed. The reported Teclast root cause
therefore remains unresolved; no compatibility fallback or signing-policy change is justified.

## Acceptance status requiring physical follow-up

Criteria 4, 5, 6, and 10 remain unresolved here. No original Teclast tablet, newer Android
device, production signing credentials, or production-signed APK was accessed. Physical
verification must capture the new rejection reason, update in place on the original Teclast and a
newer supported Android device, and compare settings and user data before and after the update.
The automated tests cannot substitute for that evidence.
