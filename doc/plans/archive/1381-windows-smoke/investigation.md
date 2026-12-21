# #1381 — Post-migration Windows development smoke investigation

Evidence-only G3 handoff for issue [#1381](https://github.com/decentespresso/decaid/issues/1381). This
report authorizes no product, workflow, or CI change and no merge. The operator scope replaces the
historical Server 2025 migration task; the migration itself is not re-opened or accepted here.

## G3 decision brief — #1381 Windows development smoke investigation

- **Decision:** **ready for review** — evidence-only report; no product or CI change and no merge authorization.
- **Why:** `failed` — job 156647768616 step 15 failed with `SMOKE_TIMEOUT ... did not exit within 60s`; 7 of 19 Windows 2025 development smoke runs failed (12 passed), while 4 release launches passed. Cause `unknown`: failures interleave with successes across SHAs, runner images, regions and cache states; no same-SHA retry exists. `unknown` — timeout diagnostics omit partial output. `not tested` — Windows launch/exit on macOS.
- **Next action:** Maintainer — decide whether to authorize a bounded Windows-side diagnostic capture before any smoke-helper change.
- **Confidence / limits:** Evidence at SHA `54541a4a8fcc`; Windows Actions logs only. No retry, timeout, failure-hiding, toolchain, CI or migration change; Windows 10/11 and release launch behaviour are not established here.
- **Details:** this report, Layer 2 below.

<details>
<summary>Layer 2 — G3 technical evidence</summary>

### Scope and risk

- Delivery: documentation-only (L0) evidence report about an L3 native Windows launch/exit smoke surface.
- Issue [#1381](https://github.com/decentespresso/decaid/issues/1381) is still `OPEN` with `ready-for-agent`; its
  body and discussion were read (0 comments).
- Historical non-goals remain verbatim: *"Out of scope: broader Flutter/SDK upgrades, changing supported
  Windows versions or architectures, changes to signing or distribution format, unrelated plugin upgrades,
  application features, storage/API/skin/plugin contract changes, and publishing a production release."*
- Support and gate preserved: no retries, no timeout inflation, no hidden failures, no SDK/toolchain change,
  no migration work, no new CI, no product or CI fix. macOS cannot prove Windows launch or exit.
- The only repository change for this handoff is this file. Private raw captures remain outside Git.

### Verification fingerprint

- Repository `decentespresso/decaid`; local branch `agent/issue-1381`, base and inspected head
  `54541a4a8fcc3b5d37651bc0d09b3888978e7008` (`origin/main`).
- Environment: macOS review host; Windows evidence comes only from GitHub Actions job logs and metadata,
  read with read-only `gh` GET calls. No Windows execution, no CI dispatch, no PR or issue edit, no physical
  device and no other worktree were used.
- Primary failure: [Development build run 50763306395, job 156647768616](https://github.com/decentespresso/decaid/actions/runs/50763306395/job/156647768616)
  (`push`, `main`, SHA above, run attempt 1, created `2026-12-21T08:47:15Z`, completed `2026-12-21T08:59:35Z`).

### Acceptance matrix

| Operative criterion | Status | Evidence |
| --- | --- | --- |
| Read Actions 50763306395 job 156647768616 and compare multiple prior successes/failures, same-SHA attempts if available | verified | Primary job read; 19 Windows 2025 development smoke runs (17 push, 2 branch dispatch), 4 Windows 2025 release launches, and Windows 2022 release baseline compared. No same-SHA retry exists: `attempts/2` is 404 and every development run since 2026-12-16 has `run_attempt=1`. |
| Capture runner/image, timings, startup, print-storage-paths, shutdown, exit diagnostics, packaging/CRT and infrastructure evidence | verified | Runner image/version/OS/region, step timings, toolchain, build/env markers, release CRT selection and copied DLLs captured below. Gaps: timeout logs omit partial stdout/stderr and process exit status; failing archive was not uploaded or hashed. |
| Discriminate infrastructure vs flaky gate vs application regression; test counterevidence | verified | Hypotheses and counterevidence table below. Discrimination performed; root cause remains `unknown` because the helper hides the hang stage and no same-binary retry exists. |
| Deliver an evidence report with run citations, repro/tests, limits and draft follow-up even if inconclusive | verified | This report includes cited runs, commands, fixture tests, limits and draft follow-up. The candidate-bound G4 verdict is recorded separately in the local lane closeout. |
| Preserve support/gate: no retries, timeout inflation, hiding failures, SDK/toolchain changes or migration work; macOS cannot prove Windows launch/exit; no new CI | verified | Docs-only diff; no helper/workflow/toolchain edit; read-only `gh` calls; `python3 -m unittest tool.ci.test_windows` passed; Windows launch/exit and Windows 10/11 declared not tested here. |
| Root-cause isolation of the intermittent timeout | not tested | No stage output or process state exists in timeout logs; local host fixture behaviour (below) shows silent and flushed-then-hung processes are indistinguishable to this diagnostic. No authorized Windows-side rerun or partial-output capture was available. |

### Primary failure — run 50763306395, job 156647768616

- Runner label `windows-2025`; actual runner `GitHub Actions 1000022449`; OS `Microsoft Windows Server 2025`
  `10.0.26100` Datacenter; image `windows-2025-vs2026`, version `20261213.340.1`; region `eastus2`; runner
  version `2.338.2`; Hosted Compute Agent `20261207.648` (commit `28fb6ac5947595b6550f32bd231881ac121b6eb5`).
  Image details: [windows-2025-vs2026 / 20261213.340](https://github.com/actions/runner-images/releases/tag/win25-vs2026%2F20261213.340).
- Job started `2026-12-21T08:47:17Z`, completed `08:59:34Z` (12m17s). Build step 11 succeeded
  `08:49:27Z`–`08:58:26Z` (539s) and printed `Built build\windows\x64\runner\Release\Decaid.exe`.
- Step 15 `Verify Windows archive clean extraction and launch` ran `08:58:29Z`–`08:59:30Z` (61s) and
  failed with exit code 1. Its command extracted to
  `D:\a\_temp\windows-develop-extract-50763306395-1` and ran
  `python scripts/ci/package_windows.py verify --mode development --extracted-dir "$extract" --timeout 60`
  (`.github/workflows/develop-builds.yml` lines 536–545). Output:
  `CLEAN_EXTRACTION_DIR=D:\a\_temp\windows-develop-extract-50763306395-1` followed by
  `FAIL: SMOKE_TIMEOUT: D:\a\_temp\windows-develop-extract-50763306395-1\Decaid.exe did not exit within 60s`.
- Step 12 (failed-build metadata) was skipped because the build succeeded; steps 16 (archive SHA-256) and
  17 (upload artifact) were skipped after the smoke failure, so the failing ZIP was never hashed or
  uploaded.
- All five other jobs in the same run succeeded: build-macos 156647768853, Build for Raspberry Pi 156647769010,
  build-android 156647769123, build-ios 156647769181, build-linux 156647769198.
- This is a timeout in Python's process-and-output wait. `subprocess.run` attempts to kill and reap the
  child on timeout; the log does not independently show process state or kill outcome. No Decaid exit
  code, crash signature, stdout, stderr, or stage marker was published. The step's exit code 1 is the
  helper's, not Decaid's.
- Job cleanup logged `Terminate orphan process: pid (948) (vctip)`. The same `vctip` cleanup appears in
  successful runs too (for example success job 156124173849, pid 2076), so it is not discriminative.

### Comparative Actions evidence

Windows 2025 development runs that reached the smoke step (17 push-to-main runs from 2026-12-16 to 2026-12-21
plus 2 branch `workflow_dispatch` runs on 2026-12-16). Outcome is the `build-windows` job result; overall-run
differences are noted. Every failure is `SMOKE_TIMEOUT` at the smoke step; every success is `SMOKE_OK` exit 0
with all seven storage-path lines.

| Run | SHA | Outcome | Image version | Compiler | Cache | Verify step |
| --- | --- | --- | --- | --- | --- | --- |
| [49817480422](https://github.com/decentespresso/decaid/actions/runs/49817480422) | 0f7ee91d64c8 | pass (overall run failed: build-macos/ios cancelled) | 20261213.340.1 | 19.52.37032.0 | warm-up (pub missing) | 4s |
| [49988865612](https://github.com/decentespresso/decaid/actions/runs/49988865612) | f62120aa3b9d | fail | 20261207.335.1 | 19.52.37029.0 | hit | 61s |
| [49989855556](https://github.com/decentespresso/decaid/actions/runs/49989855556) | 2280499982b0 | pass | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50004979145](https://github.com/decentespresso/decaid/actions/runs/50004979145) | f01de0587326 | fail | 20261213.340.1 | 19.52.37032.0 | hit | 62s |
| [50022319322](https://github.com/decentespresso/decaid/actions/runs/50022319322) | a52ee9727c44 | fail | 20261207.335.1 | 19.52.37029.0 | hit | 61s |
| [50032959244](https://github.com/decentespresso/decaid/actions/runs/50032959244) | 2df9ef48c97b | pass (overall run failed: build-macos cancelled) | 20261207.335.1 | 19.52.37029.0 | warm-up (pub missing) | 3s |
| [50160203682](https://github.com/decentespresso/decaid/actions/runs/50160203682) | 001d8e508ede | pass | 20261213.340.1 | 19.52.37032.0 | hit | 2s |
| [50240032666](https://github.com/decentespresso/decaid/actions/runs/50240032666) | 12f8e7320a1c | pass | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50398394307](https://github.com/decentespresso/decaid/actions/runs/50398394307) | 866438ff6753 | pass | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50452427978](https://github.com/decentespresso/decaid/actions/runs/50452427978) | bed259dbc9a8 | pass | 20261213.340.1 | 19.52.37032.0 | hit | 2s |
| [50461600420](https://github.com/decentespresso/decaid/actions/runs/50461600420) | 549d6bd96aab | pass | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50486326222](https://github.com/decentespresso/decaid/actions/runs/50486326222) | 875f8e21d604 | fail | 20261213.340.1 | 19.52.37032.0 | hit | 61s |
| [50595925757](https://github.com/decentespresso/decaid/actions/runs/50595925757) | 7bb7b483c065 | pass (overall run failed: build-macos) | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50597312620](https://github.com/decentespresso/decaid/actions/runs/50597312620) | 62b22e5344aa | pass | 20261213.340.1 | 19.52.37032.0 | hit | 3s |
| [50648602008](https://github.com/decentespresso/decaid/actions/runs/50648602008) | 6a40f5931596 | fail | 20261213.340.1 | 19.52.37032.0 | warm-up (both missing) | 61s |
| [50760535069](https://github.com/decentespresso/decaid/actions/runs/50760535069) | 7d8c4c7615eb | fail | 20261213.340.1 | 19.52.37032.0 | warm-up (both missing) | 61s |
| [50763306395](https://github.com/decentespresso/decaid/actions/runs/50763306395) | 54541a4a8fcc | fail | 20261213.340.1 | 19.52.37032.0 | warm-up (both missing) | 61s |
| [49779778282](https://github.com/decentespresso/decaid/actions/runs/49779778282/job/153359713874) (dispatch) | f746acb439fb | pass | 20261207.335.1 | 19.52.37029.0 | warm-up (both missing) | 3s, 11:07:25Z–11:07:28Z |
| [49807854567](https://github.com/decentespresso/decaid/actions/runs/49807854567/job/153456703962) (dispatch) | 01b49d6b75a6 | pass | 20261207.335.1 | 19.52.37029.0 | hit | 3s, 13:42:21Z–13:42:24Z |

- Runner regions in the same sample: failures occurred in `centralus`, `eastus`, `eastus2`, `westus`,
  `westus2`; successes in `centralus`, `eastus2`, `eastus3`, `northcentralus`, `westus`, `westus2`,
  `westus3`. Four regions overlap. The `eastus` development sample contains one failure and no pass;
  the nearby `eastus` PR check was build-only. The jobs report different ephemeral runner identities.
- Earlier Windows 2025 dispatch runs on branch `agent/issue-1381` at SHA `db7464384746` (run 49769122157
  and release run 49769121918, 2026-12-16T09:55Z) failed before the smoke at `Report Flutter setup`:
  `FAIL: FLUTTER_VERSION_INVALID: cannot read ...\decaid-flutter-version.json: Expecting value: line 1
  column 1 (char 0)`. That is the separately fixed setup issue in commit `b3b6c7e6`; it is not a smoke
  failure and is excluded from the 19-run denominator.
- Windows 2022 development runs (for example 49749497860, 49812843064) had no launch smoke step: the
  pre-migration workflow only created and uploaded the ZIP. Their passing history is not a smoke baseline.
- Windows 2022 release runs did run an inline launch smoke (since `c9ddcde9`, PowerShell
  `Start-Process ... --print-storage-paths` with `WaitForExit(60000)`). Sampled release runs 48083133863,
  48579243767, 48640596733, 48732939091 (log shows image `windows-2022`, version `20261129.381.1`) and
  49373570949 all have successful `build-windows` jobs.

Windows 2025 release launches (release mode requires app-local runtime DLLs and runs the same 60s helper):

| Run | SHA | Outcome | Image version | Compiler | Verify step |
| --- | --- | --- | --- | --- | --- |
| [49782950738](https://github.com/decentespresso/decaid/actions/runs/49782950738/job/153374406138) | f746acb439fb | pass | 20261207.335.1 | 19.52.37029.0 | 3s, 11:43:53Z–11:43:56Z |
| [49810667491](https://github.com/decentespresso/decaid/actions/runs/49810667491/job/153466640964) attempts 1/2 | 01b49d6b75a6 | pass, counted once | 20261207.335.1 | 19.52.37029.0 | 3s, 13:59:37Z–13:59:40Z |
| [50166585398](https://github.com/decentespresso/decaid/actions/runs/50166585398/job/154703382219) | 001d8e508ede | pass | 20261213.340.1 | 19.52.37032.0 | 3s, 22:08:46Z–22:08:49Z |
| [50243208730](https://github.com/decentespresso/decaid/actions/runs/50243208730/job/154960573137) | 12f8e7320a1c | pass | 20261213.340.1 | 19.52.37032.0 | 3s, 07:06:23Z–07:06:26Z |

Release detail: run 49810667491 attempt 1 overall failed with build-ios cancelled; its build-windows job
succeeded. Attempt 2's build-windows job metadata starts and ends at the same timestamps as attempt 1,
its downloaded log is byte-identical (same SHA-256, extract directory suffix `-1`), so it is one execution,
not two independent launches. Run 50166585398 produced `decaid-windows-x64-v0.9.6-beta.1.zip` with
SHA-256 `d7552e200202684f967b41c1732e24fb78241c7ebf31ff4f7589f6172fee26f8`; run 49810667491 produced
`decaid-windows-x64-v0.0.0-dryrun.zip` with SHA-256
`aeeebb45b8af386a82e42eaaa7548099728e1e48f17c7e0a36f9ff789a6375c5`. Both logged `SMOKE_OK=... exit=0`.

### Runner, toolchain, packaging and CRT evidence

- Primary failing build toolchain (same values in passing builds): Flutter `3.47.9`; CMake `4.3.1`;
  generator `Visual Studio 18 2026`; instance `C:\Program Files\Microsoft Visual Studio\18\Enterprise`;
  toolset `14.52.37025`; `cl.exe` `19.52.37032.0`. Image `20261207.335.1` builds used `cl.exe`
  `19.52.37029.0` with the same toolset. Both outcome classes occur on both image/compiler versions.
- Primary job resolved hosted `flutter_inappwebview_windows` 0.7.0-beta.3 and
  `permission_handler_windows` 0.2.3. All failing builds fetched all five inputs (`FETCH_CHAIN=...` for dye2, shot-upload, dcamp,
  auto-flow-cal manifests and bundled skins) and succeeded at build. Flutter/pub cache state does not
  separate outcomes: failures occur with cache hit (49988865612, 50004979145, 50022319322, 50486326222) and
  with warm-up/missing cache (50648602008, 50760535069, 50763306395); passes include both too.
- Development packaging is not a CRT test. `prepare --mode development` logs `CMAKE_*` then returns before
  `select_runtime_crt` (`scripts/ci/package_windows.py` lines 372–390); `verify --mode development` requires
  `Decaid.exe`, `flutter_windows.dll` and `data`, not the runtime DLLs. Development smoke results therefore
  must not be extrapolated to release CRT packaging.
- Release packaging on Windows 2025 did exercise CRT selection: logs (for example runs 50166585398 and
  50243208730) show `SELECTED_VS_PLATFORM_TOOLSET=v145`,
  `SELECTED_MSVC_TOOLSET=14.52.37025`, `SELECTED_VS_CRT=...\VC\Redist\MSVC\14.52.37025\x64\Microsoft.VC145.CRT`
  and `COPIED_RUNTIME_DLL=...` for 10 DLLs. `verify --mode release` requires `msvcp140.dll` and
  `vcruntime140.dll` by name, checks the x64 PE architecture of the executable and DLLs present,
  and passed in all four observed release launches.
- Build warnings in the failing job were limited to pre-existing `flutter_inappwebview_windows` CMake policy
  and MSVC C4244/C4458 warnings; the build itself succeeded in 539s. No native compile failure is evidence
  here.
- Infrastructure comparator: [`Windows ZIP and cold Flutter setup` job 156633915288](https://github.com/decentespresso/decaid/actions/runs/50758506062/job/156633915288)
  succeeded on `windows-2025` image `20261213.340.1` in `eastus` at `2026-12-21T08:20:52Z`–`08:36:10Z`,
  minutes before the failing runs and overlapping run 50760535069's build phase. It built the real Windows
  release app with the same VS 18 Enterprise toolset/compiler and fetched all inputs. Job 156599595425
  succeeded on the same image at `07:07:01Z`–`07:23:19Z`; jobs 156276970359 (`2026-12-20T15:48:43Z`–`16:02:00Z`)
  and 156263996756 (`15:10:33Z`–`15:21:11Z`) succeeded immediately before failure run 50648602008
  (`16:11:58Z` start). These PR-check jobs do not launch `Decaid.exe`; their `SMOKE_OK` lines come from
  `tool/ci/test_windows.py` Python fixtures, not from the application.

### Startup, `--print-storage-paths` and exit diagnostics

- Application sequence on Windows: `main()` calls `WidgetsFlutterBinding.ensureInitialized()`, then
  `initializeWindowsPreferences()`, parses CLI arguments, and for `--print-storage-paths` calls
  `_printStoragePaths()`, which writes the seven paths, flushes stdout and calls `exit(0)`
  (`lib/main.dart` lines 263–272, 455–468). In native startup, `wWinMain` passes the command line to the
  Flutter project and creates the window; `FlutterWindow::OnCreate` creates the Flutter view/engine
  and calls `RegisterPlugins` (`windows/runner/main.cpp` lines 8–27 and `windows/runner/flutter_window.cpp`
  lines 19–31). The runner includes `screen_brightness_windows` 2.1.2. The logs show a monitor-brightness
  warning on successful runs; they do not establish the Windows monitor state or implicate the plugin
  in the timeouts.
- Successful runs (all 12 Windows 2025 development passes and all 4 release launches) captured:
  `SMOKE_OUTPUT=Problem getting monitor brightness`; then all seven path lines (`support`, `hive`, `drift`,
  `logs`, `plugins`, `webUi`, `temp`); `SMOKE_STDERR=[IMPORTANT:...embedder_surface_gl_impeller.cc(126)]
  Using the Impeller rendering backend (OpenGLESSDF).`; and `SMOKE_OK=... --print-storage-paths exit=0`.
  Successful verify steps took 2–4s in development and 3s in the four release observations, from
  Actions step start to completion (including ZIP extraction and tree validation). No successful run
  approached the deadline. The timeout censors later completion, so it cannot exclude unusually slow
  startup or exit in the failed jobs.
- These success markers show the smoke reached Dart, passed Windows preferences initialization and path
  resolution, then returned exit 0. They do not prove dashboard launch or graceful interactive shutdown.
  Failure logs show no child markers:
  `scripts/ci/package_windows.py` `_run_process` (lines 414–420) catches `TimeoutExpired` and raises
  `PackagingError("SMOKE_TIMEOUT: ...")` without printing the captured partial stdout/stderr. Marker absence
  on failure is therefore not evidence that startup stopped early or never printed the monitor-brightness
  line.
- `SMOKE_TIMEOUT` is a negative diagnostic only: the helper did not complete its wait for the executable
  and its redirected output within the 60s bound. It does not establish whether the child was still
  running or whether output capture itself stalled. It does not prove nonzero exit, crash, or permanent
  hang. Failure logs have no Decaid exit code; success logs have an observed exit 0.
- Local macOS host probe of the same helper core (not a Windows launch proof): feeding `_run_process` a
  Python child that prints and flushes then sleeps, versus one that sleeps silently, produced the identical
  outward message `SMOKE_TIMEOUT: <python> did not exit within 0.5s`; the finite control returned exit 0
  with captured stdout. Underlying `TimeoutExpired.output` was present for the flushed child and `None`
  for the silent child, but the helper discards it. The existing fixture test
  `SmokeTest.test_smoke_rejects_nonzero_exit_and_timeout` covers timeout rejection with a sleeping Python
  fixture; it does not distinguish hang stages.

### Hypotheses and counterevidence

| Hypothesis | Assessment | Evidence |
| --- | --- | --- |
| Single bad runner image version or compiler patch | not supported as sole cause | Image `20261207.335.1` (compiler 19.52.37029.0) and `20261213.340.1` (19.52.37032.0) each have both failures and successes; same toolset `14.52.37025` and CMake `4.3.1` across outcomes. |
| Broad regional or runner outage | not supported; residual VM-local fault not excluded | Failures and successes share regions; other five jobs in run 50763306395 succeeded; healthy Windows builds succeeded nearby; different worker IDs. No same-SHA rerun tests a different host. |
| Toolchain, CRT, plugin-fetch or cache regression | not supported for this step | Same tools/inputs across outcomes; dev mode skips CRT copy/validation; cache hit and cold/missing both fail and pass; all five plugin/bundled inputs present in every failing log. |
| Deterministic application regression from a code change | not supported; intermittent app/OS interaction not excluded | Failures and successes alternate across many SHAs before/after each other. Smoke-path code (`develop-builds.yml`, `package_windows.py`, `windows/`, CLI args, early `main.dart` paths) is unchanged across post-migration Windows 2025 runs; the only `lib/main.dart` change in that range (`07e84600`) adds a `shotsImported` callback in `startDecaidNormalServices`, outside the `--print-storage-paths` exit path. Between success `62b22e53` and failing `54541a4a`, `pubspec.lock`/`pubspec.yaml` changed (universal_ble Git ref), so binaries are not asserted identical. |
| Harness timeout boundary fails slow-but-healthy startup | not supported by the pass timings; not ruled out for failed runs | Successful development steps finish in 2–4s with complete markers and exit 0; failed steps reach the 60s timeout (step 61–62s), which censors completion. The timeout message cannot distinguish silent from flushed-then-hung children. |
| Development smoke proves release/CRT or Windows 10/11 behaviour | rejected | Dev mode skips CRT copy and runtime-DLL validation; release mode and Windows 10/11 OS execution are separate, and Windows 10/11 was not tested. macOS cannot prove Windows launch/exit. |

Residual plausible causes not discriminated by available evidence: a transient block during native startup
before Dart output (engine/plugin registration, including the headless monitor query), preferences/path
resolution, output capture, process termination, or a runner-VM execution stall. None is proven here.

### Limits and unknowns

- No same-SHA rerun exists: every Development build run since 2026-12-16 has `run_attempt=1`; run
  50763306395 `attempts/2` returns 404; SHA `54541a4a` has only run 50763306395 across events. A release
  attempt pair exists only for run 49810667491 and shares one byte-identical log.
- Timeout diagnostics omit partial stdout/stderr, process exit status and the stage where the process was
  blocked. Failing development ZIP artifacts were skipped (no hash, no upload), so binary inspection and
  same-artifact manual runs are unavailable.
- Failures were observed only after the migration added the launch smoke to the development job; Windows
  2022 development history cannot say whether the same intermittent hang existed unobserved.
- Windows 2025 evidence is from cited hosted Actions jobs on 2026-12-16 to 2026-12-21; the separate
  Windows 2022 release comparators predate that window. Hosted runner images change and logs expire.
  Release logs cover release mode, not development binaries; neither covers Windows 10/11 execution.
- Issue discussion contained no comments; no maintainer decision on a diagnostic follow-up exists yet.

### Draft follow-up

No fix is proposed until the cause is demonstrated. Preserve all gates: no retries, no timeout increase, no
suppressed/unreported smoke failures, no SDK/toolchain change, no new CI, no migration work.

1. Maintainer decision: authorize or reject a bounded, separate diagnostics task that makes the existing
   smoke helper surface its already-captured partial stdout/stderr and observed process state on
   `SMOKE_TIMEOUT`, without changing the 60s bound, pass/fail criteria, or retry behaviour; cover both
   flushed-then-hang and silent-hang fixtures test-first (red then green).
2. If helper diagnostics are not authorized, obtain an authorized manual Windows execution of an existing
   archived artifact with live console output to identify the hang stage; this is outside this lane and
   requires explicit operator approval and a Windows environment.
3. Only after a stage is evidenced, propose the minimal fix in accepted scope with test-first red→green,
   preserving Windows x64/10/11 compatibility, app-local CRT packaging and the documented Windows 2022
   rollback; re-verify release and development paths separately.

### Reproduction and checks

Read-only evidence collection (run from repo root):

```bash
gh run view 50763306395 --json databaseId,name,status,conclusion,headSha,headBranch,event,attempt,createdAt,updatedAt,url
gh api repos/decentespresso/decaid/actions/runs/50763306395/jobs --paginate
gh api --allow-escape-sequences repos/decentespresso/decaid/actions/jobs/156647768616/logs
gh api "repos/decentespresso/decaid/actions/runs?head_sha=54541a4a8fcc3b5d37651bc0d09b3888978e7008&per_page=50"
gh api repos/decentespresso/decaid/actions/runs/50763306395/attempts/2   # 404 Not Found: no second attempt
gh api "repos/decentespresso/decaid/actions/runs/50597312620/jobs" --paginate
# Dispatch/release timings: GET /actions/jobs for each cited job, then inspect .steps.
gh api repos/decentespresso/decaid/actions/jobs/153359713874 --jq '.steps[] | select(.name | test("clean extraction";"i")) | [.name,.started_at,.completed_at]'
git rev-parse HEAD && git status --short
python3 -m unittest tool.ci.test_windows
```

Observed results:

- `python3 -m unittest tool.ci.test_windows` (macOS): `Ran 32 tests in 4.005s` — `OK (skipped=2)`; exit 0.
  Skipped: `test_query_vcvars_runs_real_cmd_fixture_in_path_with_spaces` (`requires Windows cmd.exe`) and
  `test_windows_paths_normalize_case_and_separators` (`Windows path semantics`).
- Local helper probe (macOS, not Windows launch proof): flushed-then-hang and silent-hang children each
  produced `SMOKE_TIMEOUT: ... did not exit within 0.5s` with identical message shape; finite control
  returned exit 0 with captured stdout; underlying `TimeoutExpired.output` differed (`b'X\n'` vs `None`).
- `git diff --name-only 62b22e5344aa868d5c8681b74cb0a345a8e09f92 54541a4a8fcc3b5d37651bc0d09b3888978e7008`
  shows no changes to `.github/workflows/develop-builds.yml`, `scripts/ci/package_windows.py`, `windows/`,
  `lib/src/cli/cli_args.dart` or `tool/ci/test_windows.py`; `pubspec.lock` and `pubspec.yaml` changed.
- Diff scope for this handoff: this documentation file only; no tracked source, workflow, test or plan
  file was modified.

</details>
