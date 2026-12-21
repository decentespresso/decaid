# #1296 corrective recovery-root boundary

L3 defensive correction to the inactive retained-package owner. The controlling
corrective brief approved this scope and algorithm before implementation. This
note records design rationale, not authorization for reset or publication.

## Boundary and compatibility

Use the existing owner-private retained-package boundary for all four opt-in
preserve/read and prepared-envelope prepare/read entrypoints. Inspect the raw
platform spelling before root lookup or child path derivation. Reject every raw
`..` component; do not normalize it across a possible link. Peel only terminal
separators and terminal `.` components, preserving filesystem/volume roots.
Non-followingly inspect the resulting terminal root entity and reject links,
missing/unresolved entries and non-directories. Enumeration and all subsequent
paths use the same validated spelling. Prepared journal path-equivalence checks
must occur after this root validation and must not authorize ambiguous raw
journal spelling through normalization.

A small private boundary avoids a new shared helper or dependency on #1295.
Ordinary directory spellings remain supported, including harmless suffixes and
relative paths. Strict v3, exact retry/pair verification, legacy admission and
ordinary v1/v2 journal behavior remain unchanged. No production wiring, new
schema, reset execution, cleanup, external API or device operation is added.

Ancestors remain trusted and callers serialized. A non-following terminal check
is not an open-directory capability or defense against concurrent replacement.
Cross-platform native behavior, directory sync, power-loss durability and full
new-owner reset acceptance remain outside this synthetic correction.

## Safe evidence design

Behavioral red is restricted to a recording no-I/O contract fixture. Real linked
fixtures run only against guarded code with disposable inert target/evidence
canaries. All four entrypoints must refuse alternate-spelled terminal links and
raw parent components without changing evidence. Ordinary directories are
positive controls; prepared path mismatch retains a no-write negative control.

The supervisor approved a candidate-bound contract-discrimination probe: use the
same real validator and oracle with a recording no-I/O filesystem double. The
invariant classifies a synthetic root as a link and requires refusal before child
operations. The counterexample deliberately misclassifies that synthetic root as
a directory; the same oracle must catch the difference. An adjacent ordinary
synthetic directory remains accepted. This is contract discrimination, not a
production guard-removal or bypass test. No weakened filesystem check runs
against real paths, and no destructive pre-fix reproduction is run.

Final evidence includes changed-Dart format, focused storage/skins/preflight and
admission suites, analyzer, exclusive parent-granted full machine suite, 20000ms
active-suite timing and applicable local CI. A frozen candidate receives two
independent different-model reviews and one cross-exam. One local corrective
commit is mapped back to that exact reviewed candidate; root owns external G4,
CI, combined integration and any publication decision. #1259 remains open and
reset disabled.
