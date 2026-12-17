# Multiple BLE name predicates for plugin drivers (#1355)

## Goal

Let a plugin driver claim a device family whose models advertise unrelated names
(`LUNAR…`, `PEARL…`, `PYXIS…`) without relying on advertised service UUIDs.

## Contract

`ble.match.name` accepts either form:

- the existing single predicate object, `{"prefix": "lunar"}`;
- a non-empty array of predicate objects, at most 64, `[{"prefix": "lunar"}, {"prefix": "pearl"}]`.

Each array entry follows the existing rules: exactly one of `exact`, `prefix`,
`contains`; a 1-248 character string; case-insensitive; not trimmed. One invalid
entry rejects the whole matcher. Entries are ORed. The combined name condition is
ANDed with `serviceUuids` as today.

Evidence semantics are unchanged: an unavailable name is indeterminate, a
complete observation without a name is a non-match, and a name that matches no
entry is a non-match.

Serialization keeps the declared form: an object stays an object, and an array
stays an array, including an array of one.

Decaid versions before the one that ships this reject the array form as an
invalid BLE name predicate, so the plugin fails to load there. The docs state the
minimum version.

## Out of scope

Regex, ownership precedence, scan filters, reconnect, Acaia-specific rules.
`PluginBleMatcher` does not feed OS scan filters, so discovery is unaffected
beyond the match result.

## Tests

- Matcher unit tests: any-of matching across operators, indeterminate and
  complete-absent evidence, AND with complete, incomplete and absent service
  data, validation (empty, 65 entries, malformed, unsupported operator, mixed
  valid and invalid, non-object entries), 64-entry and 248-character bounds,
  round trip of both forms, single-predicate behaviour unchanged.
- Discovery integration: a multi-predicate plugin claims devices for each listed
  name, leaves an unrelated device to native ownership, conflicts with a second
  definite match, and unloading it restores native ownership.
