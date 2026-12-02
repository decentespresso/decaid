# #1286 skin distribution identity

## Contract

GitHub releases have one skin identity per owner/repository, independent of tag, asset and prerelease selection. Branches have one identity per owner/repository/branch. Preserve manifest validation, installed bytes, settings, default selection and source metadata on conflict. No migration, reassignment, persisted schema, plugin change or release-stream matching.

## Design rationale

The manual-release and release-update paths remain separate so their existing reinstall/cache semantics stay intact. Both use the same source identity and per-source queue as branch and remote-bundled installations. The queue covers binding resolution, replacement, metadata publication and discovery; unrelated sources need not wait for each other. Failed operations release the queue.

Historical `github_branch:` identifiers and GitHub branch archive URLs represent the same source. Tagless release identifiers mean the repository; branch identifiers without a branch mean `main`. GitHub repository names are case-insensitive; branch names are not.

Binding checks use persisted source metadata and the existing safe installed-package inspection helper, not the asynchronously refreshed UI cache. The latter can be stale during initialization or overlapping unrelated scans. Installed packages are discovered before startup downloads as well. Recognized renamed directories retain their identity without migration. Positive absence allows a deleted skin's stale metadata to stop blocking; unreadable or otherwise uninspectable identity evidence retains bindings conservatively rather than granting permission to replace a different skin. This compatibility choice was confirmed by the parent maintainer during refinement.

Source ambiguity is rejected before cache/lastChecked mutations. Downloaded manifest identity is checked before installed-file replacement. Existing HTTP response shapes, authorization pipeline and UI error renderers remain unchanged; actionable exceptions travel through those paths. No new persisted field is needed.

## Verification boundaries

Benign simulated distribution fixtures cover valid release install/update/reinstall, conflicting packages, distinct branches, legacy ambiguity after restart, partial update continuation, startup, concurrent installs, stale caches and renamed/unreadable packages. Independent review identified the startup and concurrency gaps in the first candidate; regressions now cover both.

Physical Android evidence uses an authorized disposable side-by-side package with real skin settings UI, storage and REST handlers and controlled GitHub transport. It cannot establish upstream NSX/Nova recovery, which still depends on the upstream distribution correction. Parent owns publication and device authorization; no real machine or scale is involved.
