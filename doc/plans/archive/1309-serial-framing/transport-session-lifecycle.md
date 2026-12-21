# Sensor session lifecycle for transport-initiated loss (#1309 correction)

PR review found that the #1309 correction still assumed the consumer-facing read stream and the
transport connection agree. On desktop, `SerialPortReader` completion calls
`_disconnectAfterReaderExit()`, and on Android the USB `inputStream` error/completion paths call
`disconnect()`. Both add `ConnectionState.disconnected` to the transport's state stream while the
read controller consumers listen to stays open. A sensor therefore kept its framing buffer and its
own `connected` state, never re-reset, and could not recover on reconnect.

## Design rationale

SensorBasket and DebugPort now own one connection session per successful connect instead of
scattered fields. A session holds its own `SerialLineBuffer` and both subscriptions (read stream and
transport `connectionState`). That keeps framing state scoped to the connection it came from, so a
late callback from an ended session can neither append to nor reset a replacement session's buffer.

Ownership rules, applied before every asynchronous boundary:

- Ending a session clears the owner reference first, then publishes `disconnected`, resets the
  buffer, cancels the subscriptions and, only for an explicit disconnect or a consumer-observed read
  error/completion, disconnects the transport. A transport that already reported `disconnected` is
  never disconnected again by the consumer.
- Every cleanup re-checks ownership and returns immediately when the session is no longer current,
  so overlapping explicit disconnect, read error/completion and transport-state notifications all
  collapse into one cleanup with no duplicate publication.
- Transport disconnection is initiated synchronously during invalidation, before awaiting
  cancellation. Nothing after those awaits mutates session state, so a cleanup that is still pending
  cannot disconnect a replacement connection.
- `onConnect` shares one in-flight operation and creates its session before awaiting the transport,
  so concurrent calls install one read subscription. Disconnect during an in-flight connect
  invalidates the session and the completed connect throws `StateError`, matching the transport's
  own cancelled-connect behavior; the next `onConnect` starts a fresh session.

The fake transport now models the production shape: a replayable connection-state stream whose
`disconnected` value can be emitted while the read stream stays open, plus deterministic gates for a
held connect and a held disconnect.

No transport, `SerialLineBuffer`, discovery, decoder, API or persisted-contract change is required.
Both Android and desktop serial services instantiate these consumers, so the shared injected-transport
regressions cover the consumer contract; they do not claim physical-device behavior, and maintainer
hardware verification remains required before release acceptance.

## Correction pass: transport close ownership and the connect boundary

A second review pass found that the first correction made cleanup private to a session but still
re-disconnected the transport whenever `disconnect()` ran without a session, and only re-checked
ownership after awaiting subscriptions. Three ownership rules now cover those paths.

- Transport close is a device-level operation, not a session-level one. Two fields hold it: whether a
  transport open has been initiated and not yet accounted for, and the single close operation that may
  be in flight. `disconnect()` with no session, a read error/completion and an explicit disconnect all
  route through the same close, so overlapping callers await one operation instead of issuing another.
  A transport that reported `disconnected` clears the flag in the state handler, so the consumer never
  disconnects it again. The flag is raised before `connect()` is called, so a disconnect during an
  in-flight connect still aborts the transport's own open, which is what production relies on.
- Ending a session issues both subscription cancellations before awaiting either. The earlier version
  awaited the transport-state cancellation first, which left the read subscription installed (and
  delivering) whenever that cancellation was slow. Ownership is still cleared synchronously at the top
  of the cleanup, before any await.
- The transport-state subscription is created before `await _transport.connect()`, so a loss reported
  while the open call is still pending ends the session instead of arriving after a `connected`
  publication. The completed connect then re-checks ownership and fails with `StateError`, and a
  retried connect starts a fresh session. A genuine open failure clears the session, cancels what it
  installed and re-raises, so the caller can retry. `onConnect` also awaits a close that is still
  pending (Android closes the port asynchronously) before opening the port again; a failed close is
  logged and does not poison the retry.
- The state handler ignores `disconnected` until the transport has reported connect progress. A
  behaviour subject replays its current value to a new listener, so a reconnect after a transport-only
  loss would otherwise read the previous session's `disconnected` as a fresh loss.

Residual limit: without a synchronous transport-state accessor, a loss the transport emits after
`connect()` has already returned but before the state delivery reaches the consumer cannot be
distinguished at that instant. The session still ends as soon as the notification arrives, and the
consumer-side tests assert the observable ordering they can control (loss observed during the pending
open), not an untestable intra-microtask race.

The fake transport models the production stream shape (`BehaviorSubject.seeded(discovered)` semantics),
reports `connecting` before a held open resolves, and can report a state-only loss that does not fail an
open already in flight. Its cancellation gates defer the underlying cancellation, so an ended session's
stale data, error, completion and state callbacks are still delivered to it, and it counts live read and
state subscriptions so a leaked or unissued cancellation is observable. No gate is active unless the
test opens it, so gated paths cannot mask non-gated behavior.
