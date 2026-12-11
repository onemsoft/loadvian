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
| Empty file / new | create v1 + v2 in one transaction, new random namespace id, epoch 1 | normal |
| `user_version = 1`, tag ok, `quick_check = ok` | migrate v1 → v2 in one transaction (§3a), then as below | normal |
| `user_version = 2`, tag ok, `quick_check = ok` | ready (namespace kind must match the daemon's: else **refused**, exit 69) | normal |
| `user_version > 2` | `unsupported_schema` → recovery | refused |
| foreign tables / wrong tag | `unsupported_schema` → recovery (file is not touched) | refused |
| `SQLITE_NOTADB`, `SQLITE_CORRUPT`, `quick_check ≠ ok` | `store_corrupt` / `integrity_check_failed` → recovery | refused |
| cannot open (permissions, I/O) | unavailable; daemon serves `daemon.status` only | refused |

Migration failure rolls back completely (fixture-verified: a new file stays at `user_version` 0 with no tables; a v1 file stays v1 without the new columns). There is no down-migration and no automatic repair; a store is **never deleted or recreated** by the tool.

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

## 3a. Schema v2 (Phase 04-A)

- `leases.authority_instance_id TEXT NOT NULL DEFAULT ''`: daemon lifecycle that issued the lease; part of the fencing contract (F-06). Pre-v2 rows get `''`, which never validates. Covered by the recreated `leases_identity_immutable` trigger.
- `sessions.last_request_seq INTEGER NOT NULL DEFAULT 0`: per-session mutation high-water mark (F-15); trigger `sessions_request_seq_never_decreases`.
- `PRAGMA journal_size_limit = 8 MiB`: truncates the WAL after checkpoints. It is **not** a hard bound on an active WAL (a long reader can keep it growing).

Timestamps are wall-clock milliseconds and **informational**. Expiry is driven by in-memory monotonic deadlines; after a restart all authority ends anyway (D-051), so no persisted timestamp is ever used as a deadline (D-052).

## 3b. Schema v3 (M4-B)

One-transaction v2→v3 migration: `managed_devices.ownership` accepts `user_enrolled`, protected by the
`managed_devices_ownership_immutable` trigger; new single-row table `production_activation`
(`enabled`, `scopes`, `changed_at_ms`, `approval_id`; `enabled = 0` ⇒ empty scopes), created disabled.
Approvals and executions are not persisted (in memory, D-080/D-096).

## 3c. Schema v4 (M7-B.1, D-150)

One-transaction v3→v4 migration adds `cleanup_operations` (`WITHOUT ROWID`): `id`, `kind`
(`derived_data`/`simulator`), `target`, `plan_id`, `operation`, `state` (`executing`/`uncertain` only),
`generation`, `app_instance_id`, `owner_pid`, `owner_start_us`, `uncertain_reason`, `created_at_ms`,
`updated_at_ms`. Only executing and uncertain cleanup operations are stored (at most 64 read); *reserved*
reservations stay in memory. On open every stored row is treated as *uncertain* (`daemon_restart`).
**Downgrade [O, Q-050]:** a v1.0 daemon refuses a v4 (or v5) store (`unsupported_schema` →
recovery). The v1.1 daemon migrates only stores it opens; the installed v1.0 production store is not touched
unless v1.1 is installed and run.

## 3d. Schema v5 (M7-B.2, D-157)

One-transaction v4→v5 migration (also applied after v3→v4 in the same transaction) adds four nullable
`INTEGER` columns to `cleanup_operations`: `root_dev`, `root_ino`, `target_dev`, `target_ino` (64-bit bit
patterns of `st_dev`/`st_ino`). `cleanup.begin` writes them for DerivedData before it returns; recovery uses
only these values. v4 rows keep `NULL` (identity unknown: never acted on automatically). No new table; the
v4 schema statements are unchanged. M7-D acceptance items: `docs/release-plan.md` §M7-D.

## 4. Transactions

| Operation | Writes (one transaction) |
|---|---|
| acquire (grant) | sequence above high-water mark → check session active, limits, device grantable, queue empty → `fence_generation += 1`, insert lease (epoch, fence, instance), availability `leased`, audit → idempotency record with the encoded response (all one transaction, F-03) |
| renew / release (v2) | sequence, then namespace + instance + epoch + device + generation + session + lease state → change, audit, idempotency record (one transaction) |
| release / expire / holder lost | lease `ended(reason)`, availability `reconciling`, audit |
| reconcile | `reconciling → available` (probe `idle`) or `→ quarantined` (bound reached / unknown), audit |
| restart | old sessions `authority_lost`, leases `authority_lost_restart`, devices `reconciling`, waiting queue cancelled |
| recovery acknowledge | see `recovery-model.md` §4 |

Fault injection (`StoreFaults`: I/O or busy before COMMIT, optionally per operation; point faults such as `idempotency.record`) proves rollback: a failed grant leaves fence, lease, availability, sequence and idempotency record unchanged.

## 5. Size

Measured sizes are in `phases/phase-04-report.md` §13. Growth is bounded by: sessions (256 active; ended rows retained), idempotency (64/session, deleted when a session ends), audit (10,000). Pruning ended sessions/leases is deferred (backlog).

## 7. Retention strategy (F-12, Phase 04-A — documented, not implemented)

Status: **strategy only**. No destructive pruning exists or will be added without an approved retention policy (Q-032).

- Bounded today: active sessions (256), idempotency (64 per session, removed when a session ends), audit events (newest 10,000), waiting queue (64 per pool), WAL size after checkpoints (`journal_size_limit`, soft).
- Growing today: ended sessions, ended leases, ended queue requests, daemon instance rows. Estimated growth is a few hundred bytes per row; at test-namespace volumes this is negligible.
- Proposed policy (for approval, M5 hardening): keep ended rows for N days (proposal 30) **and** at least the last M per device (proposal 100) so fence continuity checks keep evidence; never prune ownership evidence, the authority row, or anything referenced by an active row; prune in small transactions outside grants; record each pruning run in the audit log; offer an export before the first prune.
- Implementation boundary: until approved, the daemon only reports row counts in `daemon.status`; `loadviand recover` never deletes rows other than as documented in recovery-model §4.

## 3e. Pre-migration backup (M7-D, D-161)

Before migrating an existing store (`user_version` 1–4) `open` writes `authority.pre-v5-from-vN.sqlite3` in the
state directory: `VACUUM INTO` on the store's own connection (consistent snapshot, committed WAL frames
included), `0600`, fsynced, verified read-only (`quick_check`, `user_version = N`), then renamed into place
(one file per source version, replaced atomically). Refused above 256 MiB or without store size + 64 MiB free.
Any backup failure means no migration (`migration_failed`, original unchanged). `PRAGMA data_version` is
compared inside the migration transaction; a commit by another connection after the backup aborts it. A new
store and a current store get no backup. Upgrade/rollback procedure: `docs/upgrade-and-rollback.md`.
Verified with stores generated by the v1.0.0 source (`Tests/StateStoreTests/Fixtures/v1.0.0`, D-162).
