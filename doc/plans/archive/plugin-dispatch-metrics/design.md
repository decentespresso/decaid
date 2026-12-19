# Plugin dispatch diagnostics (proposed L2: machine-event hot path)

Question: which live plugin, if any, dominates synchronous machine snapshot delivery on a release build?
Enable locally in Advanced for this process only. GET /api/v1/diagnostics/plugins
must never start collection. Turning off discards data. No machine commands,
payloads, credentials, per-event logs, remote controls or persistent storage.

Measure stateUpdate broadcast wall time and permitted live realm attempts
(including conversion, fallback and pending jobs). Keep session count, total,
max and >=10ms count plus nearest-rank p50/p95/p99 over the last 1024 attempts.
Discard per-realm data on unload. Disabled path must not read clocks or allocate
samples. Check permission denial, other events, throws, reload, window rollover,
toggle and repeated GET. Do not infer queue delay, CPU usage or Stop latency.
No worker changes. Compare a normal shot with idle before deciding on isolation.
