# Desktop serial receive latency and worker lifetime

## Two changes

The first fix changes one native reader call from `sp_blocking_read` to
`sp_blocking_read_next`. The former waits for all 255 requested bytes or the
500 ms timeout. The latter waits for some data and immediately returns the bytes
available. It preserves the buffer size, timeout and byte-stream contract.
Production-parser tests cover concatenated notification/MMR/reply frames at every
split position and one byte at a time; no parser rewrite is required.

The second fix moves blocking writes into one persistent worker per connection.
The worker serializes each complete command, including partial writes, bounded
drain polling and existing platform pacing. Admission is bounded to 32 pending
requests and 64 KiB. Each admitted request owns a copy of its bytes and a future;
close rejects new work, finishes accepted work and waits for worker exit. Errors
fail the affected request and any remaining requests when the worker exits.
At the transport boundary, a queue-admission rejection intentionally uses the
same disconnect policy as a failed write: callers must not continue a sequence
as if the rejected command had reached the device. Already admitted writes
still finish before close.

The reader also needs an observable shutdown barrier. Its worker processes a
stop message between native reads and acknowledges termination through isolate
exit. Pause, resume and cancel serialize startup/shutdown, and `close()` now
returns a future. The native read timeout must be in `1..0xfffffffe` milliseconds.
The constructor rejects zero (an unbounded wait), the reserved Windows value
`0xffffffff`, and larger values before the unsigned native conversion can wrap
them. The default remains 500 ms. Awaiting close guarantees the reader no longer
uses the native handle, including when the stream subscription is paused.

The desktop transport serializes connect/disconnect/dispose. It detaches the
current reader/writer, joins both workers, cancels the subscription, then closes
the native port. An already-closed port needs no close. If native close fails,
disconnect reports the error instead of announcing disconnection. Reconnect
must close any workerless open handle before starting fresh workers. Disposal
retains ownership on close failure: it rejects further connections and can be
retried without freeing an open port. Callbacks from an old reader cannot tear
down a replacement connection. If discovery drops a device but cannot dispose
its transport, each subsequent scan retries the retained owner before listing
ports. The path need not be present or probeable, and discovery cannot install
a new transport at that path until disposal succeeds.

Physical testing exposed Linux `close()` blocking while a stalled CDC endpoint
still had unsent output. After the workers finish, shutdown flushes the remaining
output and closes in a separate isolate. This preserves the ownership barrier
without making the UI wait inside a native close. Normal writes retain their
existing bounded drain and pacing; disconnect discards any output still queued
after that policy has finished.

## Scope and integration

[Decaid #1273](https://github.com/decentespresso/decaid/pull/1273) merged the
receive-only pin `ec7473780abd5e4f3f1fa20fa148a27c79901e5e` first.
[Decaid #1275](https://github.com/decentespresso/decaid/pull/1275) builds on
that change and pairs the awaited-close consumer with the merged library commit
`ff14ea9bd23e3fdfd820ad355adc843f551d5cdb`. Both pins resolve from
[tadelv/libserialport.dart](https://github.com/tadelv/libserialport.dart) and
match the git dependency lockfile; neither stage needs a local override.

No BLE/Android serial API, wire protocol, REST endpoint, database, notification
publication policy or shot scheduler changes. Desktop consumers still receive a
stream of bytes and write through the existing `SerialTransport` interface.
macOS/Windows hardware behavior and physical UI frame timing require separate
verification. Linux PTY tests exercise actual native I/O; they do not model all
USB drivers. See `tool/serial_test/README.md` for reproduction.
