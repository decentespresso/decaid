# Machine attribution for new de1app imports

Only a legacy shot's machine.sn is positive evidence. de1app copies a firmware
read to ::de1(sn), including zero. It updates ::settings(sn) only on nonzero
reads. A saved setting can therefore be stale. V2 writes the differently cased
::DE1 array, and legacy conversion overlays settings on the current session.
Neither v2 machine_state.sn nor a saved settings.sn independently proves capture.

Use the current workflow.machine representation: captured with the canonical
serial string from the shot, otherwise unavailable with no serial. Retain
untrusted hints only while parsing, to veto contradictions across sources for
the same shot ID. A duplicate top-level legacy clock, a fractional v2 clock,
or a v2 timestamp that disagrees with the clock makes the match ambiguous.
Keep the existing import ID but withhold attribution across further merges.
V2 files without a timestamp can match on an integral clock alone. Never infer
ownership, consult live devices, or rewrite existing shots.

Verify both parsers, same and different filenames, metadata-only parsing,
conflicts, converted v2, malformed values and SQLite round trips. No edits to
the uploader, account, API surface, schema or #1412.

Source: decentespresso/de1app 6a742390844d61f4d64ef409b978b26e23e5f0c9,
de1plus/de1_comms.tcl:399–409, bluetooth.tcl:2920–2928 and
shot.tcl:69–83,172–181,399–406.
