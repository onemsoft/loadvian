# Recovery Model

Status: Phase 04, **implemented, fixture-verified** (`StateStoreTests`, `AuthorityTests`, `MultiProcessTests`). Extends `security-model.md` §4 and `architecture.md` §5 (R-004).

## 1. Principles

1. **Never discard state silently.** The store file is never deleted, truncated, recreated or "repaired" by the tool.
2. **Uncertainty removes authority, it never grants it.** Restart, recovery and clock anomalies end or freeze leases; nothing becomes `available` without a positive idle observation.
3. **No destructive recovery.** Recovery does not erase, reset, shut down or reassign simulators, does not kill processes, and does not combine "reset" with normal admission.
4. **Exit from recovery is explicit and offline**: `loadviand recover --acknowledge` while the daemon is stopped.

## 2. Triggers

| Trigger | Detected by | Reason code |
|---|---|---|
| File is not a database / corrupt page | open, `SQLITE_NOTADB`/`SQLITE_CORRUPT` | `store_corrupt` |
| `quick_check` / `integrity_check` not ok | open; `recover` | `integrity_check_failed` |
| Newer or foreign schema | open | `unsupported_schema` |
| Migration error | open (rolled back) | `migration_failed` |
| Invariant I1–I8 violated | startup and every 60 s | `invariant_violation` |
| Fence of a device below a lease's fence | invariant checker | `fencing_continuity_lost` |
| Write failure (`SQLITE_FULL`, `SQLITE_IOERR`, read-only) | any write | `persistence_failure` |

## 3. Behaviour in recovery mode

- `lease.acquire/renew/release`, `queue.cancel`, `pool.resolve_quarantine` → `recovery_mode` (not retryable).
- Read methods keep working; `pool.list` shows every managed device with **effective** availability `quarantined` (stored rows are left unchanged as evidence).
- Expiry, reconcile and queue grants stop (no writes).
- `daemon.status` reports `authority.mode = recovery` and the reason.
- Store unavailable (cannot be opened at all): daemon answers `daemon.hello/status` only, every other method → `store_unavailable`.

## 4. `loadviand recover`

```
loadviand recover [--state-dir D] [--test-namespace]             # diagnose only, exit 0 normal / 1 recovery
loadviand recover --acknowledge [--state-dir D] [--test-namespace] # one transaction, below
```

Preconditions: instance lock free (daemon stopped, else exit 75 and nothing changes); full `PRAGMA integrity_check = ok` (else exit 70, nothing committed). A store that cannot be opened or fails integrity is **not** handled automatically: preserve it, move it aside manually, and start with a fresh store (new namespace id → every old fence becomes invalid). This manual path is documented, not automated (Q-029).

Acknowledgement transaction:

1. All active leases → `ended(revoked_recovery)`.
2. All active sessions → `authority_lost`; waiting queue entries → `cancelled`.
3. All managed devices → `quarantined(revoked_recovery)` — never `available`.
4. `fence_generation := max(fence_generation, max lease fence)` per device (continuity).
5. `epoch += 1` (every previously issued fence becomes `stale_epoch`).
6. Clear the recovery reason, audit `recovery.acknowledged`.
7. Re-run the invariant checker; if violations remain, re-enter recovery and exit 1.

Devices then leave quarantine only through explicit resolution. In Phase 04 that exists **only in the test namespace** (`pool.resolve_quarantine`, synthetic devices); the production surface needs a trusted approval surface (Q-016).

## 5. Restart (no corruption)

Every start ends all authority of previous instances (D-051): sessions `authority_lost`, leases `authority_lost_restart`, devices `reconciling`, queue cancelled. Reconnecting clients must open or resume a session and acquire again; their old fences are refused (`lease_not_active`). Clean vs. crash and reboot (`kern.bootsessionuuid` change) are recorded in the audit trail only; the outcome is the same.

## 6. Clock anomalies

- Deadlines are monotonic (`CLOCK_MONOTONIC_RAW`, includes sleep). A wall-clock jump does not shorten or extend a lease (fixture-verified with `ManualClock.adjustWallClock`).
- Wall vs. monotonic divergence > 2 s is counted in `daemon.status.clock.wallClockAdjustments`; sleep (monotonic-raw advancing faster than uptime) is counted in `sleepIntervalsDetected` and audited; neither grants authority.

## 7. Reconciliation and quarantine

After any lease end the device is `reconciling`. The workload probe answers `idle | busy | unknown`. In production it is `UnverifiedWorkloadProbe`, which always answers `unknown` (S-01 not verified: missing attribution is not inactivity). Therefore every production reconciliation ends **immediately** in `quarantined(workload_unknown)` — by design. `busy` is re-checked every 5 s and becomes `quarantined(reconcile_timeout)` after the bound (10 min). Only the test-namespace fixture probe can answer `idle`.

```
leased ──end──▶ reconciling ──idle──▶ available
                    │  ▲ busy (retry every 5 s)
                    └──┴─ unknown (at once) / busy past bound ──▶ quarantined ──explicit resolution (test only)──▶ available
```

## 8. Phase 04-A additions

- **Deadline failures (F-02).** A failed expiry/session/queue transition keeps its deadline, is counted (`daemon.status.health`) and retried with bounded backoff; boundary checks keep refusing the affected authority meanwhile. A persistence failure still enters recovery mode.
- **Restore (F-06).** Restoring an older database copy repeats `(namespace, epoch, device, generation)`, but every daemon start has a new random authority instance id and registration ends earlier sessions and leases, so no token from before the restore validates. Fixture-verified on isolated SQLite files.
- **Migration.** v1 → v2 runs in one transaction on open; a failure leaves the v1 file untouched and the daemon starts in recovery (`migration_failed`).
- **Shutdown (F-08).** An undrained stop is recorded as unclean (`previousShutdownClean = false` on the next start); the store is closed by the authority, never under a running request.

## 10. Interrupted storage cleanup (M10)

Recovery reads the operation's record, the staging folder and the approved identities. It puts a complete folder back when its name is free and the project folder is the approved one, and otherwise reports what is there. It deletes nothing but its own empty staging entry, repeats no removal, and can be run any number of times. States: `storage-cleanup.md` §10.4.

## 9. Interrupted simulator optimization (M9)

A started operation leaves two traces: the daemon's hold (`uncertain`) and the client's record (`applying`/`restoring`) with the previous state. Either one alone blocks a new optimization of that simulator. `loadvian optimize recover <UDID>` resolves both from the state that is read from the simulator (`docs/simslim-integration.md` §10.4). Losing the store does not lose the previous state, and losing the record does not release the hold.

| Interruption or failure | Left behind | Next step |
|---|---|---|
| Record cannot be written before the start | Nothing ran; hold released | Try again |
| Crash or timeout while services are stopped | Record `applying`, hold `uncertain`, some services stopped | `recover`, then restore; a restart of the simulator alone also brings everything back |
| Client ends while it waits for the restart, or the simulator is shut down and not started | Record `restoring`, hold `uncertain` | Start the simulator, then `recover`; it refuses while the simulator is off (D-238) |
| Simulator restarted by something else while commands ran | Record `applying`, hold `uncertain`; a command may have reached the new start | `recover`: closes the record, or keeps it as `partial` for the new start when services are missing there (D-235) |
| Simulator restarted before the first command | Nothing ran; hold released, approval void | New preview |
| Simulator deleted meanwhile | Nothing of the operation | `recover` closes the record |
| Result read, record not written | Reported as `uncertain`, never as success (D-237); record `applying`/`restoring`, hold `uncertain` | `recover` |
| Crash during `recover`, before or after the record | Hold `uncertain`, owned by the ended process | `recover` again |
| Release or finish not confirmed | Correct record, hold kept; an operation reports `uncertain` | `recover` |
| Ledger unreadable | Every simulator blocked | Automatic retry; otherwise repair the store |
| Client held up until after its hold ended | The record of the next operation, untouched | None: the late write is refused (D-228) |
| Record missing, unreadable or written by another operation | Hold and file kept, nothing guessed | Delete the simulator in Xcode, then `recover` |
