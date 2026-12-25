# IPC Protocol v2

Version 2 (Phase 04-A, D-061) replaced v1; v1 clients are refused with `unsupported_protocol_version`. Changes: fencing token carries `authorityInstanceId`; mutations carry a per-session `sequence`; `session.open`/`session.resume` carry `expectedNamespaceKind`; responses carry present authority (`current`); new `lease.validate`; aggregate limits (§2).

Version 3 (Phase 05, D-079) is additive: the daemon accepts v2 and v3; the workload and policy methods (§8) require v3 (`method_requires_newer_protocol` otherwise).

Status: Phase 04, **implemented, fixture-verified** (`IPCKitTests`, `ServerTests`, `MultiProcessTests`). Replaces the Phase 00-A hypothesis values in `security-model.md` §2.1 (D-054).

## 1. Transport

- One Unix domain stream socket per user: `$TMPDIR/loadvian/loadviand.sock` (mode `0600`, directory `0700`). No TCP listener, no XPC (D-013, D-025).
- Peer check on accept: `getpeereid` uid must equal the daemon's euid; peer pid via `LOCAL_PEERPID` is recorded for audit only. Same-uid is **not** authentication (§ security-model.md).
- `SO_NOSIGPIPE` on every socket.

## 2. Framing

```
+----------------------+-------------------------------+
| length: UInt32 (BE)  | payload: UTF-8 JSON object     |
+----------------------+-------------------------------+
```

| Limit | Value | On violation |
|---|---|---|
| Request frame | 64 KiB | `frame_too_large`, connection closed |
| Response frame | 1 MiB | `response_too_large` (error replaces result) |
| Zero-length frame | invalid | `malformed_request`, connection closed |
| Idle (no frame started) | 30 s | connection closed |
| Frame completion after first byte | 5 s | `request_timeout`, connection closed |
| Write | 5 s | connection closed |
| Connections | 32 | `connection_limit` (retryable), closed |
| Rate | 20 req/s, burst 50 per connection | `rate_limited` (retryable) |
| Global rate (v2) | 200 req/s, burst 400 across all connections | `rate_limited` (retryable) |
| Connections per client process (v2) | 8; process = pid + start time (uid if unknown), attribution only | `peer_connection_limit` (retryable) |
| Reconnects per client process (v2) | 10/s, burst 20; peer map bounded to 1,024 | `rate_limited`, connection closed |
| Sessions per client process (v2) | 32 | `peer_session_limit` |
| Concurrent expensive reads (v2) | 4 daemon-wide (`daemon.status`, lists, inspect); never queued | `server_busy` (retryable) |

Rejections are written with one non-blocking write and the socket is closed; they never block the accept loop.

## 3. Envelopes

Request: `{"v":2,"id":"<client correlation id>","method":"lease.acquire","params":{...}}`

Response: `{"v":2,"id":"<echo>","ok":true,"result":{...}}` or `{"v":2,"id":"<echo>","ok":false,"error":{"code":"stale_fence","args":{"device_id":"synthetic-a"},"retryable":false}}`

- Errors carry a `LeaseReasonCode` (snake_case, English identifiers), string `args`, and `retryable`. **No free text** — clients render text themselves (`LeaseReasonText` in the CLI), consistent with D-045/D-047.
- Unknown JSON members in `params` are ignored; missing required members → `invalid_params`.
- `v` outside 2…3 → `unsupported_protocol_version`. Unknown method → `unknown_method`. Unparseable JSON → `malformed_request` (counted in `daemon.status`; the connection stays open because framing is still synchronised).
- Identifiers from clients must match `[A-Za-z0-9._:-]{1,64}` (`invalid_identifier`). Server ids are a prefix plus 32 hex chars (`ses_`, `lea_`, `que_`, `cli_`, `ins_`).

## 4. Methods (fixed set; no generic execute)

| Method | Session | Mutation (test namespace only) | Purpose |
|---|---|---|---|
| `daemon.hello` | – | – | protocol range, instance id, namespace kind, authority mode |
| `daemon.status` | – | – | instance, clocks, store stats, connection stats, self metrics |
| `session.open` | – | – | new session; returns token once; `bindToConnection` |
| `session.resume` | – | – | attach an unbound session with `sessionId` + `token` |
| `session.heartbeat` | ✓ | – | refresh idle deadline |
| `session.close` | ✓ | – | end session; its leases end `session_closed` |
| `sessions.list` | – | – | sessions (no token hashes) |
| `pool.list` | – | – | managed devices + effective availability; observed unmanaged devices |
| `leases.list` / `leases.inspect` | – | – | leases, fence, audit trail |
| `lease.acquire` | ✓ | ✓ | by pool or device; optional wait → queue |
| `lease.renew` | ✓ | ✓ | requires matching fence |
| `lease.release` | ✓ | ✓ | requires matching fence; allowed in active and grace (surrender) |
| `lease.validate` (v2) | ✓ | – | operation-boundary check: fence + lease + session identity; returns `current` (phase, `authorized`); ends an expired lease |
| `queue.status` / `queue.cancel` | ✓ | cancel ✓ | own queue entries only |
| `resources.snapshot` | – | – | cached read-only host/storage snapshot with freshness |
| `pool.resolve_quarantine` | ✓ | ✓ | **test namespace only**: synthetic resolution; the production surface is deferred to Q-016 |

In the default namespace every mutation returns `not_test_namespace`; in recovery mode they return `recovery_mode`; while the daemon drains they return `shutting_down`.

**Observation access (F-14).** Methods without a session (status, sessions/pool/leases lists and inspect, resources) are open to every accepted same-user peer. They never return tokens or token hashes. There is no finer permission system; same-user peers are one trust domain (security-model §2).

## 5. Sessions and idempotency

- A connection carries at most one session. Bound sessions end `holder_lost` when the connection closes. Unbound sessions (CLI) survive between invocations; every session ends `expired` after 15 min without activity (heartbeat every idle/3).
- The token is 256 random bits (hex), returned once; only `SHA256(token)` is stored; comparison is constant-time.
- Every session also ends when it reaches its absolute lifetime (12 h, `session_lifetime_exceeded`), whatever its activity (bounds token lifetime). Idle and lifetime are checked at every request, not only by the periodic cleanup.
- Mutating calls carry `requestId` and `sequence` (v2). `sequence` must be greater than the session's high-water mark (`request_sequence_stale` otherwise); a retry reuses the same `requestId` and `sequence`. The sequence check, the mutation and the record `(session, requestId) → method, SHA256(params), response` commit in **one** transaction (F-03). Records are bounded to 64 per session; an evicted request can never run again because its sequence is not above the mark (F-15).
- A replay with identical params returns the original outcome with `replayed: true`, but `lease` is re-read and `current` describes present authority; the fence is returned only while the same session can still renew (active or grace). A replay never grants usable authority for an ended or expired lease (F-04). Different params → `idempotency_conflict`. `queue.cancel` is not recorded: a repeated cancel returns `queue_not_waiting`.
- `session.open` / `session.resume` carry `expectedNamespaceKind`; a mismatch fails closed with `namespace_mismatch` (F-05).
- Reconnecting or resuming never restores authority that ended (expired, released, restart).

## 6. Versioning

## 6a. Lease phases (v2, F-01)

| Phase | When | Authorizes new work | Renew | Release (surrender) |
|---|---|---|---|---|
| `active` | before TTL deadline | yes | yes | yes |
| `grace` | TTL elapsed, grace (120 s) not yet | **no** (reservation stays exclusive, existing work is not terminated) | owning session only | yes, non-authorizing |
| `expired` | TTL + grace elapsed | no | `lease_expired` | – (lease is ended at that boundary; device → `reconciling`, never directly `available`) |
| `ended` | released / expired / session ended / restart | no | `lease_not_active` | `lease_not_active` |

Phases are computed from the monotonic clock at each request; a lease whose deadline is missing is treated as expired (`lease_deadline_missing`). Results carry `current: {phase, authorized, ttlRemainingMilliseconds, graceRemainingMilliseconds}`; clients must decide on `current.authorized`, never on a historical `status`.

## 6b. Compatibility

Additive fields may be added within v2; removing or retyping a field, changing semantics, or adding a mutating method requires v3. The daemon advertises `minimumVersion`/`maximumVersion` in `daemon.hello`.

## 7. CLI mapping

`loadvian daemon status`, `loadvian pool list`, `loadvian sessions list`, `loadvian leases list`, `loadvian leases inspect <id>`; test namespace only: `loadvian leases acquire|renew|release|validate --session-file <path>` (private 0600 credential file; the token is never printed and never read from argv or the environment). Fence on the command line: `namespace:instance:epoch:generation:device`. Exit codes: 0 ok, 2 refused by policy, 64 invalid input, 69 recovery mode / not test namespace / unavailable, 75 retryable.

## 8. Protocol v3 additions (Phase 05)

| Method | Session | Mutation (test namespace only) | Purpose |
|---|---|---|---|
| `policy.status` | – | – | engine health, cached observation with freshness, load, limits, queue length |
| `policy.evaluate` | – | – | dry run of a workload request; reserves nothing |
| `workloads.list` / `workload.inspect` | – | – | workloads with state, queue position and `lastEvaluation` |
| `workload.submit` | ✓ | ✓ | atomic evaluate + reserve, or queue (`wait` with `maxWaitSeconds`), or reject |
| `workload.start` | ✓ | ✓ | admitted → running; re-validates lease/fence/deadline |
| `workload.complete` | ✓ | ✓ | reports outcome; releases the reservation; allowed while draining |
| `workload.cancel` | ✓ | ✓ | owner only; releases the reservation; allowed while draining |

Submit/start/complete/cancel carry `requestId` (per-session idempotency, 64 records). New error codes: `method_requires_newer_protocol`, `workload_not_found`, `workload_session_mismatch`, `workload_state_conflict`, `workload_queue_full` (retryable). No method carries a command, path or argument vector: execution is client-side (D-081). State is in memory (D-080). Details: `build-coordinator.md`.

## 9. Protocol v4 additions (M4-B)

Additive: the daemon accepts v2, v3 and v4; existing methods keep their semantics.

| Method | Session | Notes |
|---|---|---|
| `production.status` | no | Activation, managed real devices, approval and execution counts, `bootedDeviceIdleAttribution` |
| `approval.request` | yes | Creates a pending approval; `admit_workload` only for the caller's own workload |
| `approval.list` | no | Bounded, filtered by state |
| `approval.decide` | no | Trusted surface only (`untrusted_approval_surface`); decides a pending id or creates and decides a request |
| `device.power` | yes | `authorize` (one-time, idempotent per `requestId`) and `report` phases for boot/shutdown |
| `workload.attach` | yes | pid + start time of the launched build; verified by markers |

`productionScope` gates `lease.acquire`/`lease.renew` (`simulators`) and `workload.submit`/`workload.start`
(`workloads`) in the default namespace (`production_not_activated`); give-backs are never gated.
`workload.submit` accepts an optional `execution` request; `workload.start` returns `launchAuthorized`.
See docs/production-activation.md.

## 10. Protocol v5 additions (M7-B, lifecycle in M7-B.1)

Additive: the daemon accepts v2 to v5; existing methods keep their semantics. Every `cleanup.*` method is
for Loadvian's app or, since M10 (D-246), `loadvian cleanup` next to the daemon; the claimed `surface` must equal
the verified one (otherwise `untrusted_approval_surface`) and needs no session. The owner is `appInstanceId` + peer pid + peer process
start time; the generation is the daemon instance id.

| Method | Notes |
|---|---|
| `cleanup.reserve` | `kind` `derived_data` (target: project folder name) or `simulator` (canonical upper-case UDID), `planId`, `operation` (`trash_derived_data` / `delete_unavailable_simulator` / `delete_build_products`, M10: an older service cannot decode it and refuses), `appInstanceId`, `ttlSeconds` ≤ 120. Atomic with the workload (DerivedData) or lease (simulator) state. Refused with `cleanup_target_managed`, `cleanup_active_work`, `cleanup_reservation_conflict`, `invalid_identifier`, `store_unavailable` |
| `cleanup.begin` | `reservationId`, `appInstanceId`, `generation`, `kind`, `target`, `operation`, `identity` (required for DerivedData: root and target `st_dev`/`st_ino`). Moves *reserved* → *executing* (persisted with the identity, no TTL). Repeating it for the same started operation returns `replayed: true`. `cleanup_reservation_not_found`, `cleanup_owner_mismatch`, `cleanup_generation_mismatch`, `cleanup_state_conflict`, `invalid_params` |
| `cleanup.finish` | `outcome` `not_started`/`completed` (record removed; `not_started` also gives back a *reserved* entry) or `uncertain` (kept, `reason`). The same report again returns `replayed: true`. After a restart the original owner may report `completed`/`not_started` for its `daemon_restart` record. M10: `uncertain` on it says that the owner ended without knowing the result; only then may it reconcile |
| `cleanup.reconcile` | `resolution` `completed`/`not_applied`/`preserved`/`acknowledged` for an *uncertain* (or orphaned executing) record; releases it. Refused with `cleanup_owner_active` unless the caller is the original owner or the owner process verifiably exited. The owner of a `daemon_restart` record gets `cleanup_state_conflict` until it reported through `finish` (TD-M7B-01) |
| `cleanup.release` | Gives back a *reserved* (not executing) reservation of the same owner |
| `cleanup.list` | Generation, the current records (bounded, with `identity` and `ownerState`) and `ledger` (`ok`/`unavailable`, `ledgerReason`); retries an unreadable ledger first |

While any record is *reserved*, *executing* or *uncertain*, `workload.submit`, `workload.start` and FIFO
admission are held (`cleanup_reserved`, retryable); for a simulator target, lease acquire/renew, pool
selection, enroll/unenroll, quarantine resolution and `device.power` authorization refuse the device.
Stored records become *uncertain* when the daemon starts. The daemon never deletes anything.
`cleanup.list` also returns `executionAvailable` (additive since v1.4.0): whether this service grants holds that delete build output. It says nothing about package caches: `cleanup.reserve` with `clean_package_cache` (additive since v1.5.0, no version change) is granted in the default namespace for the targets `composer` and `swiftpm` only and refused with `cleanup_namespace_refused` for every other tool (D-417). A 1.4.0 service does not know the operation and refuses it. Since D-290 the default namespace follows `CleanupReleaseGate`; while it is closed, the following holds. `cleanup.reserve` is refused with `cleanup_namespace_refused` in the default namespace (D-158): holds exist
only in isolated test namespaces. Workload refusals carry `args.cause` (`cleanup_in_progress` or
`ledger_unavailable`); for older clients the original cause moves to `args.detail`.

**Mixed versions (D-155).** A v5-only error code is never sent to a v2–v4 request: it is mapped to the
retryable `server_busy` with `args.cause` set to the original code, which every older client decodes.
Version negotiation is unchanged.

## 11. Protocol v6 additions (M8-F.2A, D-205–D-207)

Additive: the daemon accepts v2 to v6; existing methods keep their semantics. The six methods below own
AI storage history and the AI project registry in the authoritative store (schema v6). Each requires
`TrustedSurfacePolicy.verifyHistory`: Loadvian's app next to the daemon, or the `loadvian` CLI next to it
running the `storage` command group (never `mcp`); otherwise `untrusted_approval_surface`. No session, no
lease/workload/production authority. Writes need normal mode (`recovery_mode`, `store_unavailable`,
`shutting_down` otherwise). Validation failures are `invalid_params` with `args.reason` (and `args.field`).

| Method | Notes |
|---|---|
| `ai_history.save` | `scanId`, `snapshots` (1–3 JSON payload strings, ≤ 64 KiB each, one per family, same `scanId`). Validated by `AISnapshotValidation` (D-206), re-encoded canonically, inserted with retention pruning in one transaction; all or nothing. Result: `snapshotIds`, `prunedSnapshots`, `provenance: client_reported_validated` |
| `ai_history.list` | `family` (required), `completeOnly`, `limit` ≤ 100, `before` keyset cursor (`completedAtMs`, `id`). Newest first, ≤ 640 KiB per page measured as the payloads' encoded (escaped) size plus a per-row overhead, so a page always fits the 1 MiB response frame (at least one row; D-208), `next` cursor when more rows exist |
| `ai_history.reset` | `confirm` must be `true` (`confirmation_required`). Deletes Loadvian's own snapshots only; result `deletedSnapshots`, `providerDataTouched: false` |
| `ai_projects.list` | Active registrations: id, display name, provider, registration time and canonical root (trusted surfaces only; the CLI never prints it) |
| `ai_projects.register` | `displayName`, `root` (absolute), optional `provider`. The daemon canonicalizes the root with `realpath` + `lstat` only (`root_not_absolute`, `root_not_a_directory`, `root_too_broad`, `root_too_long`); never lists it. `root_already_registered`, `project_limit_reached` |
| `ai_projects.unregister` | `projectId` (`prj_…`). Ends the registration; deletes no file. `project_not_found`, `project_already_unregistered` |

**Negotiation.** Clients send `daemon.hello` first. If the service's maximum is below 6 (Loadvian 1.1),
the client sends nothing else and reports an explicit "incompatible service" state; a service that is not
running is reported as such. A v5 request for a v6 method is refused with `method_requires_newer_protocol`
before any handler runs. Request frames may be up to 320 KiB (was 256 KiB).

**Mixed versions.** v1.1 apps and CLIs (protocol 5) work unchanged against a v1.2 daemon. A v1.2 app against
a v1.1 daemon negotiates v5 for everything else and shows history as incompatible. A v1.2 CLI sends protocol
6 and is refused by a v1.1 daemon with `unsupported_protocol_version` (upgrade the app as a whole).

## 12. Protocol v7 additions (M9, D-216)

Additive: the daemon accepts v2 to v7. The five methods below hold one simulator while the client optimizes or restores it. Each requires `TrustedSurfacePolicy.verifyOptimization` (Loadvian's app, or the `loadvian` CLI next to the daemon running `optimize`; never `mcp`) and the claimed `surface` must match; otherwise `untrusted_approval_surface`. No session and no production activation: it is the user's own action on one simulator and grants no lease, workload or production authority. Wire format: `Sources/IPCKit/OptimizationMessages.swift`.

| Method | Notes |
|---|---|
| `optimization.reserve` | One hold per Mac. Refused for an active lease (`device_busy`, `active_lease`), a power operation, a managed device that is not `available`, a boot state other than Booted/Shutdown (`device_state_conflict`), an old simulator list (`device_not_observed`) and host work on the simulator: a process naming its UDID, a tracked execution, or work whose simulator cannot be told: an `xcodebuild` test run without exact `id=` destinations, or a simulator tool whose selector is not an exact UDID. The selector is read only where the tool itself reads it, per command (D-229): a UUID in app arguments, names, files, pairs or option values selects nothing, and an unknown command or option, a name, `booted`, `all` or a missing selector counts as work. A process list with a gap (a process that exists but cannot be read) is unknown and refuses |
| `optimization.begin` | Checks the work and the start of the simulator again, then `executing`: no expiry from here on. Idempotent |
| `optimization.finish` | `completed` and `not_started` release; `uncertain` keeps the hold. Idempotent |
| `optimization.reconcile` | `step: take_over`: the caller becomes the owner of an `uncertain` hold whose owner ended; it keeps blocking. `step: release`: only that owner ends it. Both need that no process works on the simulator |
| `optimization.list` | Holds with owner state, and the ledger status |

**Start of the simulator (M9-R3, D-235).** `reserve` and `begin` carry `session` (`processID`, `startMicroseconds` of the simulator's `launchd_sim`). The daemon reads it from its own process scan and refuses another one, or none, with `device_state_conflict` (`reason: session_changed`), and an unknown one with `device_busy` (`process_scan_unavailable`). A hold reserved without `session` is for a recovery and can never begin. The value is kept in memory; the persisted `planId` covers it, and a hold from before a restart of the daemon cannot begin anyway. A client refuses a service that does not return it.

While a hold exists, leases, power operations, enrollment changes and cleanup of that device are refused with the retryable `device_busy` (`optimization_in_progress`). Idle evidence from before the hold is discarded. Holds use the persisted reservation ledger of §10 (operations `optimize_simulator`, `restore_simulator`; schema unchanged); a started hold becomes `uncertain` when its owner or the daemon ends. `cleanup.*` neither lists nor releases them. Clients report an older service as outdated and change nothing.

While the ledger cannot be read, every simulator is refused (`device_busy`, `ledger_unavailable`), because an unread row may name any of them; the daemon reads it again about every 5 s. Renewing an active lease continues: a lease and a hold exclude each other.

**Limitation.** Loadvian cannot coordinate tools that do not use it. The daemon checks at reserve and again at begin, directly before the tool starts. Work that starts after that check, or that uses CoreSimulator without a visible command line, is not stopped.

## 13. Protocol v8 addition (M12, D-269)

Additive: the daemon accepts v2 to v8.

| Method | Notes |
|---|---|
| `ai_history.summary` | No parameters. `summary` is `AIHistorySummary` as JSON text: per family the number of saved measurements, the newest one, its totals only if it was complete, and growth (previous, 7 and 30 days); per registered project its name and share. Never a folder, file name, provider version or payload. `TrustedSurfacePolicy.verifyHistorySummary`: the app, or the `loadvian` next to the daemon running `storage`, `recommendations` or `mcp`. Changes nothing |

A client sends `daemon.hello` first and nothing else to a service below 8.
