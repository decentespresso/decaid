# Agent Instructions

For unfamiliar or multi-subsystem tasks, read `doc/AI_REPO_MAP.md` first. For known files or exact symbols, open them directly. Read domain-specific docs only when the task needs them.

For specification, PR evidence, independent review, and integration handoffs, follow [`doc/AGENT_WORKFLOW.md`](doc/AGENT_WORKFLOW.md). Its supplemental evidence fields are advisory while piloted; the verification and contribution rules below, and every other existing gate, remain required.

For independent PR reviews and post-push delta reviews, use [`.agents/skills/decent-review/SKILL.md`](.agents/skills/decent-review/SKILL.md). Review conclusions must identify the reviewed head SHA and separate tested evidence from claims.

For related-PR merge sequencing, shared-contract risks and disposable combined verification, use
[`.agents/skills/decent-integration/SKILL.md`](.agents/skills/decent-integration/SKILL.md).
The authoritative G5 merge-batch report template remains in `doc/AGENT_WORKFLOW.md` section 5;
recommendations do not authorize merges. For all G3 handoffs, G4 first/delta reviews and G5
batches, write the Layer 1 decision brief first using the shared plain-language, <=150-word,
<=3-blocker, one-named-action contract (or **None — no action required**) and canonical templates in
workflow sections 3–5; retain complete proof in Layer 2. Historical examples are linked from the
workflow and are not templates.

## Workflow

### Starting Work

Default to the current branch and leave changes local. Never push, merge, or create a PR unless explicitly asked.

Ask about branch/worktree strategy only when the current state is unsafe or the task depends on it.

**`main` has branch protection.** Pushing directly bypasses protections — always use PRs.

**Worktree gotcha:** Worktree branches track `origin/main` — pushing will push directly to `main`. Create a PR:
```bash
git push -u origin HEAD:feature/my-branch-name
gh pr create --base main
```

### Planning

For non-trivial features or fixes, write a plan in `doc/plans/`. Seek approval for destructive operations, ambiguous choices, or broad architectural changes.

**Skip planning for:** typo fixes, single-line changes, or tasks with very specific instructions.

### During Implementation

- Plan with the user before complex or risky operations.
- Test-first: write tests before implementation.
- Preserve existing user changes. Do not revert unrelated work.
- Match existing code style. Do not refactor adjacent code unless the task demands it.
- Update `assets/api/rest_v1.yml` or `assets/api/websocket_v1.yml` in the same commit as endpoint changes.
- Use `rg` (ripgrep) for targeted code search before opening large files: `rg -n "symbolName" lib/`. When `rg` is not installed, fall back to `grep -rn`. Use this for finding constants, command handlers, UI labels, and protocol definitions — one `rg` call replaces reading entire files.
- Use `rtk` (https://github.com/rtk-ai/rtk) for verbose test, build, and git output when already configured for the active client.

### Verification

After every meaningful code change:
1. Format the Dart files changed since the PR's target branch (normally `origin/main`) plus untracked Dart files. If the PR targets another branch, replace `origin/main` with that branch's remote ref:
   ```bash
   base="$(git merge-base origin/main HEAD)"
   { git diff --name-only --diff-filter=ACMR -z "$base" -- '*.dart'; git ls-files -z --others --exclude-standard -- '*.dart'; } | xargs -0 -r dart format --
   ```
   CI's `Dart format check` enforces `dart format` only on the PR's changed Dart files with the pinned SDK from `.github/workflows/pr-checks.yml`, so a repo-wide `dart format lib test` under a different local SDK produces unrelated churn and does not describe what CI checks. That pinned version (restated in `README.md` prerequisites) is authoritative; if the local formatter and CI disagree, switch SDKs rather than reformatting untouched files.
2. Run relevant tests + `flutter analyze`. Fix immediately if anything fails.
3. Run full `flutter test` before committing and before claiming done.
4. Evidence before assertions — show test output, not just "tests pass."

For API/spec changes, smoke-test via `scripts/sb-dev.sh` + `curl`/`websocat`. See `.agents/skills/decent-app/verification.md`.

### Pre-Commit / Pre-PR Checklist

**Before opening a PR, merging locally, or considering work done:**
0. **Fill out the PR template** at `.github/pull_request_template.md` — sections marked required are hard gates. See `CONTRIBUTING.md`.
1. **Archive design docs** from `doc/plans/` to `doc/plans/archive/<meaningful-subfolder-name>/`. Design docs are worth keeping (the *why*). Implementation plans (step-by-step task lists) are not — delete them.
2. **Check doc updates:** `doc/Api.md` if endpoints changed, `doc/Skins.md` if skin behavior changed, `doc/Plugins.md` if events changed, `doc/Profiles.md` if profile handling changed, `doc/DeviceManagement.md` if device flows changed.

All three steps are required, not optional.

## Worktrees and local verification

- **A fresh worktree lacks the untracked bundled assets.** `assets/plugins/{dye2,shot-upload,dcamp,auto-flow-cal}.reaplugin`
  and `assets/bundled_skins` are listed in the tracked root `.gitignore`, so `flutter analyze` reports five
  `asset_directory_does_not_exist` warnings and `bundled_plugin_permissions_test.dart` fails (~34 cases)
  with or without your change. Acquire the pinned Auto Flow Calibration bundle with
  `python3 scripts/fetch_auto_flow_cal_plugin.py` (and run the other `scripts/fetch_*_plugin.sh`
  scripts for the remaining external bundles; `./flutter_with_commit.sh` also acquires the pinned
  Auto Flow Calibration bundle before a build or run). The other untracked assets can be copied from
  the main checkout; state any missing-baseline-assets failures explicitly in the PR.
- **A copied bundled bundle can be stale.** `assets/plugins/*.reaplugin` are unpacked bundles carrying their
  own version in `manifest.json`, so copying from a checkout that stopped updating them yields older plugin
  behaviour. `shot-upload` at `0.2.1` against tests expecting `0.2.4` fails two unlinked-serial cases in
  `test/plugins/shot_upload_reconciliation_test.dart`, and the same stale copy in the main checkout fails
  identically, so "fails on `main` too" is not proof of a baseline. Compare `manifest.json` versions against
  a worktree whose suite passes before declaring a baseline failure.
- **Debug builds need `android/app/debug.keystore`** (ignored by `android/.gitignore`). Copy it from the main
  checkout only if the worktree does not already have one, and never overwrite an existing keystore. Delete
  the file after verification only if you created that copy; leave any pre-existing keystore alone.
- **`scripts/sb-dev.sh` injects `--dart-define=simulate=1` unless you pass `--real`.** Simulate mode adds
  mock devices (`MockDe1`, `MockBengle`, `Mock Scale`, `DebugPort`, `SensorBasket`); their behaviour is not
  product behaviour and does not prove real-hardware behaviour. `MockDe1` supports hardware-free raw
  WebSocket smoke testing — see `.agents/skills/decent-app/scenarios/mock-de1-raw.md`.
- **Do not probe a request/response WebSocket with a one-shot client.** `websocat -n` and anything else
  that closes on stdin EOF can drop the request before delivery, leaving only server-push frames. Use a
  persistent client: connect, send, then read for a few seconds. A control probe proves nothing when the
  transport is broken.
- **Physical machines:** never connect to or write to one without explicit operator authorisation, and say
  which device you used in the PR.

## Hard Rules

- Genuinely opaque external IDs in adopted REST and WebSocket paths are
  encoded once by clients and decoded once with
  `decodeOpaquePathComponent`; host-assigned UUID resource IDs keep their
  existing route contracts. See `doc/AI_API_NOTES.md`.
- Never import 3rd-party BLE libraries (e.g. `universal_ble`) outside `lib/src/services/ble/`.
- All BLE operations use 128-bit UUID format.
- Scale write paths must catch `DeviceNotConnectedException` at the lowest-level write helper.
- Every persisted Drift schema change must include a migration test from the previous production schema/version using a real SQLite database or fixture; fresh-database tests alone are not sufficient. When the migration transforms or backfills data, assert representative data preservation/transformation too.
- Keep Flutter build and run flows non-interactive. Prefer `--dart-define=simulate=1` for smoke tests.
- Use prefixed imports for domain models that share names with Drift-generated code: `import '...shot_record.dart' as domain;` or `hide Workflow` on the database import.
- No emojis in comments or documentation.

## Code Style

- Do not add explanatory comments to new or substantially rewritten code; use clear names and small functions. Preserve existing comments and required notices.
- Put cross-device rationale and debugging history in the matching
  `doc/AI_*_NOTES.md` file. Put device-specific hardware and firmware
  constraints in `doc/device-notes/`.
- Prefer immutability when practical.
- Constructor dependency injection — no service locators.
- Stream subscriptions always cancelled in `dispose()`.

## Vocabulary

Use existing project terminology. Match the naming in `doc/` and the AI_* files. Examples: "ConnectionManager phases" not "connection lifecycle states", "transport abstraction" not "BLE wrapper", "simulated devices" not "mock hardware mode".

If your output contradicts documented architecture or conventions, surface it explicitly rather than silently overriding.

## Tracking

GitHub Issues on `decentespresso/decaid` is the canonical issue tracker. Use `gh issue` commands for triage, labeling, and closing.

**Triage labels** (used on `decentespresso/decaid`):

New issues automatically receive `needs-triage` as an inbox label, regardless of whether they come from an issue form, a bot, or another creation path. When evaluating an issue, remove `needs-triage` and apply the appropriate reviewed state below. Do not treat `needs-triage` as implementation readiness.

| Label | Meaning |
|-------|---------|
| `needs-triage` | New issue not yet evaluated by a maintainer |
| `needs-info` | Reviewed; waiting on reporter for more information |
| `needs-refinement` | Reviewed; product or engineering decisions are still needed |
| `ready-for-agent` | Reviewed and fully specified, ready for an AFK agent |
| `ready-for-human` | Reviewed; requires human implementation |
| `wontfix` | Reviewed; will not be actioned (close as not planned when appropriate) |

## Deep References

- Fast file routing: `doc/AI_REPO_MAP.md`.
- Plugin authoring and accepted host contracts: `doc/Plugins.md`.
- BLE footguns, transport threading, connection lifecycle: `doc/AI_BLE_NOTES.md`.
- Device-specific hardware, protocols, and firmware behavior: `doc/device-notes/`.
- Build, flash, simulate, platform quirks: `doc/AI_BUILD_NOTES.md`.
- REST/WS API contracts and compat: `doc/AI_API_NOTES.md`.
- Drift DB schema, migrations, SharedPreferences: `doc/AI_STORAGE_NOTES.md`.
- Debugging patterns and BLE errors: `doc/AI_DEBUG_NOTES.md`.
- Test tiers, widget patterns, mock helpers: `doc/AI_TESTING_NOTES.md`.
- Bundled plugin logic (not host API/permissions — that's `doc/Plugins.md`): `doc/AI_PLUGINS_NOTES.md`.
- Full project docs: `doc/Api.md`, `doc/Skins.md`, `doc/Plugins.md`, `doc/Profiles.md`, `doc/DeviceManagement.md`, `doc/RELEASE.md`.
- Contributing: `CONTRIBUTING.md`.
- API usage and runtime scenarios: `.agents/skills/decent-app/SKILL.md` (drive a running instance through REST/WebSocket). A code change that needs runtime verification uses both skills: `decent-dev` for the development loop, `decent-app` for the runtime procedure.
- Dev-loop gotchas: `.agents/skills/decent-dev/SKILL.md` (gate, formatting policy, worktrees, tablet).
- API specs: `assets/api/rest_v1.yml`, `assets/api/websocket_v1.yml`.
- Archived design docs: `doc/plans/archive/` (the *why* behind shipped features).
- Knowledge graph: `code-review-graph` MCP tools. Use `rg` or direct file reads for exact names, paths, and one-hop lookups. Use the graph for multi-hop impact analysis, callers-of-callers, affected flows, architectural exploration, and test reachability.

## Naming Reference

For auxiliary scale work, `ScaleController` owns the single primary scale and
shot-facing behavior. `AuxiliaryScaleRegistry` owns runtime-only auxiliary
sessions; API handlers may address either role by ID, but auxiliary sessions
must not alter `preferredScaleId`, shot sequencing, or legacy singular routes.

| Layer | Value |
|-------|-------|
| User-facing name | **Decaid** |
| Dart package name | `reaprime` |
| Plugin file extension | `.reaplugin` |
| Bundle ID | `net.tadel.reaprime` |
| Database name | `streamline_bridge` |
| GitHub repo | `decentespresso/decaid` |

**Decaid** combines "decade" and "Decent aide." The name marks ten years since the original `de1app` repository's first commit on May 14, 2016. Preserve `Decent.app` and ReaPrime where they are historical or internal identifiers.

## Don't

- Don't push directly to `main`. Use PRs.
- Don't import BLE libraries outside the transport layer.
- Don't create new Drift tables without a schema version bump + migration.
- Don't add API endpoints without updating the OpenAPI/AsyncAPI spec in the same commit.
- Don't add new global state without a clear ownership boundary.
- Don't `--amend` or force-push on `main`.
- Don't launch headless Chrome by hand. Run probes through `scripts/headless-chrome.sh run -- <command>` using its owned `CHROME_PROFILE` (Playwright: `launchPersistentContext`), and retain explicit close in `finally`. Recipe: `.agents/skills/decent-app/verification.md` → "Driving a browser". Recover managed leftovers with `scripts/headless-chrome.sh sweep`.
- Don't create `CONTEXT.md` or `doc/adr/` — `AGENTS.md` + `doc/` are the equivalents.
