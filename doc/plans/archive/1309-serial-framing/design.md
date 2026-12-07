# Serial consumer framing (#1309)

Accepted L3 scope: native serial reads are arbitrary chunks, not records. Keep transports and discovery classification unchanged.

## Design rationale

SensorBasket and DebugPort share bounded newline accumulation at the consumer layer. Complete records are emitted in order; only the incomplete tail is retained. Oversized records are discarded through their next newline. Both connect and disconnect reset framing. SensorBasket channels are parsed only after record completion, preserving timestamps and null/non-finite semantics. DebugPort strips ANSI sequences after assembling a line.

The fixed bound is 4096 code units excluding the newline. Check accumulated length before copying either a terminated segment or an incomplete tail. This makes acceptance independent of read boundaries and prevents a terminated oversized record from bypassing the bound. Discard state also resets at connection boundaries.

HDS fallback discovery recognizes the unchanged six-byte signature with a rolling window holding at most six bytes local to each isDecentScale invocation. This searches all offsets across captures without cross-session state or capture-sized intermediate copies. Product-name/text classification and runtime decoders remain unchanged.

The shared line accumulator avoids duplicated buffering/recovery logic. No public API/schema changes, platform parsers, transport edits, #1310 classification, or hardware operations are needed. Both Android and desktop services instantiate the same consumers; deterministic injected-transport tests establish shared consumer behavior, not Android OS or physical-device behavior. Maintainer physical-device verification remains required before release acceptance.
