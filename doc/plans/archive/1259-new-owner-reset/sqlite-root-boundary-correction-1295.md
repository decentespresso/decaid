# SQLite root boundary correction (#1295): one validated root spelling

Status: worker correction for [#1295](https://github.com/decentespresso/decaid/issues/1295) on the
additive closed-database owner added for [#1259](https://github.com/decentespresso/decaid/issues/1259).
Local change only: no production caller, no reset enablement, no schema/migration/startup/normal
recovery change, and `DatabaseReset.run()` is byte-identical to its reviewed state. #1259 stays open
and destructive reset stays disabled.

This file carries the rationale, because repository policy keeps explanatory comments out of the
implementation and its tests.

## Defect

`DatabaseReset.resetOwnedDatabase` passed the caller's `root` string straight to
`FileSystemEntity.type(..., followLinks: false)`, `Directory(root).list(followLinks: false)` and to
`p.join(root, ...)` for the quarantine slot. On POSIX a raw `..` component is resolved by the kernel
*after* the component before it, so a spelling like `<root>/link/..` names the parent of the link
target and not the parent of `<root>`. The root lookup then legitimately reports a directory, and
every derived child path (owned names, quarantine directory, verification listing) describes a
directory outside the boundary the caller meant to own. The same spelling also made the reported
`removedPaths` differ from the caller's own spelling (`appdata-2//streamline_bridge.sqlite`), because
path construction and enumeration disagreed about the boundary.

## Contract applied (coordinated with #1296)

- One directory boundary is chosen from the **raw platform path spelling** before the root lookup and
  before any child path is derived.
- Any raw `..` component is refused as `rootTraversalComponent`. Nothing resolves, canonicalises or
  normalises the spelling first, so a `..` that would cross a link cannot become invisible; in
  particular `Directory.absolute`/`normalize` are never consulted before the rejection.
- Harmless suffixes are peeled: trailing platform separators and terminal `.` components. A
  style-derived root floor preserves filesystem/volume roots such as `/`, `//`, `C:\` and UNC share
  roots without reconstructing the caller's spelling.
- The resulting terminal root entity is inspected non-followingly and refused as `rootIsLink`,
  `rootMissing` or `rootNotDirectory`; a terminal link is never resolved into authorization.
- That one validated spelling is used for the root lookup, the root enumeration, quarantine
  construction, every rename/delete source and destination, and the final absence verification.
- Every root rejection happens before child entries are listed and before any database or sidecar
  path is touched. The database-file-name contract is still checked first, and it is pure.
- Everything else is preserved: exact-owned-name deletion only, legacy-quarantine refusal, unrelated
  sibling isolation, `refused`/`incomplete`/`reset`/`alreadyClean` statuses, and the restoration
  controls.

### Implementation

The boundary contract is one callable pure parser: `DatabaseReset.validatedRootBoundary(
String root, {p.Style? style})`, annotated `@visibleForTesting`, returning a record of either the
validated `spelling` or a `DatabaseOwnerResetFailure` (so callers can distinguish valid and invalid
results). `resetOwnedDatabase(root: ...)` calls it with the **host style only**; there is no style
override on the reset entry point, no filesystem IO in the parser and no test-only hook in the
production path.

The parser does not use `p.split`, `p.join`, `p.joinAll`, `normalize` or `absolute` at all:

- **Raw parent scan first.** The raw spelling is split on the style's separator set before anything
  else - `[\\/]` for Windows style, `/` otherwise - and any component exactly `..` is refused. A
  second Windows-only test refuses `^[A-Za-z]:\.\.$`, i.e. the drive-relative `C:..` whose parent
  component has no separator of its own. Because the scan is a plain separator split, a `..` in a
  UNC server or share slot (`\\server\..\share`, `\\..\share`, `\\server\share\..`) and a
  `..` behind a device prefix (`\\?\C:\..\x`) cannot hide inside a grouped root component, which
  `WindowsStyle.rootLength` would otherwise absorb.
- **Original spelling preserved.** The returned boundary is the caller's own string with harmless
  *suffixes* removed by string surgery, never reconstructed from parsed parts, so separators the
  caller wrote keep their spelling (`C:/Users/app/` stays forward-slashed) and the reported paths
  agree with the caller's spelling.
- **Style-derived root floor.** Peeling stops at a floor computed from the raw prefix: the leading
  separator run for POSIX/URL style (`/` stays `/`, `//` stays `//`), and for Windows style a single
  leading separator, `C:`/`C:\`, the `\\server\share` UNC root, or a device prefix (`\\?\`,
  `\\.\`) followed by a drive or `UNC\server\share` root. Only trailing separators and terminal `.`
  components are peeled, and never below that floor or down to an empty spelling.
- **POSIX backslash is a literal.** On POSIX/URL style a backslash is not a separator, so `a\..\b`
  and `C:..` are ordinary names and are accepted unchanged; the drive-relative rule is
  Windows-style only.

No new shared helper and no separate test-side reimplementation of the algorithm were added; the
tests call the same annotated method the reset path calls.

## Tests

`test/unit/services/storage/database_new_owner_reset_test.dart` has 44 cases (the pre-existing 32 plus
twelve added by this correction; the pre-existing ASCII case-variant case is host-skipped on this
case-insensitive macOS runner and the two linked variants are POSIX-gated, so this host runs 43 of
them). The focused selection with the unchanged `database_recovery_test.dart` is 49 cases, 48 passing
and 1 host-skipped.

### Pure parser cases (no filesystem, no timing)

Group `root boundary parser`, five cases, all calling `DatabaseReset.validatedRootBoundary` directly
with an explicit style so Windows semantics are exercised on a macOS host as pure strings:

- `raw Windows parent components are refused`: fourteen spellings, each expected to produce no
  spelling and `rootTraversalComponent` - `C:..`, `C:../x`, `C:..\x`, `C:/..`, `C:\a\..\b`,
  mixed-separator `C:/a\..\b` and `\a/..\b`, `..\a`, `C:a\..\b`, UNC `..` in the server slot
  (`\\server\..\share`, `\\..\share\x`), in the share slot (`\\server\share\..\x`) and at the
  end (`\\server\share\a\..`), plus `\\?\C:\..\x`.
- `ordinary Windows roots and harmless suffixes are preserved`: `C:\`, `C:`, `C:\Users\app\`,
  `C:\Users\app\.`, mixed-separator `C:/Users/app/`, `\\server\share`, `\\server\share\`,
  `\\server\share\data\.`, `\\?\C:\` and `\\?\UNC\server\share\data` all come back with the exact
  expected spelling (this is the case that caught `p.joinAll` rewriting `C:/Users/app/` to
  `C:/Users\app`).
- `POSIX roots and literal backslashes are preserved`: `/`, `//`, `/a/b/`, `/a/b/.`, `/a/./b`,
  `appdata/`, `appdata/.`, `a\..\b`, `/a/b\..` and `C:..` (a literal POSIX name) are accepted and
  returned unchanged or suffix-trimmed as expected.
- `POSIX parent components are refused`: `..`, `../a`, `a/..`, `/..`, `/a/../b`, `/a/./../b`,
  `a/./..`.
- `the host default style names the same boundary as host style`: the default call and an explicit
  `p.Style.platform` call agree, and `appdata/` validates to `appdata`.

### Filesystem cases

- `refusals fail closed a raw parent component in the root spelling is refused`: nine spellings,
  every one of them prefixed with a per-test disposable temporary directory (relative spellings use
  `p.relative(temp.path)`, absolute spellings use `temp.path`), each containing a raw `..` component:
  `<temp>/inert-root/..`, `<temp>/..`, `<temp>/inert/./../inert-root`,
  `<temp>/inert/inert/../../inert-root`, `<temp>/inert-root/../` (trailing separator),
  `<temp>/inert-root/..` + separator + `.` (terminal dot), plus the absolute forms. All report
  `refused` with exactly `rootTraversalComponent`, no removal, no reclaim and no new or missing entry
  in the temporary directory. `<temp>/inert/./../inert-root` is the case a normalise-before-check
  implementation would misclassify as a missing root. Separators come from `p.separator`; a Windows
  branch additionally spells the two-component alternates with the platform's secondary separator.
- `refusals fail closed harmless suffix spellings name the same ordinary boundary`: for each of
  `''`, one and two `p.separator`s, separator + `.`, and separator + `.` + separator, on fresh
  disposable roots, the reset reports `reset`, one removed path spelled exactly as the caller's
  directory plus the file name, and an empty root afterwards. The case runs twice: with absolute
  spellings under the temporary directory and with relative spellings of a fixture created below the
  working directory under the gitignored `.dart_tool/` scratch area, so the accepted relative spelling
  contains no `..` (a `..`-bearing relative spelling is correctly refused and cannot be a positive
  case). This pins the validated spelling as the one used for enumeration and path construction
  without depending on the host's temporary directory being below the working directory. A Windows
  branch adds the secondary-separator suffixes.
- `refusals fail closed a traversal spelling beside a linked root is refused untouched` (POSIX only):
  a link to the owned root, plus `..`, plus a disposable outside directory. Both the link target and
  the outside directory are seeded with the database, `-wal`, `-shm`, `-journal` and an unrelated
  `notes.txt` canary. Four spellings (`<link>/../outside`, `<link>/./../outside`,
  `<link>/../outside` plus a trailing separator, and `<link>/..` + separator + `outside`) each report
  `rootTraversalComponent` with no removal or reclaim, and for every spelling the link is still a link
  to the same target and every byte and every entry name in both fixture directories is unchanged.
- `refusals fail closed a harmless suffix does not soften a linked root` (POSIX only): the spellings
  `<link>/`, `<link>/.`, `<link>//` and `<link>/./` all report `rootIsLink`, and the link target's
  database, `-wal`, `-shm`, `-journal` and unrelated canary are unchanged with the link identity
  intact. This pins the order of the contract - harmful-component rejection, harmless-suffix peeling,
  then a non-following terminal-entity inspection - so a suffix cannot make a link look like a
  directory. Like every other linked fixture here it is executed only against the guarded owner; the
  corresponding pre-fix classification is not measured in this lane.
- Negative control pair (below): the pure fabricated-classification probe and the pure ordinary
  positive control; the filesystem-level `an ordinary boundary is accepted beside a refused
  spelling` case is retained separately as a guarded positive.

No timing waits, no live paths, no production test hooks. All fixtures are disposable temporary
directories with inert canary bytes. The one relative positive fixture lives in a uniquely named
directory under the gitignored `.dart_tool/` scratch area below the working directory: that is what
lets its relative spelling contain no `..`, and it is a test scratch path, not an application path.
It is removed by the test teardown.

## Probe protocol

Guard value `root_traversal` for the existing test-only variable
`NEW_OWNER_RESET_PROBE_GUARD`; production code cannot see it. This is **lexical contract evidence
only**: it is not a filesystem bypass reproduction, and the guarded run merely asserts the contract
against a fabricated value, so it is not load-bearing proof of the production parser.

| Run | Command | Result |
|---|---|---|
| invariant | no guard, `--plain-name "a parent-component root spelling is not an ownership boundary"` | exit 0, refusal code asserted on the real parser for `C:..` (Windows style) |
| counterexample | `NEW_OWNER_RESET_PROBE_GUARD=root_traversal`, same name | exit 1, `NEGATIVE_CONTROL_FAILED:root_traversal` |
| control | `NEW_OWNER_RESET_PROBE_GUARD=root_traversal`, `--plain-name "an ordinary spelling is accepted by the host style parser"` | exit 0, `appdata/` still validates to `appdata` |

Both probe tests target `DatabaseReset.validatedRootBoundary` directly. The counterexample branch
fabricates the parser result `(spelling: null, failure: rootMissing)` and performs **zero filesystem
operations** and no reset call at all; the normal branch calls the real parser with an explicit
Windows style. Both branches then run the same assertion block - failure code and the absence of a
spelling - and the classification assertion carries the unique `NEGATIVE_CONTROL_FAILED:root_traversal`
marker, so the guarded run can only pass if the fabricated `rootMissing` equals the required
`rootTraversalComponent`. The control is a pure `appdata/` call, so it exercises the same parser with
no reset side effects. The counterexample deliberately does not execute a bypass: no linked pre-fix
fixture, no mutation-removes-the-check run and no destructive reproduction exists for this correction.
Receipts and raw logs are in the ignored `.lane/g4-p2-1295/` directory (`probe-root_traversal.json`,
`probe0-invariant.log`, `probe1-counterexample.log`, `probe0-control.log`,
`red-parser.log`, `green-parser.log`, `green-focused-parser-final.log`, `analyze-parser.log`).

## Red then green

Two reds exist and both are behavioural, not compile errors.

**Parser red (this correction pass).** The annotated helper was exposed with its previous
`p.split`/`p.joinAll` internals, and the pure parser cases were run before the parser was rewritten:

- `raw Windows parent components are refused` failed with `Expected: null / Actual: 'C:..'`: the
  split-based scan never saw the drive-relative parent component.
- `ordinary Windows roots and harmless suffixes are preserved` failed with
  `Expected: 'C:/Users/app' / Actual: 'C:/Users\app'`, i.e. `p.joinAll` rewrote the caller's own
  separator spelling while reconstructing the boundary.
- `POSIX roots and literal backslashes are preserved` failed with `Expected: '//' / Actual: '/'`:
  the split-based reconstruction collapsed a filesystem root the caller wrote exactly.

After the raw-separator parser replaced those internals, the same five cases passed, the focused
selection passed, format was idempotent and `flutter analyze --no-pub` reported no issues. Raw logs:
`red-parser.log`, `green-parser.log`, `green-focused-parser-final.log`, `analyze-parser.log`.

**Historical owner red (first correction pass).** Taken with the additive failure code present but
the guard absent:

- `refusals fail closed a raw parent component in the root spelling is refused` failed with
  `Expected: refused / Actual: alreadyClean` for the bare spelling `..`: the unguarded owner resolved
  the parent of the test process working directory, found no owned name and called it clean. That
  enumeration was read-only, found no owned name, reported `alreadyClean` and mutated nothing, but it
  did look outside a synthetic fixture - the spelling was an unprefixed `..`. The historical log
  `.lane/g4-p2-1295/red-focused.log` is preserved unchanged and the case is **not** repeated: no
  pre-fix rerun is authorized. Every traversal spelling in the current tests now begins with a
  per-test disposable temporary directory, and the current guarded suite refuses such spellings
  before resolving any component, so no name in the suite is resolved at all. That is a statement
  about the guarded behaviour, not a containment proof: `p.relative(temp.path)` itself can contribute
  parent-traversal components when the host temporary directory is not below the working directory,
  and an unguarded owner would still resolve the result. See
  `.lane/g4-p2-1295/red-evidence-disclosure.md`.
- `refusals fail closed harmless suffix spellings name the same ordinary boundary` failed with
  `appdata-2//streamline_bridge.sqlite` reported against the caller-visible
  `appdata-2/streamline_bridge.sqlite`, i.e. the pre-fix boundary spelling and the reported paths
  disagreed.

No linked fixture was executed against the pre-fix code, and the pre-fix code was not re-run after
any correction pass. The `green-focused*.log` receipts from the earlier passes are superseded by
`green-focused-parser-final.log`, and the earlier full-suite/timing run against the pre-parser tree
is superseded as well: it must not be quoted for this tree, and the lead owns any new exclusive slot,
full suite and timing gate.

**Formatting and analysis.** The first `dart format` pass reported `Formatted 2 files (1 changed)` for
`database_recovery.dart`; after the lint fix the format run is idempotent (`Formatted 2 files (0
changed)`). `flutter analyze --no-pub` initially reported one
`curly_braces_in_flow_control_structures` info in the new parser, was fixed, and the final run
reports `No issues found!` (`analyze-parser.log`).

## Proof limits and residual risk

- Evidence is local macOS behaviour only: no Linux and no Windows execution happened for this
  correction. The portable spelling lists use `p.separator`; the Windows style cases, the
  secondary-separator branches, the drive-relative/UNC/device shapes (`C:..`, `\\server\share`,
  `\\?\` prefixes, mixed separators) and the Windows link behaviour are **pure string semantics**
  reasoned from `package:path`/dart:io source, not native Windows behaviour and not a platform
  acceptance claim. The Windows `skip` on the linked variants is a link-creation limitation.
- No real volume root, UNC share or device path is ever touched: the style cases are pure string
  calls, POSIX slash-root preservation (`/` and `//`) is asserted on the parser's output only, and
  the filesystem fixtures are disposable temporary directories.
- The canary assertions show that bytes, entry names and link identity are unchanged after a refused
  call. They do **not** by themselves prove that no enumeration happened: a read-only enumeration of
  a fixture would leave exactly the same bytes. "Refuse before listing child entries" is established
  by reading the ordering in `database_recovery.dart` (boundary rejection, then root type, then the
  listing) together with the unchanged-canary evidence, not by the filesystem alone.
- Volume-root spelling preservation is asserted **lexically only**: the parser returns `/` and `//`
  unchanged, and the tests never hand it a real volume root to inspect. A spelling of exactly `.`
  still names the process working directory, as it did before this correction; it is not a `..` and
  the coordinated contract did not call for a stricter uniform rejection, so it was left unchanged
  rather than silently tightened.
- Terminal `..` is refused rather than peeled (`<root>/sub/..` reports `rootTraversalComponent`). That
  is the intended uniform rejection and an availability cost for callers that pass such a spelling;
  callers should pass the directory itself.
- The linked cases prove refusal before any mutation of the link target or of the directory the
  traversal spelling resolves to. They do not claim anything about concurrent replacement of an
  ancestor, and they are not a bypass demonstration: no pre-fix run with a linked fixture exists.
- Trusted ancestors and a serialized, quiesced caller are still assumed. The correction removes the
  **spelling** ambiguity; the reset still observes one listing and acts on it, with no lock, no
  forced close and no defence against an adversarial writer.
- `DatabaseReset.run()`, the normal-recovery path, startup, schema and every other store are
  unchanged. No inventory or shared doc was edited.

## Integration suggestion

When integrating #1295 with #1296, keep the two PRs independently mergeable. The requirement is
coordinated **semantics**, not shared code: two owners may each keep their own implementation of the
same contract (raw `..` rejection before any lookup, harmless-suffix peeling, non-following terminal
inspection, one validated spelling for all IO). What must not happen is two *different* contracts,
for example one owner normalising before the `..` check or peeling a volume root. This correction
keeps the parser on the existing owner class as `DatabaseReset.validatedRootBoundary` (annotated
`@visibleForTesting`, host style used by the reset path) and adds no shared file, so a concurrent
#1296 change cannot collide with a shared path. A shared facility would be an option only if both
owners take it verbatim; it is not a requirement. Callers should pass a directory spelling without
`..` and should treat `rootTraversalComponent` as "the caller's spelling is not an ownership
boundary", not as a transient failure to retry. The remaining #1259 work is untouched by this
correction.
