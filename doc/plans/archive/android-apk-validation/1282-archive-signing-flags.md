# #1282 archive signing metadata compatibility refinement

## Evidence and scope

Continuation of diagnostic commit 9f548a33. The parent reports a physical isolated-helper A/B on Teclast P80X Android 10/API29, unofficial LineageOS 17.1: modern-only archive lookup produces correct package identity but null SigningInfo; adding GET_SIGNATURES to that archive request populates modern SigningInfo and the unchanged validator accepts the official release. Installed lookup stays modern-only. Missing/wrong-package controls still reject. This is parent-reported real parsing/signing evidence, not lane execution, stock reporter firmware reproduction, installation or persistence evidence.

Primary AOSP sources independently retrieved by this lead: android-9.0.0_r1 PackageManager.java lines 4811–4816 and android-10.0.0_r1 lines 5587–5592 collect archive certificates only when GET_SIGNATURES is set. android-11.0.0_r1 lines 6073–6078 accepts either GET_SIGNATURES or GET_SIGNING_CERTIFICATES. The smallest version scope is supported API28/29 archive lookup only; API30+ and all installed lookups stay modern-only. Source URLs and explanatory rationale belong in the investigation document, not new code comments.

## Implementation and proof

Worker first writes flag-sensitive regression fixtures at API28/29 and captures behavioral failure against 9f548a33. Request both flags only for API28/29 archive metadata; continue rejecting null modern SigningInfo even if deprecated PackageInfo.signatures matches. No legacy signer read, unconditional acceptance, retry fallback or installer change. Preserve package identity, signer equality, multi-signer refusal and forward rotation. Check API30 boundary/newer35 modern-only behavior and missing modern installed/candidate signing metadata.

Lead freezes full lane candidate against pinned base44592b55, independently reruns scoped format, analyze, full Flutter tests and forced native tests, plus disposable archive-flag and identity/signature mutation probes. Obtain fresh model-diverse independent security review and resolve disputes before a new local commit. Archive this rationale before capture. Update investigation and local PR handoff with parent physical fingerprint and remaining stock-firmware, full updater, installation, newer-device and data-preservation gates. No lane hardware access, production keys, publication or closure.
