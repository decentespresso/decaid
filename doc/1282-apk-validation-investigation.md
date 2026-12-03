# APK validation investigation for #1282

## Confirmed findings

The updater previously reduced every native validation branch, including package-parser nulls and
unexpected exceptions, to `false` without a reason. Dart preflight rejection of missing or empty
files was also silent. Successful downloads logged only their destination, not the received byte
count or a bounded integrity value. These are confirmed diagnostic defects.

The native validator now records a reason for each rejection and logs the reason without the APK
path or raw exception message. The native diagnostic sink is the `MainActivity` logcat tag, not Dart
feedback. Unexpected exceptions include only the validation stage and exception type. Download
diagnostics include received bytes, declared `Content-Length` when available, and a SHA-256 digest
after a completed download. Package identity, current signer equality, forward signer rotation, and
multi-signer rejection remain enforced. Signer comparisons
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
but it does not identify which in-app validation check failed. The reported stock-firmware Teclast
root cause was not reproduced from the reporter's device, so the manual-install evidence alone did
not justify a compatibility fallback or signing-policy change.

## Archive signing metadata root cause and narrow correction

Parent-supplied physical A/B evidence from a Teclast P80X G5K7 running Android 10/API 29 (unofficial
LineageOS 17.1) isolated the compatibility failure in the archive metadata request. The evidence was
collected by the parent in an isolated helper, not by this lane. It used installed production Decaid
build 3265 (rather than the reporter's build 3244) and the official public v0.9.4-beta.1 release APK, build 3306, with SHA-256
`ba50a69bf657c33bb0c2f0513ed0b5a89bb32160f7558179ac0a4b5a5759d386` and size 124,973,800 bytes.
With archive `GET_SIGNING_CERTIFICATES` alone, Android returned the correct package identity but a
null `SigningInfo`, and the unchanged validator rejected `APK does not contain signing certificate
metadata`. The same APK produced current and historical signer metadata when archive lookup used
`GET_SIGNING_CERTIFICATES | GET_SIGNATURES`: modern archive current signers = 1 and history = 1,
matching the installed modern-only lookup (current = 1, history = 1). Legacy-only archive lookup did
not return modern metadata. An alternate helper changing only archive flags returned `release=true`;
installed lookup and the validation policy were unchanged. Missing and wrong-package controls still
rejected in both variants, and the helper never read legacy `PackageInfo.signatures` for acceptance.

The narrow correction requests both flags only for archive lookups on API 28/29 and keeps
`GET_SIGNING_CERTIFICATES` only for installed lookups and all API 30+ lookups. The validator continues
to consume only `PackageInfo.signingInfo`, reject null or empty modern metadata, enforce package
identity and signer equality, permit forward rotation, and reject ambiguous multiple-signer updates.
This matches the AOSP collection gates: Android 9's archive path collects certificates only when
`GET_SIGNATURES` is present ([PackageManager.java#4811-4816](https://android.googlesource.com/platform/frameworks/base/+/android-9.0.0_r1/core/java/android/content/pm/PackageManager.java#4811), with modern metadata returned only when signing details are known in [PackageParser.java#812-818](https://android.googlesource.com/platform/frameworks/base/+/android-9.0.0_r1/core/java/android/content/pm/PackageParser.java#812)); Android 10 has the same gates ([PackageManager.java#5587-5592](https://android.googlesource.com/platform/frameworks/base/+/android-10.0.0_r1/core/java/android/content/pm/PackageManager.java#5587), [PackageParser.java#824-832](https://android.googlesource.com/platform/frameworks/base/+/android-10.0.0_r1/core/java/android/content/pm/PackageParser.java#824)); Android 11 accepts either flag for archive certificate collection ([PackageManager.java#6073-6078](https://android.googlesource.com/platform/frameworks/base/+/android-11.0.0_r1/core/java/android/content/pm/PackageManager.java#6073)).

## Acceptance status requiring physical follow-up

The archive lookup cause is confirmed for the parent's API 29 helper experiment and independently
explained by the AOSP API 28/29 collection gates. It is not a reproduction on the reporter's original
stock firmware or installed build, so criterion 4 remains open for that exact environment. Criteria 5,
6, and 10 also remain open. The parent experiment exercised real APK parsing and signer comparison,
not Decaid's full updater, an in-place installation, installation permissions or user-data preservation.

This lane accessed no tablet, production signing credentials or release APK; the physical evidence
above is parent-supplied. The parent owns follow-up on original stock-firmware Teclast and a newer
supported Android device: exercise the full updater with a production-signed APK, retain logcat
`MainActivity` rejection reasons if any, and compare settings and user data before and after an
in-place update without uninstalling or clearing data. Automated fixtures and the isolated helper
cannot substitute for those end-to-end gates.
