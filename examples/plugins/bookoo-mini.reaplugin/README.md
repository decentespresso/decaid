# Bookoo Mini Reference Driver

Opt-in example for #809, not a bundled plugin or a replacement for native Bookoo.
Requires the host BLE binding, Scale integration, and sample-provenance checkpoints.
Use the existing plugin source-development endpoint or directory loader described
in `doc/Plugins.md`; this directory supplies its manifest and JavaScript source.

An enabled matching runtime binding overrides native Bookoo on subsequent discovery.
Disabling/unloading it permits native discovery again. A plugin handshake failure
does not switch protocol implementations during that attempt. Native/plugin IDs
are different and stored preferences are never silently rewritten.

## Protocol

- Service 0ffe, notifications ff11, acknowledged commands ff12, normalized to 128-bit UUIDs.
- Exactly 20 bytes, header 03 0b, sign 2b/2d, three-byte magnitude in hundredths of a gram, XOR checksum.
- Battery byte 13 retains the last valid 0..100 value; initial unknown battery is null, unlike native's historical zero.
- Tare 01 and timer start/stop/reset 04/05/06 use the existing six-byte command format.
- v1.4.2 additions on the same format: power off 15, sleep-timer reset 25 (issue #1015).
  The driver declares `disconnectToSleep`: the firmware has no display-only sleep, so the
  host's display-off power mode maps to a disconnect here, and this plugin's disconnect
  writes the acknowledged power off 15 through the cleanup GATT the host hands over — the
  radio drops with the scale, and it wakes on its own power button. The disconnect power
  mode takes the same path, so the scale ends off instead of draining its battery for
  15 minutes to reach the same state. `do nothing` sends no 15 at all. The host suppresses
  scale reconnects while the machine sleeps for `disconnectToSleep` scales, which suits a
  shutdown that takes the radio with it.
- Keep-awake: while the machine is awake, the plugin writes sleep-timer reset (25) every
  `keepAwakeIntervalSeconds` (default 300, floor 30, 0 disables), starting after the
  handshake's first valid weight. The scale auto-shuts down after 15 minutes of
  inactivity, so 300 leaves two retries per cycle. A failed write retries in two seconds
  (a link drop during the grace window is the normal cause). The plugin tracks the
  machine's awake state from `stateUpdate`; the state is unknown until the first event, so
  an unknown machine gets no cadence — the scale behaves as it did before the plugin took
  it over. A connect after the state is known applies it to the new session. Machine sleep
  stops the cadence and sends nothing: powering off is the host's call.
- Readiness waits for a valid accepted weight. Notifications retain host sample provenance.
- The silence watchdog starts after successful notification subscription, or on the first valid packet if it arrives earlier, and resets on each valid packet. Native subscription setup has its own GATT deadline. Two seconds without a valid packet reports protocol failure, not a plugin reconnect attempt. This provisional threshold requires hardware confirmation.

## Evidence and Remaining Gates

Automated tests compare shared native/JS packet and command fixtures, real JS GATT
and ScaleController behavior, HTTP/WebSocket routes, sleep/reconnect, stale callbacks,
protocol silence, and persisted preference discovery after simulated process restart.

No physical Bookoo hardware has been tested in this checkpoint. Before readiness,
record separate native/plugin runs on the same device: model, firmware, host platform,
connection/first packet, loaded weight, tare, all timer controls, sleep, reconnect,
restart discovery and observed packet cadence/latency. No full application UI or
unverified-platform acceptance is implied by fake GATT tests.
