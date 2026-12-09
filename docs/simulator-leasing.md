# Simulator Pool & Leasing (Design)

Status: Phase 00-A revision (review findings R-004, R-013). Prior art: manzanas (in-memory leases, SIGSTOP warm pool), SimLease/Simurgh (journaled daemon, per-lease isolation; unlicensed, no code reuse), Voltline simlease (flock + JSON, budget), simvalet (SQLite, fenced leases), anivaros simlease (purpose pools, UDID-in-argv detection). See `competitive-analysis.md`.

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
