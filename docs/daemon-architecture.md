# Daemon Architecture (`loadviand`)

Status: Phase 04; Phase 05 added the workload coordinator (§8). Labels: **implemented** (code exists), **fixture-verified** (unit/integration tests with synthetic data), **live-verified** (exercised on the reference Mac), **deferred** (later phase).

## 1. Role

`loadviand` is the single per-user authority for leasing state. Every client (CLI today; MCP server and app later) talks to it over one versioned Unix socket (D-013). In Phase 04 it runs **in the foreground only**: there is no LaunchAgent, no `launchctl`, no auto-start (deferred to a later phase with its own approval).

```
 loadvian (CLI) ──┐                         ┌── LeaseAuthority ── StateStore (SQLite WAL)
 tests      ─┼── Unix socket (0600) ── DaemonServer ── RequestRouter ─┤
 (later MCP)─┘   length-prefixed JSON   accept / serve / tick loops   └── SnapshotCache (read-only collectors)
```

| Module | Responsibility | Status |
|---|---|---|
| `LeaseKit` | Pure domain: reason codes, records, timing/limits, transition tables, fence validation, invariant checker | implemented, fixture-verified |
| `StateStore` | SQLite wrapper, schema v2 (04-A), transactions, DB-level invariants, recovery entry/acknowledgement | implemented, fixture-verified |
| `IPCKit` | Protocol envelopes, framing, Unix socket, peer credentials, runtime paths, instance lock, rate limiter, client | implemented, fixture-verified |
| `SRMDaemon` | `LeaseAuthority` (sessions, leases, queue, reconcile), `RequestRouter`, `DaemonServer`, `SnapshotCache`, configuration | implemented, fixture-verified |
| `loadviand` | Executable: `run`, `recover [--acknowledge]`, `version` | implemented, live-verified (test namespace) |
| `SRMCLI` | `daemon status`, `pool list`, `sessions list`, `leases list/inspect/acquire/renew/release` | implemented, live-verified (test namespace) |

## 2. Startup sequence

1. Resolve paths. State dir default: `~/Library/Application Support/Loadvian/authority`; runtime dir default: `$TMPDIR/loadvian` (per-user, short enough for `sun_path`, 104 bytes). Both overridable (`--state-dir`, `--runtime-dir`). **A test namespace (04-A, F-05) requires both explicitly** and they are validated before anything is created: canonical paths (deepest existing ancestor through `realpath`, `.`/`..`, trailing slash; dangling symlinks refused) must not equal, contain or lie inside a production location or the product folder, and must not overlap each other.
2. `SecureDirectory.ensure`: create with `0700` if missing; if present it must be a real directory (no symlink), owned by the euid, and not group/other accessible. It is **never** re-permissioned or chowned; a bad directory is a start failure (`state_directory_insecure`).
3. `InstanceLock`: `flock(LOCK_EX|LOCK_NB)` on `loadviand.lock` (must be an own, private, single-link regular file, 04-A). If held → exit **75** (`already_running`). An existing daemon is never signalled or terminated, even if its identity is uncertain.
4. `StaleSocket.clear` (only while holding the lock): remove the socket path only if it is a socket node, owned by this uid, and `connect()` is refused. Anything else (regular file, foreign owner, live listener) → start failure, nothing removed.
5. Open the store (§ state-store.md). Outcomes: ready, recovery (store preserved, mutations refused), unavailable (cannot open; daemon still serves status), refused (namespace mismatch → exit 69).
6. Register the instance (`daemon_instances`), then **end all authority of previous instances** (D-051): their sessions become `authority_lost`, their active leases end `authority_lost_restart`, and those devices move to `reconciling`. Queue entries of old sessions end. A restart never restores authority.
7. Bind (under `umask 077`) and listen (`0600` socket), record the socket's device/inode, start accept loop, tick loop, snapshot refresher.

## 3. Threads and concurrency

- Accept loop: `poll` with timeout, checks shutdown flag; admits up to `maxConnections` (32), rejecting extra peers with `connection_limit`.
- One serving thread per connection (bounded by the connection limit), blocking I/O with `poll`-based idle (30 s), frame (5 s) and write (5 s) timeouts.
- Tick loop (default 1 s, `--tick-ms` in tests): **cleanup only** (04-A, F-01): ends expired leases, idle/over-lifetime sessions and queue waits, retries failed transitions with bounded backoff (250 ms → 30 s, F-02), grants FIFO, collects one reconcile probe batch; invariant check every 60 s. Validity is decided at each request boundary, not by the tick.
- Reconcile probes run on a dedicated serial queue **without** the authority lock; results apply only to the same reconciliation episode (state, since, fence); at most one batch in flight; the reconcile bound quarantines even if a probe hangs (F-10).
- All state transitions go through `LeaseAuthority`, serialized by a lock, and every write is one `BEGIN IMMEDIATE` transaction. Deadlines live in memory only (`CLOCK_MONOTONIC_RAW`, so sleep counts toward expiry, D-052).
- Snapshot cache refresh runs on its own task and never blocks leasing.

## 4. Shutdown

`SIGTERM`/`SIGINT` are handled by a `DispatchSource` on a separate queue (never in a signal handler). Lifecycle (04-A, F-08): `created → running → draining → stopped`. Draining refuses new connections, sessions and mutations (`shutting_down`), gives in-flight requests half the grace period, then shuts down tracked client sockets and waits for the rest; the authority then records the stop (clean only if drained) and closes the store itself, so later callbacks get `store_unavailable` instead of touching a closed handle. Only **our own** socket node (same device/inode) is removed; the lock is released. Leases of a clean stop still lose authority on the next start (D-051); clean vs. crash only changes audit text.

`SIGKILL` / crash: lock is released by the kernel; the socket file stays and is removed by the next start's stale-socket rule.

## 5. Namespaces

| Namespace | Managed devices | Mutating methods | Observation |
|---|---|---|---|
| `default` | none (Phase 04) | refused: `not_test_namespace` | real devices listed read-only as `unmanaged` |
| `test` (`--test-namespace --fixture pool.json`) | synthetic fixtures only, IDs must start with `synthetic-` | allowed | disabled |

A name or UDID match never makes a real device managed (D-053). Real devices stay unmanaged and protected.

## 6. Exit codes

| Code | Meaning |
|---|---|
| 0 | clean shutdown / `recover` success |
| 64 | usage error |
| 69 | start failure (insecure directory, socket problem, namespace mismatch, store refused) |
| 75 | another instance holds the lock |

## 7. Not in Phase 04 (deferred)

LaunchAgent, auto-start, socket activation, XPC, TCP, MCP server, app/menu bar, simulator create/boot/clone/shutdown/erase/delete, SimSlim optimize/restore, storage cleanup, process termination.

## 8. Workload coordinator (Phase 05)

`WorkloadCoordinator` lives in `loadviand` next to `LeaseAuthority` (lock order coordinator → authority). It owns admission, reservations and the FIFO workload queue in memory (D-080); the 1 s tick loop also drives its deadlines and queue re-evaluation. Admission signals come from `SnapshotCache.hostSignals` (pressure, swap-out and CPU rates, home-volume capacity), refreshed in the background at most every 5 s. `--policy-fixture <absolute file>` (test namespace only) replaces the host sampler with a JSON fixture that is re-read on every refresh. The daemon never runs, signals or terminates workload processes (D-081). See `build-coordinator.md`.
