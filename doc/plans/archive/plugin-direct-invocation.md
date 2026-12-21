# Direct plugin stateUpdate invocation

## Goal

Reduce synchronous `stateUpdate` broadcast overhead without changing the plugin API
or the existing event dispatch contract. Reuse one cached dispatcher per live plugin
realm instead of evaluating generated JavaScript source on every machine snapshot.

## Design

- `PluginManager` caches the pinned `globalThis.__dispatchToPlugin` callable in each
  `_PluginRealm` after host bootstrap and before realm lock or plugin code runs.
- Enabled only for the proven production combinations: Android with
  `QuickJsRuntime2`, and macOS with `JavascriptCoreRuntime`. Unsupported target
  platforms, injected runtimes, and an unavailable binding retain the existing
  `evaluate` path before any delivery. iOS shares JavaScriptCore but has no
  device parity or lifecycle evidence for this binding yet.
- QuickJS calls the cached callable with an ordinary event map. JavaScriptCore
  protects the cached function pointer and builds a protected native event value from
  serialized JSON in that realm.
- Dispatch admission, liveness/generation checks, and the `events.machine` permission
  check stay ahead of delivery. Only `stateUpdate` uses the direct path; other events
  and HTTP dispatch remain unchanged.
- Payloads are validated before direct delivery so direct conversion cannot broaden
  the previous source-evaluation semantics. Unsupported types, aliases/cycles,
  `__proto__` keys, non-finite numbers, QuickJS nulls, and non-portable strings fall
  back to `evaluate`. Repeated containers are intentional fallbacks because
  source evaluation duplicates them, whereas QuickJS can preserve identity.
  The key check preserves object-literal semantics, not plugin trust.
- A direct attempt is never retried. Returned engine errors log the plugin ID
  at `FINE`, not the payload or engine message. Native throws propagate as
  with evaluation; the JavaScriptCore argument is released even on a throw.
- Handles are released on realm setup failure, unload, reload, disposal, and before a
  realm is retained for a timed-out device invocation. No handle survives realm
  disposal.

## QuickJS notification port

The pinned `flutter_js` source (git `dart_js` at
`d6e8849210c0081d19c78be97628947e6e2976e2`) sends a notice to
`QuickJsRuntime2.port` from every `jsEval` and `jsCall` (`quickjs/ffi.dart:415` and
`:999`), and `QuickJsRuntime2.dispatch()` no longer drains that port (`await for`
is commented out in `quickjs/quickjs_runtime2.dart`). A long-lived realm therefore
buffers one notice per evaluation and per direct call. For a QuickJS realm that
`PluginManager` created itself, the port has no other consumer, so the manager
closes it once when the direct dispatcher is bound successfully. Injected or
externally owned runtimes keep their port, including when direct dispatch is
enabled for tests, and the port is left untouched when binding fails. JavaScriptCore
and unsupported platforms are unaffected. Evaluation, direct calls, pending jobs,
timers, and disposal keep working after the port is closed; only the unused
notices are dropped.

## Verification

`test/plugins/plugin_direct_invocation_test.dart` covers direct invocation on the
macOS JavaScriptCore host engine and on a simulated QuickJS runtime, with an optional
real QuickJS run when the bridge library is available. It asserts cached callable
reuse, no event-source evaluation per tick, ordered nested payloads, pending-job
draining, receiver semantics, independent objects per recipient, permission denial,
reload/disposal releases, unsupported platform or binding fallback, no retry after
invocation failure, unchanged non-state events, and semantic fallback for payload
edge cases. Real-engine coverage also verifies that a host-owned QuickJS realm
built by the default factory (Linux host with the Android target platform) closes
its notification port, so repeated direct calls and ordinary evaluations add no
notices while ordered delivery, pending Promise jobs, timer replies, unload/reload,
and disposal still work, and that an externally owned QuickJS runtime keeps its
port open.
