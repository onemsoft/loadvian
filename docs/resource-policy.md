# Resource Policy Engine (Design)

Status: Phase 00-A revision (review findings R-003, R-007, R-014); Phase 05 implemented the admission subset (§12). All numeric thresholds are **unvalidated hypotheses** to be calibrated by benchmarks (`benchmark-plan.md`). None are measured results.

## 1. Separation of concerns

| Layer | Input | Output | Side effects |
|---|---|---|---|
| Observation (`ResourceKit`, `SimulatorKit`, `HostIntelKit`) | OS APIs | `ResourceSnapshot` (timestamped, immutable, per-field validity) | None |
| Recommendation (`PolicyKit`) | Request + snapshot + config + scheduler state | `Decision` with reasons | None (pure function) |
| Execution (daemon + `SafetyKit`) | Decision + authorization | Commands run, state committed, audit entry | Yes |

`PolicyKit.decide` is deterministic and replayable: every decision is stored with the snapshot hash and reasons, so `policy explain <request-id>` can reproduce it.

## 2. Request kinds (R-003)

| Kind | Example | New resource consumption |
|---|---|---|
| `CONTINUE` | Renewing a lease, a running build reporting progress, the next step of an already authorized operation | None new. Not blocked by pressure, but may not **expand** scope |
| `REUSE_IDLE` | Hand out an already booted, idle, compatible managed device | Low now, but the holder will start work on it |
| `START_ON_BOOTED` | Install/launch an app or run tests on a booted device the caller already holds | Medium (app + test processes) |
| `BOOT_NEW` | Boot a shut-down device, or create and boot a disposable one | High (≈1–4 GB per SimSlim README; unverified on this host) |
| `BUILD` | Acquire a build slot | High CPU, medium–high memory |

## 3. Inputs and their role (R-014)

| Signal | Role | Rationale |
|---|---|---|
| Kernel memory pressure level (normal / warn / critical) | **Primary admission signal** | The kernel's own judgement, including compressor and swap state |
| Swap-out rate (pages/s, EWMA) | Dynamic secondary signal | Shows active paging now |
| Swap occupancy | Informational only | Stays high long after pressure ends (host: 95 % used while CPU was 80 % idle [V]) |
| Free memory | Informational only | macOS keeps free pages low by design |
| "Available memory" estimates | Not used for admission | free + inactive + speculative + purgeable double-counts reclaimable pages and is not a budget |
| Process attribution (per simulator, per app) | Informational + cost-model input | May be incomplete; unknown is never treated as 0 |
| Host CPU %, thermal state | Secondary, mainly for builds | — |
| Disk available (strict and important-usage) | Hard floor | From `VolumeCapacityProbe` (Phase 03); "important" capacity includes purgeable space |
| Storage inventory / cleanup plan totals (Phase 03) | Informational; may explain a disk-floor WAIT | Admission must never start a storage scan; a partial inventory or `insufficient_evidence` entries are not free space |
| Managed builds/leases, observed unmanaged builds/simulators/XCTest clones | Concurrency limits | Unmanaged load is counted but cannot be queued |
| Snapshot age and validity | Gate | Stale or invalid snapshots block new consumption |

Storage scans themselves are load: detailed scans run only at normal pressure, one at a time, with entry and duration budgets, and stop when pressure leaves normal (D-038).

The absence of simulators does not imply spare capacity: the reference host was at pressure WARN with none booted [V].

## 4. Decisions

`ALLOW`, `REUSE` (grant an idle compatible device), `WAIT` (queued), `DEFER` (retry after `retryAfter`), `DENY`, `REQUEST_USER_APPROVAL`. Every decision carries machine-readable `reasons[]` and the snapshot values used.

## 5. Evaluation order (revised, R-003)

Hard gates come first and **cannot be bypassed by REUSE**.

1. **Engine health gate.** Daemon in degraded or recovery mode (`architecture.md` §5) → `WAIT` for everything except `CONTINUE`.
2. **Request validity.** Unknown runtime or device type, malformed request → `DENY`.
3. **Snapshot validity.** Snapshot older than `maxSnapshotAge`, or pressure level unknown/unreadable → `WAIT` (fail-safe). `CONTINUE` passes.
4. **Device certainty.** Target device `quarantined` or with unknown workload status (`simulator-leasing.md` §3) → not eligible. A device with uncertain ownership or workload is never granted.
5. **Critical pressure.** Level = critical, or swap-out EWMA > `swapCritical` → `WAIT` for `REUSE_IDLE`, `START_ON_BOOTED`, `BOOT_NEW`, `BUILD`. Only `CONTINUE` passes, and it may not expand scope (for example a running test run cannot add parallel workers).
6. **Disk floor.** Available < `minFreeDiskGB` → `DENY` for `BOOT_NEW` and disposable creation; `WAIT` for `BUILD`.
7. **Hard concurrency limits.** Booted managed simulators ≥ `maxBootedSimulators` (for `BOOT_NEW`), builds ≥ `maxConcurrentBuilds` (for `BUILD`), per-project quotas (all new-consumption kinds) → `WAIT`.
8. **Warn pressure** (constrained state with hysteresis, §6). `BOOT_NEW` and `BUILD` → `WAIT`. `REUSE_IDLE` and `START_ON_BOOTED` → `REQUEST_USER_APPROVAL` by default (configurable to `WAIT`). **No automatic starvation-escape boots.**
9. **Cooldown.** A `BOOT_NEW` or `BUILD` was admitted within `cooldown` → `DEFER` with `retryAfter`.
10. **Prefer reuse.** Among requests that passed every gate, a compatible idle device yields `REUSE` instead of `BOOT_NEW`.
11. Otherwise `ALLOW`.

The engine **never** terminates, shuts down, suspends or reassigns an active leased simulator to satisfy a new request. It may shut down **idle warm devices it owns** only after their idle TTL and only when their workload status is known to be idle.

## 6. Hysteresis and cooldown (hypotheses)

- Enter the constrained state when pressure ≥ warn for ≥ 30 s, or swap-out EWMA > `swapWarn`.
- Leave it only when pressure = normal for ≥ 30 s (120 s before D-456) **and** swap-out EWMA < `swapWarn / 2`.
- After a `BOOT_NEW` or `BUILD` admission: cooldown 45 s, because pressure readings lag the boot or compile ramp.
- Startup: the first 30 s after daemon start are treated as "unknown history" and constrained-state rules apply until enough samples exist (validated in spike S-05).

## 7. Concurrency, fairness, starvation

- Ordering: priority class (interactive user > agent > background), FIFO within a class, bounded aging (+1 step per 60 s waiting).
- Per-project quota (hypothesis: 2 simulators, 1 build).
- Backfilling: a `REUSE_IDLE` may pass a waiting `BOOT_NEW` only when every gate allows it, at most 3 times in a row.
- Starvation is **reported**, never resolved by overriding safety. After `maxWait` (hypothesis: 15 min) the waiting request raises a notification with its blocking reasons; the user can approve, cancel or free resources themselves.

## 8. Initial thresholds (all hypotheses)

| Parameter | 16 GB default | Note |
|---|---|---|
| `maxBootedSimulators` | 2 slim / 1 full | Host was at warn with none booted [V] |
| `maxConcurrentBuilds` | 1, or 2 beside a build measured as small | D-456, to be confirmed by a repeated V-4017 |
| `minFreeDiskGB` | 10 | manzanas uses 5 GiB [V] |
| `swapWarn` / `swapCritical` | 200 / 1,000 swap-outs/s | To calibrate |
| `cooldown` | 45 s | To calibrate |
| `maxSnapshotAge` | 5 s | To calibrate |
| `maxWait` | 15 min | To calibrate |

## 9. Unmanaged load

Simulators, XCTest clones and builds started outside the tool are observed, labelled "unmanaged" and counted as fixed load. Non-simulator applications (browsers, editors, AI agents) are part of host pressure; the engine never acts on them (see Host-wide Resource Intelligence in `product-vision.md`).

## 10. Build coordination

Scope boundary: the system **controls** only builds launched through its integration surface (the `build`/`exec` wrapper and the MCP build slot). Builds from Xcode.app, terminals or other MCP servers are **observed only**.

| Topic | Design |
|---|---|
| Managed wrapper | Acquire a slot (policy decision), inject `-destination id=<leased UDID>` and the resolved `-derivedDataPath`, run via argv, stream output, release the slot on exit or crash |
| Concurrency limit | `maxConcurrentBuilds` plus pressure gates |
| Ownership | Slot record: build identity, worktree, client session, xcodebuild pid + start time |
| XCTest parallel testing | Clones live in `~/Library/Developer/XCTestDevices`; the wrapper caps `-parallel-testing-worker-count` and `-maximum-concurrent-test-simulator-destinations` by policy and counts clones as load |
| Cancellation | SIGINT/SIGTERM are forwarded only to the xcodebuild the wrapper started |
| Fairness | Same queue as simulators |

### 10.1 DerivedData policy (revised, R-007)

Goal: different projects and worktrees never share writable build directories by accident, without forcing unnecessary cold builds.

| Rule | Design |
|---|---|
| Stable identity | `buildIdentity = hash(canonical workspace/project path + worktree root + scheme + configuration class)`. Two worktrees of the same repository get different identities |
| Location | Managed root `~/Library/Developer/Xcode/DerivedData-Loadvian/<identity>`, separate from Xcode's default DerivedData, which is never modified |
| Incremental reuse | The same identity always maps to the same directory, so repeated builds of one worktree stay incremental |
| Exclusion | An exclusive per-identity build lock in the daemon: two managed builds never write the same directory concurrently; the second waits |
| Per-agent isolation | Opt-in (`isolation: agent`) adds the agent session to the identity; costs one cold build per agent |
| Conflicting configurations | Different `-configuration`, SDK or product-affecting overrides → different configuration class → different identity |
| Xcode.app builds | Unmanaged; their default DerivedData is observed only |
| Cold-build cost | To be measured in benchmark B5. SimLease reports 48.7 s vs 7.3 s solo overhead from cold isolated DerivedData [V: README] |

Never modified: existing Xcode projects, schemes, workspace settings, the user's default DerivedData.

## 11. Testing strategy

Pure-function tests over recorded snapshots (normal, warn spike, sustained critical, swap storm, disk floor, stale snapshot, unknown pressure, degraded mode); property tests (no hard gate bypassed by any request kind; nothing but `CONTINUE` admitted under critical pressure); replay of benchmark traces.

## 12. Phase 05 implementation note

Status: **implemented, fixture-verified** (`PolicyKitTests`, `CoordinatorTests`); live-verified only in the test namespace (dry-run on real host signals; admission with fixture signals). Real-world savings are **not verified**.

- `PolicyKit.PolicyEngine` is pure and deterministic. Decisions: `allow`, `reuse` (simulator work on an active own lease), `wait`, `defer`, `deny`, `request_user_approval` (D-082). Every failing gate is reported as a `PolicyReason {code, args, blocking}`; a `deny` gate dominates, otherwise the first failing gate decides; non-blocking notes are appended.
- Fail safe: an observation that is `stale`, `unavailable` or `disabled`, an unknown pressure level, or an unknown swap-out/CPU rate never admits heavy work (`observation_stale`, `swap_rate_unknown`, …). Free RAM and swap occupancy are never admission inputs; swap occupancy is reported only.
- Thresholds are expressed as rates (swap-out bytes/s, CPU busy %) and capacities (disk floor bytes). Defaults are in `build-coordinator.md` §6 and are hypotheses until benchmarks B5/B6 (S-1506).
- Hysteresis is fed only by **fresh, observed non-normal** signals; a stale or missing observation blocks admission but does not extend the hold (regression `testStaleObservationDoesNotExtendHysteresis`).
- Pressure never terminates or signals existing work; it only delays new admissions.
- §10 managed `xcodebuild` wrapper and §10.1 DerivedData policy are **not implemented** (Q-037, S-1503); Phase 05 runs fixture commands only.
