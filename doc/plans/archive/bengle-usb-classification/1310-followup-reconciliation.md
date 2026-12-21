# #1310 follow-up: tracked Bengle replacement and conflicting aliases

## Refinement

The maintainer's two P2 corrections in `.lane/followup/requirements.md` specialize the original accepted issue. Starting HEAD is reviewed PR #1318 head `72c56ac3713c1b62d0a60c19fec226534607f308`; clean branch `agent/issue-1310`. No product decision is blocking. Scope remains L3 discovery/connection safety, local only.

Tracked inventory filtering currently removes better same-ID candidates before deduplication. Reconciliation must compare complete metadata before retaining ownership, upgrade only an idle ambiguous exact-Bengle owner, and explicitly publish replacement instances even with unchanged IDs. Active and in-flight connects must survive; replacement needs atomic admission against connects and must finish old disposal before new ownership. Failed disposal must not create parallel owners, and delayed disconnect callbacks must not remove replacements.

The alias merger currently combines differing known interface roles under the cu path. Known conflicting Bengle interfaces must remain separate metadata candidates with their original paths and stable suffixed IDs, with a conflict diagnostic. Legacy quick-connect aliases must not route a remembered Microprint port to another conflicting endpoint. Complementary metadata and compatible aliases keep existing cu preference across both single-batch and repeated scans; full compatible-alias metadata must be resolved before tracked-owner filtering. Non-Bengle identity behavior stays unchanged.

Maintainer refinement includes a conflicting alias whose product name is missing. The established tty/cu relation and an exact Bengle sibling may conservatively exclude a known auxiliary endpoint missing its name. Raw endpoint roles remain separate; borrowed metadata must not positively authorize a conflicting machine or tap, weaken the strict tap predicate or identify Bengle from shared VID/PID alone.

## Verification design

A worker first extends injected production-service tests and records behavioral failures on the reviewed source, then implements narrowly in desktop discovery and reconciliation. Assertions cover actual device instances and stream emissions, selected physical owner paths, disposal ordering/counts, zero forbidden native activity, active/connecting deferral and safe later replacement, and conflicting aliases in both orders. Existing identity/disposal/reconciliation tests remain controls. Parent independently runs all final gates and executable disposable-fixture counterexample/control plans against a frozen candidate; a fresh independent reviewer checks the final tree and the two P2 dispositions.

No basic detection-rule change, identity redesign, active ambiguity probe, platform-name heuristics, fallback change, debug support, worker/protocol change or #1309 work. Real hardware is not authorized. Linux/Windows builds and Linux PTY checks cannot produce native-platform proof on this macOS host; retain availability evidence separately. Parent owns later publication and post-push independent delta review.
