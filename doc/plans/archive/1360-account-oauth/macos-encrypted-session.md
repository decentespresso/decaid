# macOS OAuth session storage

## Decision

The maintainer selected the existing encrypted-file approach for macOS OAuth,
instead of requiring Apple Keychain signing/provisioning. This explicitly
supersedes the original macOS Keychain-only storage contract. Other platforms
are unchanged; there is no runtime switch or silent fallback between backends.

## Why

A macOS development build received the browser callback but could not commit
its OAuth session. An isolated native write with the same Data Protection
Keychain attributes reproduced `errSecMissingEntitlement` (-34018). A signed
diagnostic executable still required a matching provisioning profile. Previous
legacy-account and GitHub PAT work had deliberately avoided this requirement
so unsigned macOS builds could function.

## Boundaries

- Reuse the existing AES-256-GCM encrypted map and the private file writer used
  by GitHub PAT storage. Extract the existing private writer/lazy wrapper for
  reuse rather than duplicate their logic or change legacy storage behavior.
- OAuth has its own filename, `decaid_account_oauth_v1.dat`, and fixed purpose
  in the machine-derived key. Never reuse the legacy or GitHub PAT file/key.
- Retain strict unreadable-state handling, owner-only permissions from temporary
  file creation, flushed writes and atomic replacement. Missing machine identity
  does not produce a common fallback key. Initialize lazily so failure remains
  an account-state problem rather than aborting application composition.
- Existing provider install, rollback, refresh, sign-out and identity rules
  remain unchanged. The backend persists the complete session/staging map.
- Log only controlled session error categories. A persistence failure gets a
  storage-specific user message, not a misleading generic credential failure.

## Security and compatibility limits

This provides the existing macOS encrypted-file protection, not Keychain-equivalent
isolation. Machine identifiers used in key derivation are not secrets. File
permissions and encryption do not defend against an attacker able to read both
the file and machine identifiers. The file is outside Decaid data exports and
support packages, but OS backups may contain it; restoring onto the same machine
can restore old encrypted state. Do not claim OS backup exclusion or hardware-key
protection.

A previous Keychain OAuth session is not imported or deleted. That installation
must link again. Legacy-account migration remains explicit and identity-checked;
the legacy and GitHub PAT files are preserved. No account reset is required by
this change.

## Verification boundaries

Regression coverage exercises the production macOS factory without a Keychain
plugin, real encrypted-file session installation and recreation, durable local
sign-out, ciphertext/permissions, namespace isolation and wrong-machine rejection.
Existing GitHub PAT tests cover the extracted shared implementation. Live browser
sign-in is a separate operator verification; host tests alone do not prove it.
