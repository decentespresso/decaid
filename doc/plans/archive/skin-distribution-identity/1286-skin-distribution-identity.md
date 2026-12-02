# #1286 skin distribution identity

## Contract

GitHub releases have one skin identity per owner/repository, independent of tag, asset and prerelease selection. Branches have one identity per owner/repository/branch. Preserve manifest validation, installed bytes, settings, default selection and source metadata on conflict. No reassignment, persisted schema or plugin change. Release-stream matching is not supported.

## Design rationale

The manual-release and release-update paths remain separate so their existing reinstall/cache semantics stay intact. Both use the same source identity and per-source queue as branch and remote-bundled installations. The queue covers binding resolution, replacement, metadata publication and discovery; unrelated sources need not wait for each other. Failed operations release the queue.

Historical `github_branch:` identifiers and GitHub branch archive URLs represent the same source. Tagless release identifiers mean the repository; branch identifiers without a branch mean `main`. GitHub repository names are case-insensitive; branch names are not.

Binding checks use persisted source metadata and the existing safe installed-package inspection helper, not the asynchronously refreshed UI cache. The latter can be stale during initialization or overlapping unrelated scans. Installed packages are discovered before startup downloads as well. Recognized renamed directories retain their identity without migration. Positive absence allows a deleted skin's stale metadata to stop blocking; unreadable or otherwise uninspectable identity evidence retains bindings conservatively rather than granting permission to replace a different skin. This compatibility choice was confirmed by the parent maintainer during refinement.

Source ambiguity is rejected before cache/lastChecked mutations. Downloaded manifest identity is checked before installed-file replacement. Existing HTTP response shapes, authorization pipeline and UI error renderers remain unchanged; actionable exceptions travel through those paths. No new persisted field is needed.

## Correction for configured source identity (supersedes the earlier no-detach rule)

The first candidate treated every existing source association as authoritative and reported a conflict instead of resolving it. Field reports after that candidate showed the cost: an installation recorded against a source that can no longer provide its skin is not a conflict the user can resolve, because the source itself is unusable for that skin. A maintainer decision superseded the earlier prohibition on automatic detachment for exactly one case, and only where the package identity is configured rather than guessed:

- `skin_sources.json` may declare `skinId` for a remote source. The configured id is the identity of that source; it does not depend on the latest release, the tag, the asset name, repository casing or install order. `NilsBruch/NSX` declares `NSX-skin`, whose released identity is verified from the archives themselves: `NSX-skin` in `NSX-v0.4.4.zip` (<https://github.com/NilsBruch/NSX/releases/tag/v0.4.4>, SHA256 `51e0f33207d8a43344d746aa42ee8b7dbc5bb86d7423900abf532926f03e36b5>) and `Nova-skin` in `Nova-v0.2.2.zip` (<https://github.com/NilsBruch/NSX/releases/tag/nova-v0.2.2>, SHA256 `1e59dfc390f12e4920f977ac0b96114159aeb828d01dc5c028273a678f20b2ef>).
- At startup, before any remote update and without network, an installed skin recorded against a source whose configured `skinId` differs is detached: its source association and remote-bundled marker are removed and nothing else. Files, manifest, settings and default selection stay, so the copy becomes an ordinary local skin the user can keep, select or remove, and the source can provide its configured skin again.
- The rule is data driven and idempotent: it applies only to sources that declare `skinId`, only to ids other than that id, and it is a no-op on the next start. Skins already recorded against their own source are untouched, including a `Nova-skin` installed from another repository. Unconfigured sources keep the previous conflict rejection.
- A successful manual install from a non-configured source clears a stale remote-bundled marker, because the skin is no longer supplied by a configured source and must not stay protected from removal. Failure changes nothing, and a manual install that stays on a configured source keeps the marker.
- The configuration is read per storage instance instead of once per process. Canonical ids and the startup correction depend on the configuration matching the running storage, and a process-wide cache let one instance's read (real asset in one test, mocked asset in another) decide identity for later instances.

Rejected alternatives: guessing upstream ids from the downloaded manifest (a source with two ids has no correct answer), general reassignment or deletion of the extra skin (destroys user data), and persisting a new marker field (the configured id already carries the information).

## Verification boundaries

Benign simulated distribution fixtures cover valid release install/update/reinstall, conflicting packages, distinct branches, legacy ambiguity after restart, partial update continuation, startup, concurrent installs, stale caches, renamed/unreadable packages, and the configuration-driven correction: both legacy bindings, one legacy binding, canonical-only, offline startup, restart idempotence, orphan removal, direct reinstall from a new repository, failed reinstall preservation, re-advance from the new repository, a valid alternate source, and unrelated remote-bundled and asset-seeded protection. Independent review identified the startup and concurrency gaps in the first candidate; regressions now cover both.

Physical Android evidence uses an authorized disposable side-by-side package with real skin settings UI, storage and REST handlers and controlled GitHub transport. It cannot establish upstream NSX/Nova recovery, which still depends on the upstream distribution correction. Parent owns publication and device authorization; no real machine or scale is involved.
