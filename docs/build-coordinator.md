# Build & Workload Coordinator (Phase 05)

Status: Phase 05, **implemented, fixture-verified** (`PolicyKitTests`, `CoordinatorTests`, `CoordinatorServerTests`, `Phase05CLITests`) and **live-verified in the test namespace** with synthetic devices and fixture commands (2026-12-10). Real-world build orchestration and resource savings are **not verified**: no real build ran (brief §16). Policy numbers are hypotheses (D-082).

## 1. Components

```
 client (loadvian / later MCP, app)                         loadviand (single authority)
 ┌──────────────────────────────┐   v3 socket   ┌──────────────────────────────────────────────┐
 │ submit → (queue) → start     │ ────────────▶ │ RequestRouter                                │
 │ WorkloadExecutionAdapter     │               │  └─ WorkloadCoordinator (one lock)           │
 │  (fixture commands only)     │ ◀──────────── │       ├─ PolicyEngine (pure, PolicyKit)      │
 │ complete / cancel            │               │       ├─ LeaseAuthority.validate (fences)    │
 └──────────────────────────────┘               │       └─ SnapshotCache.policyObservation()   │
                                                 └──────────────────────────────────────────────┘
```

| Part | Role |
|---|---|
| `PolicyKit` | Pure, deterministic `PolicyEngine.evaluate(request, observation, load, state, configuration)`; reason codes; configuration |
| `WorkloadCoordinator` (SRMDaemon) | Atomic admission + reservation + FIFO queue; lease validation at boundaries; deadlines; re-evaluation on every release and tick |
| `SnapshotCache.hostSignals` | Typed admission signals, refreshed at most every 5 s on a background task; reads never wait. `loadviand` samples pressure, swap-out and CPU rates (two samples) and home-volume capacity; test namespace may use `--policy-fixture` |
| `WorkloadExecutionAdapter` (SRMCLI) | Execution in the admitted client. Phase 05: `FixtureExecutionAdapter` only |

## 2. Atomicity and authority (D-080)

Admission decision, reservation and queue change happen inside one coordinator critical section. Lock order is coordinator → authority; the authority never calls back. Concurrent submits from cooperating clients therefore cannot overcommit a limit or share a build identity (`testConcurrentSubmissionsNeverOvercommit`: 32 concurrent submits, exactly one reservation). State is in memory: a daemon restart ends all workload authority (D-051).

## 3. Workload model and lifecycle

Identity: server id `wkl_<32 hex>`, owning session, client `requestId` (idempotency), category, project, optional build identity, optional lease/device.

| Category | Slot | Needs lease | Warning pressure |
|---|---|---|---|
| `build`, `test` | heavy (`maxConcurrentHeavyWorkloads`, per-project quota) | no | WAIT |
| `simulator_dependent` | general | yes (active, same session) → `reuse` | REQUEST_USER_APPROVAL (or WAIT) |
| `simulator_independent` | general | no | allowed (note) |

```
queued ──admit──▶ admitted ──start──▶ running ──complete──▶ completed | failed
   │                 │                   │
   ├─cancel/expire───┴──cancel/timeout───┴──cancel / session ended / lease lost / run deadline ──▶ cancelled | expired | ended
```

Only `admitted` and `running` hold a reservation. Releases: completion report, cancellation, queue wait expiry (client-chosen, ≤ 1 h, default 15 min), admission-to-start timeout (60 s), run deadline (4 h, releases the reservation only; the work is never touched), session end (closed, expired, bound connection lost, restart), lease end, recovery (simulator work). Every release re-evaluates the queue.

Boundaries: `submit` and `start` are new-work boundaries (refused while draining `shutting_down` or in `recovery_mode`); `complete` and `cancel` give authority back and are allowed while draining. No grants of any kind during shutdown or recovery. `request_user_approval` waits like `wait` (no approval surface yet, D-083).

## 4. Queue

Bounded (32), strict FIFO, no priorities or starvation bypass (brief §7). A new request is never admitted past a waiter (`queue_has_waiters`). The head is re-evaluated on every tick and release; a head that becomes impossible (for example its lease ended) is ended `denied_on_reevaluation` and the next one is evaluated.

## 5. Execution adapter (D-081)

No command crosses the socket and the daemon never runs, signals or terminates a process. `loadvian workloads run` performs submit → bounded wait → start → local fixture command → complete. Without `--session-file` the session is bound to the connection, so a crashed client releases its reservation at the next tick. Fixture commands are fixed: `succeed` (`/usr/bin/true`), `fail` (`/usr/bin/false`), `sleep` (`/bin/sleep 1`), run through `CommandRunner` with a 10 s timeout. The contract for a future `xcodebuild` adapter is in `WorkloadExecution.swift` (S-1503, Q-037).

## 6. Bounds (hypotheses)

| Bound | Default |
|---|---|
| Heavy slots / total / per project heavy / per session non-terminal | 1 / 4 / 1 / 4 |
| Queue length / max wait / default wait | 32 / 1 h / 15 min |
| Admission-to-start / run deadline | 60 s / 4 h |
| Observation max age | 15 s |
| Warm-up / hysteresis hold / heavy cooldown | 30 s / 120 s / 45 s |
| Swap-out warn / critical | 3.2 MB/s / 16 MB/s (200 / 1,000 pages/s at 16 KiB) |
| Disk floor / CPU defer | 10 GiB / 95 % |

## 7. Production activation requirements (Phase 05 list; status after M4-B)

M4-B implements items 1 (minimum, D-097), 2 (D-095), 4 (D-096) and 5 (D-098); items 3 and 6 stay open.
The execution ownership model is in docs/production-activation.md §5.


1. S-01 workload attribution verified (Q-034) before any real simulator is managed; until then production devices quarantine.
2. Default-namespace workload mutations need an approval (Q-035); today they return `not_test_namespace`.
3. Always-on authority (LaunchAgent, Q-031) so clients do not depend on a foreground daemon.
4. Trusted approval surface for `request_user_approval` (Q-036 / Q-016).
5. A real execution adapter with separate approval per project (Q-037, S-1503).
6. Calibrated thresholds from benchmarks B5/B6 (S-1506, M5).

## 8. M3 handoff: stable interfaces for the dashboard

All structured output is language-independent (codes + args); the app renders text from its own String Catalog (EN fallback, TR). Read interfaces need no session and never return tokens.

| Dashboard area | Interface (protocol) | Notes |
|---|---|---|
| Host status | `daemon.status` (v2), `policy.status` (v3) | mode, health, epoch, self metrics; policy health and limits |
| Resource snapshots | `resources.snapshot` (v2), `policy.status.observation` (v3) | freshness (`fresh/stale/unavailable/disabled`) always shown |
| Storage inventory | `resources.snapshot.storageVolume` (v2); detailed inventory is CLI-only (`loadvian storage …`, read-only) | no daemon storage scan; plans stay non-executable |
| Simulator inventory | `pool.list` (v2: managed + observed unmanaged) | real devices are always `unmanaged` |
| Sessions | `sessions.list` (v2) | labels are not authenticated |
| Leases | `leases.list`, `leases.inspect` (v2) | decide on `current.authorized`, never on history |
| Workloads | `workloads.list`, `workload.inspect` (v3) | `lastEvaluation` explains the state |
| Queue state | `workloads.list` (`queuePosition`, `queueLength`), `policy.status.queueLength`; lease queue via `queue.status` (v2) | two queues: device leases and workloads |
| Policy decisions | `policy.evaluate` (dry run), `workload.inspect.lastEvaluation` | reasons ordered: deciding first, then other blockers, then notes |
| Provider status | CLI `loadvian providers list/simslim status` (read-only) | not exposed by the daemon yet (S-1504) |
| Recovery status | `daemon.status.mode/recoveryReason`, `policy.status.health` | recovery exit stays offline (`loadviand recover --acknowledge`) |

Control interfaces available to M3 (test namespace only until Q-035): `workload.cancel`; approval actions do not exist yet (Q-036).
