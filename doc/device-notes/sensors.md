# Sensor Device Notes

## Decent Temp

Decaid reports a Decent Temp sensor as connected once it has discovered the
temperature service and subscribed to notifications. Concurrent connection
requests share the same initialization. After a disconnect or failed
initialization, the next connection request initializes the sensor again.

A disconnect during initialization cancels that shared connect: every coalesced
caller sees the connect future fail with `StateError` immediately, the
published state flips to `disconnected` at cancellation start (before native
teardown finishes), no `connected` state is published for the cancelled
attempt, and teardown runs once. Connect requests are never queued behind the
disconnect or its teardown: they fail promptly with a recovery-in-progress
`StateError`. Confirmed native teardown has no total deadline by transport
policy, so `disconnect()` may remain pending while requests fail promptly; a
teardown failure is reported through `disconnect()` with its original error.
If the cancelled attempt is still running when the disconnect's bounded
initialization wait expires, it is quarantined until it settles; stale
notification callbacks are generation-fenced and its subscription is removed
best-effort. A cancelled attempt whose connect finishes after teardown retires
that link before settling, and the quarantine keeps it from affecting a
replacement.

Every failed teardown — ordinary disconnect, failed initialization cleanup or
failed late-link retirement — keeps the connection quarantined until a later
cleanup is confirmed. While quarantined, connect requests fail promptly; the
first starts one internal cleanup attempt, concurrent requests join it, and
none wait for it or auto-reconnect. A successful explicit disconnect is itself
a confirmed cleanup and clears the quarantine; otherwise, once a background
cleanup is confirmed, a fresh explicit request may initialize. A failed cleanup
keeps the quarantine and a later request starts another attempt.

On hardware, check the sensor's state in `GET /api/v1/devices` and verify that
fresh readings arrive on `/ws/v1/sensors/<id>/snapshot`. Repeat both checks
after disconnecting and reconnecting the sensor.

## DiFluid R2

DiFluid R2 reflectometers are matched separately from DiFluid scales by
advertised name and the R2 BLE service UUID, then exposed through the standard
`Sensor` abstraction.

After connection, skins can call the existing Sensors API `measure` command and
read TDS, temperature, refractive index, and status values from the sensor data
stream.

## SensorBasket serial telemetry

SensorBasket discovery accepts finite and non-finite numeric placeholders in all
four telemetry channels and tolerates firmware whitespace separators. The serial
adapter keeps the temperature, pressure, weight, and weight-flow keys aligned;
invalid channel readings are published as `null` rather than non-finite JSON
numbers.

The issue-reported telemetry included load-cell ADC saturation represented by a
non-finite reading and lines with doubled spaces after invalid values; these are
reported hardware/firmware observations, not independently captured here.
Previously, lowercase `nan` parsed as `null`, while uppercase `NaN` and
`Infinity` became non-finite doubles and could make JSON snapshot encoding fail.
They now all produce the same `null` channel value while preserving keys and
valid readings.

## Serial record framing

Native serial reads return whatever bytes are available, so a read chunk is not
a protocol record. `SensorBasket` and `DebugPort` share `SerialLineBuffer`
(`lib/src/models/device/impl/sensor/serial_line_buffer.dart`): each chunk is
appended to the incomplete tail, every newline-terminated record is emitted once
in arrival order, and only the tail is retained between chunks.

- A record fragmented across chunks is assembled before parsing, so the
  telemetry pair `123 93.5 9.` then `0 18.2 1.5\n` publishes exactly one
  snapshot; coalesced records publish one snapshot each, in order.
- SensorBasket parses channels only after a record completes. The timestamp is
  taken at publication and invalid or non-finite channels remain `null`.
- DebugPort strips ANSI escape sequences from the assembled line, so a sequence
  fragmented across chunks is removed as well.
- The retained record is bounded by `serialLineLengthLimit` (4096 code units).
  Telemetry records are tens of bytes and debug lines are far below the bound,
  so a longer record means a malformed peer: it is discarded through its next
  newline and framing resumes at the following record, keeping per-consumer
  buffering constant.
- `disconnect()`, transport errors and stream completion discard the incomplete
  record, so a reconnect never prepends bytes from the previous session.

## Serial connection sessions

A serial transport can report `disconnected` on its `connectionState` stream
while the consumer-facing read stream stays open: on desktop the port reader
isolate exits and disconnects the transport, and on Android the USB input stream
fails while the transport closes the port. Each successful connect therefore
owns a session holding its own framing buffer and both subscriptions.

- A transport-initiated `disconnected` invalidates the session immediately:
  the incomplete record, including oversized-discard state, is dropped and the
  sensor publishes `disconnected`. The next connect starts a clean session.
- Cleanup is idempotent and ownership-checked, so explicit disconnect, read
  errors/completion and repeated transport-state notifications collapse into one
  cleanup. A transport that reported the loss is never disconnected again, and
  overlapping disconnects share a single transport close that later callers
  await instead of repeating. A session that already ended cannot reset the
  buffer, publish stale data or disconnect its replacement, even while its
  subscription cancellation is still pending.
- Both subscriptions of an ending session are cancelled without awaiting either
  cancellation first, so a pending transport-state cancellation cannot keep the
  read subscription alive.
- Overlapping connect requests share one session, so a record is never published
  twice. A connect waits for a pending transport close initiated by that consumer
  before it opens the port. This consumer-owned waiting guarantee does not extend
  to transport-initiated native closes. A disconnect during an in-flight connect,
  or a transport lost while connecting, cancels it: the connect fails with
  `StateError` instead of reporting `connected` and leaves no subscriptions behind,
  so the caller can retry. A genuine open failure also clears the session.

The transport still returns available bytes immediately; framing lives in the
consumers and is shared by the desktop and Android serial services.

## Serial Unicode text

Android and desktop serial text streams decode UTF-8 incrementally within one
connection. A character split across native reads is preserved, including
multibyte characters in DebugPort output and text adjacent to ANSI escapes.
Malformed byte sequences use Unicode replacement characters locally rather
than dropping the entire chunk and its otherwise valid text. Byte-exact data
remains available through the unchanged raw stream; raw-only configurations do
not create a text decoder.

An incomplete character is held until its remaining bytes arrive. Disconnect,
failed connection and reader replacement discard incomplete prior-session state;
old callbacks cannot complete a character in the replacement session or emit
stale output through the closed read session. Discovery captures share one
finite UTF-8 conversion and replace an incomplete final character at the end of
the capture set. This changes neither classification order nor sensor channel
semantics. Text conversion does not assemble newline records, and native read
boundaries remain independent of protocol records.
