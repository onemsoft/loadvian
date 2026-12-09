# State Store (SQLite WAL)

Status: Phase 04, **implemented, fixture-verified** (`StateStoreTests`). Module `StateStore`, system `SQLite3` only (no dependency, D-024).

## 1. File and connection

- Path: `<state-dir>/authority.sqlite` (+ `-wal`, `-shm`). State dir `0700`, validated, never re-permissioned.
- Opened with `SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW`; one connection per daemon, serialized by a lock.
- Pragmas: `journal_mode=WAL`, `synchronous=FULL`, `foreign_keys=ON`, `trusted_schema=OFF`, `busy_timeout` (default 2 s; `store_busy` on expiry, retryable).
- **Every write is one `BEGIN IMMEDIATE … COMMIT` transaction**; any error rolls back. Reads outside writes see a consistent WAL snapshot.
- The daemon is the only writer. A same-user process can still write the file (cooperative boundary, `security-model.md`); DB triggers and the invariant checker detect such writes, they do not prevent them.

## 2. Open sequence

1. Read-only probe: `user_version`, table set, `quick_check`, `schema_meta.application = simulator-resource-manager.authority`.
2. Outcomes:

| Finding | Result | Mutations |
|---|---|---|
| Empty file / new | create v1 in one transaction, new random namespace id, epoch 1 | normal |
| `user_version = 1`, tag ok, `quick_check = ok` | ready (namespace kind must match the daemon's: else **refused**, exit 69) | normal |
| `user_version > 1` | `unsupported_schema` → recovery | refused |
| foreign tables / wrong tag | `unsupported_schema` → recovery (file is not touched) | refused |
| `SQLITE_NOTADB`, `SQLITE_CORRUPT`, `quick_check ≠ ok` | `store_corrupt` / `integrity_check_failed` → recovery | refused |
| cannot open (permissions, I/O) | unavailable; daemon serves `daemon.status` only | refused |

Migration failure rolls back completely (fixture-verified: `user_version` stays 0, no partial tables). There is no down-migration and no automatic repair; a store is **never deleted or recreated** by the tool.

## 3. Schema v1

| Table | Purpose | Notable constraints |
|---|---|---|
| `schema_meta` | application tag, version, created | – |
| `authority` | single row: namespace id/kind, epoch, recovery reason | epoch never decreases; namespace immutable (triggers) |
| `daemon_instances` | instance id, pid, boot session uuid, clean shutdown | – |
| `clients` | peer uid/pid/start time, kind | no arguments, no environment, no paths stored |
| `sessions` | token **hash**, bound flag, state, idle timeout | state ∈ 5 values; ended ⇔ `ended_at_ms`; never reactivates |
| `pools` | pool names | – |
| `managed_devices` | synthetic fixtures only (`ownership = 'synthetic_fixture'`), `fence_generation` | fence never decreases |
| `device_availability` | availability state, reason, since, reconcile attempts | `unmanaged` is never stored (only observed) |
| `queue_requests` | FIFO by `seq` | one waiting entry per (session, pool) |
| `leases` | device, session, epoch, fence, state, TTL, end reason | one active per device (partial unique index); `(device, fence)` unique; never reactivates; identity immutable |
| `ownership_evidence` | why a device is managed | append-only (update/delete triggers) |
| `idempotency` | (session, request id) → method, params digest, response | bounded 64 per session |
| `audit_events` | append, pruned to the newest 10,000 | – |

Timestamps are wall-clock milliseconds and **informational**. Expiry is driven by in-memory monotonic deadlines; after a restart all authority ends anyway (D-051), so no persisted timestamp is ever used as a deadline (D-052).

## 4. Transactions

| Operation | Writes (one transaction) |
|---|---|
| acquire (grant) | check session active, limits, device grantable, queue empty → `fence_generation += 1`, insert lease (epoch, fence), availability `leased`, audit, idempotency |
| renew | lease active + session match + fence/epoch match → new expiry, `renew_count += 1`, audit |
| release / expire / holder lost | lease `ended(reason)`, availability `reconciling`, audit |
| reconcile | `reconciling → available` (probe `idle`) or `→ quarantined` (bound reached / unknown), audit |
| restart | old sessions `authority_lost`, leases `authority_lost_restart`, devices `reconciling`, waiting queue cancelled |
| recovery acknowledge | see `recovery-model.md` §4 |

Fault injection (`StoreFaults.failNextWrites`) proves rollback: a failed grant leaves fence, lease and availability unchanged.

## 5. Size

Measured sizes are in `phases/phase-04-report.md` §13. Growth is bounded by: sessions (256 active; ended rows retained), idempotency (64/session, deleted when a session ends), audit (10,000). Pruning ended sessions/leases is deferred (backlog).
