# Simulator Pool & Leasing (Design)

Status: Phase 00-A revision (review findings R-004, R-013); §9 Phase 04 implementation. Prior art: manzanas (in-memory leases, SIGSTOP warm pool), SimLease/Simurgh (journaled daemon, per-lease isolation; unlicensed, no code reuse), Voltline simlease (flock + JSON, budget), simvalet (SQLite, fenced leases), anivaros simlease (purpose pools, UDID-in-argv detection). See `competitive-analysis.md`.

## 1. Concepts

| Concept | Definition |
|---|---|
| Device | A CoreSimulator device (UDID) in the default set or a managed custom set |
| Ownership | `user` (pre-existing; never mutated without per-device approval), `managed-pinned` (user enrolled it), `managed-disposable` (created by the tool; durable creation record required) |
| Pool | Named group with a selector (device type, runtime, profile) and limits |
| Lease | Exclusive right of one client session to one device for a TTL, with a fence token |
| Client session | Registered caller (CLI invocation, MCP server process, GUI) identified by pid + process start time + agent label |
| Project | Logical owner used for quotas and build identity |
| Reservation | Future-dated hold on a pinned device |
| Profile | `dev-light` (SimSlim slim if available, reuse allowed) or `qa-full` (stock services, fresh or reset state) |
| Warm device | Booted, idle, managed device kept for reuse until idle TTL |

## 2. Separating the lease from the device (R-013)

A lease has its own lifecycle; the **device** has an availability state. Lease expiry never makes a device available by itself.

Lease states: `queued → active → (renewed)* → ended(reason: released | expired | holder_lost | revoked)`

Device availability states:

| State | Meaning | Grantable? |
|---|---|---|
| `available` | Managed, workload known idle, state known | Yes |
| `leased` | Active lease | No |
| `reconciling` | Lease ended; checking for leftover workload | No |
| `quarantined` | Workload or ownership uncertain, or reconciliation failed | No — requires explicit user action |
| `resetting` | Reset policy running | No |
| `unmanaged` | `user`-owned or unknown | Never (observed only) |

Reconciliation after a lease ends (any reason):
1. Look for processes still referencing the UDID: `xcodebuild`, `xctest`, `simctl` with the UDID in argv; app/test processes inside the device's `launchd_sim` tree beyond the idle baseline (attribution confidence must be `high`, otherwise → quarantine).
2. If none and device state matches expectation → apply reset policy → `available` (or shutdown).
3. If leftover workload exists → stay `reconciling`, re-check with backoff up to a bound (hypothesis: 10 min). Never kill those processes.
4. If still uncertain after the bound, or attribution is not `high` → `quarantined` with reasons; the user resolves it (inspect, release, or reset with approval).

Nothing is automatically released to another holder, erased, deleted, shut down or reassigned while workload status is uncertain.

TTL default 30 min, max 8 h; heartbeat/renew every TTL/3; 2 min grace after TTL before the lease ends.

## 3. Liveness and crash recovery

- Client identity: pid **and** process start time (guards against PID reuse), via `proc_pidinfo(PROC_PIDTBSDINFO)`.
- MCP leases are bound to the MCP process by default; when it exits, the lease ends with `holder_lost` and the device goes to `reconciling`.
- Daemon restart: load state, reconcile against `simctl list -j`:
  - lease active + device missing → lease `ended(lost)`, record kept, client notified.
  - managed device booted without lease → `reconciling` (not "orphan → shutdown").
  - `user` devices → never touched.
- If the state store cannot be trusted → degraded mode (`architecture.md` §5); every managed device becomes `quarantined` until reconciliation succeeds.
- Durable ownership: creation of a `managed-disposable` device is recorded **before** the create call (intent) and confirmed with the exact UDID after it; the same pattern as the benchmark journal (`benchmarks/scripts/lib/journal.sh`). A name prefix alone never proves ownership.

## 4. Reset policies (on release, only from a known-idle state)

| Policy | Action | Allowed on |
|---|---|---|
| `keep` | Leave booted as warm | managed |
| `uninstall-apps` | `simctl uninstall` the bundle IDs installed during the lease (tracked) | managed |
| `shutdown` | `simctl shutdown` | managed |
| `erase` | `simctl shutdown` + `simctl erase` — irreversible | `managed-disposable`; `managed-pinned` only with per-device opt-in |
| `delete` | `simctl delete` — irreversible | `managed-disposable` only |

`erase` and `delete` are destructive operations and follow the authorization rules in `security-model.md` (disabled until a trusted approval surface exists, except for disposable devices whose creation the tool recorded).

## 5. Warm pool

- Target warm count per pool, bounded by the policy engine; reuse first.
- Idle TTL (hypothesis: 5 min), then shutdown of managed idle devices.
- SIGSTOP parking (manzanas) is not adopted in v1: it saves CPU but not RAM, and RAM is the binding constraint on the reference host [V]. Re-evaluate with benchmarks.

## 6. Cooperative enforcement boundary

Leasing is **cooperative**. Fence tokens protect operations that go through the daemon: a holder whose lease ended cannot act on a re-granted device **through the managed API**. They cannot stop a process from calling `xcrun simctl` or `xcodebuild` directly.

| Scenario | Handling |
|---|---|
| Two clients request the same pool | Daemon serializes; one grant, one queued |
| Two daemons started | Pid-file `flock`; the second exits |
| Daemon down, mutating CLI call | Refused with an actionable error |
| Agent calls `simctl`/`xcodebuild` directly on a leased UDID | Not preventable. Best-effort detection by scanning argv of `xcodebuild`/`xctest`/`simctl` → "lease violation" event |
| Agent uses `-destination 'name=…'` | May pick a leased device. Mitigation: agent instructions and the `exec` wrapper injecting `-destination id=` |

An opt-in audit shim (PATH wrapper for `xcrun`/`xcodebuild`) may be evaluated in Phase 07; never installed silently.

## 7. Agent interface (MCP tools)

`lease_acquire`, `lease_renew(id, fence)`, `lease_release(id, fence)`, `lease_status`, `pool_status`, `resources_snapshot`, `host_top_consumers`, `build_slot_acquire`, `build_slot_release`, `exec_env(lease)`. Responses include the policy `decision` and `reasons`. No destructive tools over MCP.

## 8. Data model (initial)

```
leases(id, device_udid, client_id, project_id, pool, profile, fence, state, end_reason,
       granted_at, expires_at, last_heartbeat_at, reset_policy)
devices(udid, name, runtime, device_type, ownership, availability, quarantine_reason,
        created_by_tool, creation_intent_id, pool, slim_state, last_seen_state)
ownership_records(id, intent_at, udid, name, device_type, runtime, confirmed_at)   -- append-only
queue(id, client_id, request_json, kind, priority, enqueued_at, last_poll_at)
clients(id, pid, pid_start_time, kind, agent_label, created_at, last_seen_at)
```

## 9. Phase 04 implementation (what exists now)

Labels: **implemented**, **fixture-verified**, **live-verified** (reference Mac, test namespace), **deferred**. Details: `daemon-architecture.md`, `ipc-protocol.md`, `state-store.md`, `recovery-model.md`.

### 9.1 Scope actually built

| Item | Status |
|---|---|
| Foreground `loadviand`, single instance (`flock`), Unix socket | implemented, fixture-verified, live-verified (test namespace) |
| Sessions (bound / unbound, token hash, idle expiry) | implemented, fixture-verified |
| Exclusive leases with TTL, grace, renew, release, fencing | implemented, fixture-verified, live-verified (CLI, test namespace) |
| FIFO queue per pool, bounds, coalescing | implemented, fixture-verified |
| Reconciling / quarantine / test-only resolution | implemented, fixture-verified |
| Restart ends authority, recovery mode, `loadviand recover` | implemented, fixture-verified, live-verified (SIGKILL + restart) |
| Managed real devices, reset policies, warm pool, creation journal, MCP tools, exec wrapper | **deferred** (Phase 05+ with separate approval) |

The data model of §8 was a sketch; the implemented schema is in `state-store.md` §3 (ownership is `synthetic_fixture` only).

### 9.2 Device availability (implemented)

```
              enroll (fixture, idempotent; never resets an existing row)
                          │
                          ▼
   ┌───────────────▶ available ──grant──▶ leased
   │                                        │ release / expire+grace / session end /
   │ idle observed                          │ holder lost / restart / recovery-ack*
   │                                        ▼
   └──────────────────────────────── reconciling ──unknown / busy past bound──▶ quarantined
                                                                                   │
                                     explicit resolution (test namespace only) ◀───┘
   unmanaged: observed real devices; no transitions at all
   * recovery acknowledgement moves every device straight to quarantined
```

Allowed transitions are a table (`AvailabilityTransitions`); `leased → available` does not exist, so **released or expired never means available** (D-055).

### 9.3 Lease and session states

```
lease:   active ──release──▶ ended(lease_released)
                ──TTL + 120 s grace──▶ ended(lease_expired)
                ──session closed / expired / holder lost──▶ ended(session_closed | session_expired | holder_lost)
                ──daemon restart──▶ ended(authority_lost_restart)
                ──recovery acknowledgement──▶ ended(revoked_recovery)
         ended is terminal (DB trigger)

session: active ──close──▶ closed
                ──no activity for 15 min──▶ expired
                ──connection closed (bound)──▶ holder_lost
                ──restart / recovery──▶ authority_lost
         every non-active state is terminal; resume never revives it
```

### 9.4 Fencing token

`{namespaceId, epoch, deviceId, generation}`. `generation` = per-device `fence_generation`, incremented in the grant transaction, never decreases (trigger), unique per device (index). `epoch` increases only on recovery acknowledgement. A new store has a new random `namespaceId`. Renew/release validate all four fields plus the lease's session: mismatches return `stale_fence`, `stale_epoch`, `lease_session_mismatch` or `lease_not_active`. CLI form: `ns:epoch:device:generation`.

### 9.5 Formal invariants

Checked at startup, every 60 s and after recovery acknowledgement (`InvariantChecker`); any violation enters recovery mode.

| Id | Invariant | Enforced by |
|---|---|---|
| I1 | ∀ device: \|{lease : lease.device = device ∧ lease.state = active}\| ≤ 1 | partial unique index + checker |
| I2 | lease.state = active ⇒ availability(lease.device) = leased | transaction + checker |
| I3 | availability(d) = leased ⇒ exactly one active lease on d | transaction + checker |
| I4 | ∀ lease: lease.fence ≤ device.fence_generation | grant transaction, no-decrease trigger, checker |
| I5 | lease.state = active ⇒ session(lease).state = active | session end cascades + checker |
| I6 | lease.state = active ⇒ lease.epoch = authority.epoch | recovery ack revokes all + checker |
| I7 | managed(d) ⇒ ∃ ownership_evidence(d) (append-only) | enroll transaction, append-only triggers, checker |
| I8 | queue.state = granted ⇒ ∃ lease(queue.lease_id) | grant transaction + checker |
| I9 | ended leases / non-active sessions never become active | triggers |
| I10 | lease identity (device, session, fence, epoch) is immutable | trigger |
| I11 | no device in the default namespace is managed; real devices are `unmanaged` | namespace rules, fixture `synthetic-` prefix |
| I12 | no persisted timestamp is used as a deadline | design (monotonic in-memory deadlines) |

### 9.6 Phase 04-A changes (lease timing, fencing, idempotency)

- Lease phases `active → grace → expired` (+ `ended`) are evaluated at every request from the monotonic clock (ipc-protocol §6a). Grace keeps the device reserved and allows renewal or surrender by the owning session only; it never authorizes new work and never terminates existing work. Expired leases are ended at the boundary and go to `reconciling`; they never become `available` automatically. A missing deadline fails closed.
- Fencing token v2: `{namespace, authorityInstanceId, epoch, deviceId, generation}`; validity additionally requires the lease and session identity (F-06).
- Mutations carry a per-session `sequence`; idempotency records commit with the mutation (F-03, F-15); replays report present authority (F-04).
- `lease.validate` is the operation-boundary check a managed workload calls before starting new work; `loadvian leases validate` exits 0 only while `authorized`.
- Still cooperative (§6): fencing protects calls that go through the daemon.

## 10. M4-B: user-enrolled real devices

Real devices are managed only after an explicit, exact-UDID enrollment approved on the trusted
surface (`user_enrolled`, immutable). They start in reconciliation and become `available` only with
fresh idle evidence (Shutdown, no host process reference, no tracked activity); `Booted` is unknown.
Leases of real devices need the `simulators` production scope. Boot/shutdown are single-use approved
power operations executed by the client. Details: docs/production-activation.md §4.
