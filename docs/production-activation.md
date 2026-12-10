# Production Activation and Real Resource Orchestration (M4-B)

Status: **implemented, not activated** on the reference Mac. Labels: *verified* = covered by tests or
observed; *assumption* = reasoned, not yet observed on a real device; *open* = undecided.

## 1. Principles

- Production coordination (default namespace) is **disabled by default** and persisted in the
  authority database (`production_activation`, schema v3). Nothing activates it automatically.
- Activation has two **independent scopes**: `simulators` (real leases of enrolled devices) and
  `workloads` (real builds/tests). Observation (status, lists, policy evaluation) never needs a scope.
- Only **new work** is gated (`lease.acquire`, `lease.renew`, `workload.submit`, `workload.start`).
  Give-backs and accounting (release, queue cancel, complete, cancel, attach, power report) are never
  gated, so deactivation can never strand a reservation. *(verified)*
- An agent (MCP tool call, agent session) can **request** an approval but never **decide** one.
- The test namespace (`--test-namespace`, `synthetic-` fixtures) keeps its full isolation; user
  enrollment and production activation do not exist there. *(verified)*

## 2. Trusted approval surface

`approval.decide` is accepted only from a peer verified by the daemon (`getpeereid` uid + `LOCAL_PEERPID`,
then the executable path and process start time of that pid):

| Surface | Requirement |
|---|---|
| `app` | The `SRMApp` executable next to `loadviand` (bundle or build directory). |
| `cli` | The `loadvian` binary next to `loadviand`, running `approvals`, `production` or `managed` (never `mcp`); the CLI additionally requires an interactive terminal (stdin and stdout are TTYs) and a typed random 4-digit code. |

The claimed surface must match the verified one. This is a same-user boundary against agents that
use the documented interfaces; it is not a defence against a hostile same-user process that can
drive a terminal (assumption, documented in security-model §7.7).

## 3. Approvals

In memory only (`ApprovalBook`): a daemon restart, a stop and a deactivation revoke all of them.
Each approval binds **operation + exact target + scope + validity**. There is no blanket grant.

| Operation | Target | Effect | Use |
|---|---|---|---|
| `activate_production` / `deactivate_production` | `production` + scopes | applied at decision | – |
| `enroll_device` / `unenroll_device` | canonical UDID (+ pool) | applied at decision | – |
| `resolve_quarantine` | UDID | applied at decision | – |
| `boot_device` / `shutdown_device` | UDID | granted | single use, default 10 min, max 60 min |
| `admit_workload` | workload id of the requesting session | granted | single use (policy `request_user_approval`, Q-036) |
| `authorize_project` | canonical `.xcodeproj`/`.xcworkspace` path, schemes, configurations, actions | granted | standing, default 8 h, max 24 h |

Pending requests expire after 15 minutes; at most 32 pending (4 per session).

## 4. Real simulators

- **Enrollment is explicit and exact.** A device becomes managed only through an approved
  `enroll_device` for one canonical UDID that is present in a fresh `simctl list -j` inventory; name
  and runtime are taken from that inventory, never from the request. Existing devices are never
  adopted automatically and ownership is never inferred from names. Ownership `user_enrolled` is
  immutable (trigger); unenrolling marks the device `unavailable` and deletes nothing. *(verified)*
- **Idle evidence (S-01 minimum).** A device is `idle` only when, in an inventory younger than 30 s,
  it is `Shutdown`, no host process references its UDID, and Loadvian tracks no activity on it (execution
  or power operation). `Booted` is **unknown** (`bootedIdleAttributionEnabled = false`): a booted
  device is never granted or shut down on inferred idleness. A failed process scan is unknown, never
  idle. Unknown keeps the device in reconciliation/quarantine. *(verified with fixtures)*
- Processes running **inside** the simulator (their executable under `RuntimeRoot`, or under the
  device's own `CoreSimulator/Devices/<UDID>/`) are not host references. *(assumption: to be
  confirmed in the pilot)*
- **Power operations** (`device.power`): an approved, single-use `boot_device`/`shutdown_device`
  for that UDID, the expected observed state (`Shutdown` for boot, `Booted` for shutdown), no host
  process referencing the device (excluding the caller), no tracked execution, and either an active
  lease + fence of the caller or a trusted surface. The daemon only **authorizes**; the client runs
  `xcrun simctl boot|shutdown <UDID>` (argv, 180 s timeout, canonical UDID only, never `booted`/`all`)
  and reports the result. Erase, delete, clone, create and optimize do not exist. *(verified)*
- Real devices that are not enrolled are listed as **unmanaged** and never touched.

## 5. Real builds: execution ownership model (S-1503)

D-081 is preserved: **the daemon never spawns, signals or terminates a process.** Execution belongs
to the admitted client (`loadvian build run` or the MCP `run_build` tool).

1. **Submit** carries an `ExecutionRequest` (container path + kind, scheme, configuration, action
   `build|test`, destination `generic|leased`). The daemon canonicalizes the path, requires an existing
   shared/user `.xcscheme`, safe names (no leading `-`, no separators or control characters) and a
   valid `authorize_project` grant for that exact container, scheme, configuration and action.
2. The daemon derives a **build identity** `bid-<sha256>` of canonical container, scheme and configuration, and a managed
   DerivedData directory `<stateDir>/derived-data/<bid>`. Two concurrent requests for the same identity
   are not both admitted.
3. **Start** is a one-time authorization (`launchAuthorized: true` once; replays return `false`).
   Immediately before it, the daemon revalidates session, reservation, project grant and, for a leased
   destination, the lease, fence and the observed `Booted` state.
4. The client launches `/usr/bin/xcrun xcodebuild` with a fixed argv
   (`-project|-workspace P -scheme S -configuration C -destination generic/platform=iOS Simulator | id=UDID
   -derivedDataPath D -jobs 2 -onlyUsePackageVersionsFromResolvedFile -hideShellScriptEnvironment
   [-parallel-testing-enabled NO] build|test`), a minimal environment plus `SRM_*` markers, and a
   private 0600 log file under `<stateDir>/derived-data/logs/`. No shell, no free-form arguments.
5. **Attach** reports pid + start time. The daemon verifies the identity itself (D-101): the same pid
   and start time, the same uid, an executable `/usr/bin/xcrun` (which execs `xcodebuild` in place) or
   an Xcode `usr/bin/xcodebuild`, the managed `-derivedDataPath` of this execution in its arguments,
   and the caller as its parent. While the arguments are unreadable (during `exec`) the answer is
   `execution_identity_pending` and the client retries; a failed attach is reported, never assumed.
   `SRM_*` environment markers are **not identity**: macOS does not expose the environment of
   `xcrun`/`xcodebuild` (verified in the pilot), while helpers inherit and expose it.
6. **Authorization-to-launch race:** a started but unattached build is adopted only if a scan finds a
   process with that verified identity; it is released (`launch_unconfirmed`) only after 60 s **and**
   a successful scan that positively finds no such process.
6a. **Related processes** (D-102): processes in the primary's tree, or carrying its inherited marker,
   are tracked as descendants, never as the primary. When the primary exits, surviving descendants keep
   the reservation for at most 30 s; after that they are reported as `detachedHelperCount` and no
   longer reserved. Loadvian never signals them. Unrelated processes never affect the workload.
7. **Completion and cancellation require positive evidence that the process is gone.** Timeout of the
   client, a disconnected MCP client, an ended session, a lost lease or a passed run deadline mark the
   build `orphaned` and keep it **reserved and accounted** until it exits (`process_exited`). A failed
   scan is never evidence.
8. **Daemon restart:** surviving Loadvian builds of the same namespace are recovered by executable and
   `-derivedDataPath` under this daemon's `derived-data` root (`recovered: true`, phase `orphaned`, a new
   workload id) and stay accounted until they exit; builds of other state directories are ignored.
9. The client's own timeout sends SIGTERM only to **its own child** (30 s grace); if it is still
   running, the client exits with a temporary failure and does **not** complete the workload.
9a. **Leased destination** (D-104): `loadvian leases acquire|renew|release --production` (default namespace;
    the daemon still requires the `simulators` scope) and `loadvian managed boot|shutdown <UDID> --lease-id
    --fence --session-file` (the power operation runs in the lease holder's session; the typed code is
    still required). Processes of the device itself (`launchd_sim` tree, by real executable path) are not
    host references.
10. **`loadvian build run` exit status** (D-103): structured output keeps `buildExitStatus` (xcodebuild),
    `completion` (`acknowledged` | `pending` | `failed`) and `attach` separately. Exit 0 only when the
    build succeeded **and** Loadvian acknowledged; 3 build failed (acknowledged); 75 completion pending
    (still running, related processes within the grace, or uncertain: inspect the workload); 4 Loadvian did
    not record the completion (coordination failure; the daemon still accounts it); 2 refused before launch.

## 6. Agent workflow

1. Inspect: `get_host_status`, `get_production_status`, `list_simulators`.
2. Evaluate: `evaluate_workload` (dry run).
3. Ask the user to authorize the project once: `request_approval {operation: "authorize_project", …}`
   → the user approves in the app or with `loadvian approvals approve <id>`.
4. Simulator work: `manage_lease acquire` (enrolled devices only); boot only with a user-approved
   `boot_device` via `manage_device`.
5. `run_build` (admission → one-time start → launch → attach). WAIT/DEFER/DENY are respected; a
   `request_user_approval` decision needs an `admit_workload` approval.
6. Keep the session alive (heartbeat) and the lease renewed while working.
7. Report results; completion is recorded only after the process is gone.
8. Release: lease, session. Anything left behind stays accounted, never assumed stopped.

Templates: `docs/templates/CLAUDE.md`, `docs/templates/AGENTS.md` (copy manually; Loadvian never edits
other projects or agent configurations). Loadvian coordinates only cooperating clients; builds started
outside it are visible only through host pressure and process references.

## 7. Not in M4-B

Menu bar/notifications (M4-C), LaunchAgent (Q-031), benchmarks and calibrated thresholds (M5),
erase/delete/clone/optimize, cleanup execution, booted-device idle attribution, persistent workload
history (S-1501), real-device (physical) management.
