# Architecture (Proposed)

Status: Phase 00-A revision (review findings R-004, R-009 and the host-wide scope clarification), updated through Phase 04. This is a **proposal**; implemented parts are listed in §11 (read-only modules of Phases 01–03; Phase 04 daemon, IPC, state store and leasing in §11.5). Policy, admission, scheduling and execution layers are not implemented.

## 1. Principles

1. **One authority.** A single per-user daemon is the only writer of lease, queue, ownership and policy state. GUI, menu bar, CLI and MCP are clients.
2. **Observe → Recommend → Execute** are separate layers. Observation never mutates; recommendations are data; execution requires authorization and is audited.
3. **Local only.** No network listener, no telemetry, no cloud, no root.
4. **Public interfaces.** `xcrun simctl`, `xcodebuild`, libproc, Mach, sysctl, Foundation. Private frameworks only behind an explicit experimental flag, never required.
5. **Minimal footprint.** Event-driven where possible, adaptive polling elsewhere.
6. **Fail safe.** Unknown or untrusted state stops new consumption and destructive actions; observation continues.

## 2. Platform targets

| Item | Value | Status |
|---|---|---|
| Initial architecture | Apple silicon (arm64) only | Proposed |
| Deployment target | macOS 26 or later | Proposed |
| Xcode compatibility target | Xcode 26 and Xcode 27 | **Target, not a verified support claim** |
| Language / build | Swift 6, Swift Package Manager | Proposed |

**Tested combinations** (to be filled as testing happens; only these may be claimed as supported):

| macOS | Xcode | Runtimes | Hardware | Tested | Evidence |
|---|---|---|---|---|---|
| 27.2.1 (26B131) | 27.2 (27B52) | iOS 26.5, iOS 27.2 | M4, 16 GB | Environment discovered only; no product code tested | `host-environment.md` |
| 26.x | 26.x | — | — | Not tested | Needs a test machine or VM (open question Q-016) |

## 3. Component view

```
 ┌──────────────── Clients (all use the same transport) ───────────────┐
 │ SwiftUI app + menu bar        `loadvian` CLI        `loadvian mcp` (stdio)     │
 └───────────────┬──────────────────┬──────────────────┬───────────────┘
                 └──── Unix domain socket, versioned protocol v2 ──────┘
                                     ▼
 ┌──────────────────── loadviand (per-user LaunchAgent, single writer) ──────┐
 │ API: framing, size/rate/time limits, peer attribution, sessions      │
 │ ┌────────────┐ ┌────────────┐ ┌──────────────┐ ┌──────────────────┐ │
 │ │SchedulerKit│ │ PolicyKit  │ │ SafetyKit    │ │ RecoveryKit      │ │
 │ │leases,queue│◄┤ admission  │ │ authz, paths │ │ integrity, modes │ │
 │ │build slots │ │ decisions  │ │ argv, audit  │ │ reconciliation   │ │
 │ └─────┬──────┘ └─────▲──────┘ └──────▲───────┘ └────────▲─────────┘ │
 │ ┌─────▼──────┐ ┌─────┴──────┐ ┌──────┴───────┐ ┌────────┴─────────┐ │
 │ │SimulatorKit│ │ResourceKit │ │ StorageKit   │ │ HostIntelKit     │ │
 │ │simctl -j,  │ │Mach/sysctl,│ │ APFS-aware   │ │ app/process      │ │
 │ │FSEvents    │ │libproc     │ │ plans        │ │ attribution      │ │
 │ └─────┬──────┘ └────────────┘ └──────────────┘ └──────────────────┘ │
 │       │ Providers: SimSlimProvider (optional external CLI, no watch)  │
 │ ┌─────▼──────────────────────────────────────────────────────────┐   │
 │ │ StateStore: SQLite WAL, schema-versioned, append-only audit     │   │
 │ └────────────────────────────────────────────────────────────────┘   │
 └──────────────────────────────────────────────────────────────────────┘
```

| Module | Responsibility | Mutates host? |
|---|---|---|
| `SimulatorKit` | Device/runtime inventory, boot state, readiness, command builders | No |
| `ResourceKit` | Host sampling (pressure, compressor, swap rates, CPU, disk I/O), snapshot validity | No |
| `HostIntelKit` | Process tree walk, grouping into applications/agents/simulators/builds, attribution confidence | No |
| `StorageKit` | Scans with five measurement fields, attribution, protection, non-executable cleanup plans (Phase 03) | No |
| `PolicyKit` | Pure `decide(request, snapshot, config, state)` | No |
| `SchedulerKit` | Leases, device availability, queue, build slots, reconciliation scheduling | State only |
| `SafetyKit` | Authorization, approval tokens, path guards, argv building, audit | Gatekeeper |
| `RecoveryKit` | Integrity checks, operating modes, reconciliation, quarantine | State only |
| Execution (in daemon) | Runs authorized `simctl`/`xcodebuild`/SimSlim commands with timeouts | **Yes**, only via SafetyKit |

## 4. Host-wide Resource Intelligence

Observed (never acted upon): Claude Code / Claude desktop and helpers, Codex, Cursor and helpers, Chrome and Brave (helpers grouped to their app), other high-memory applications, managed and unmanaged simulators, managed and unmanaged Xcode builds, XCTest clones, and host pressure / compression / swap activity.

- Grouping: process tree + executable path + bundle identifier (`proc_pidpath`, responsible-process where available [A: verify a public way to resolve "responsible process" for helpers on macOS 26/27]) → application group.
- Metric: `phys_footprint` per process (`proc_pid_rusage`). Group totals are **attributed sums**, labelled as such: shared memory, compressed and swapped pages, kernel and GPU memory make the sum of process footprints differ from host memory usage. Host usage is shown from host counters, never as the sum of processes.
- Confidence per group: `high` (complete tree, all values readable), `partial` (some processes unreadable → lower bound), `unknown`. Unknown is never 0.
- Output: "top consumers" view and MCP tool `host_top_consumers` (read-only).
- Hard rule: the product **never terminates or signals** browsers, editors, AI agents or any unrelated process, and does not suggest automated termination. It may show information such as "Chrome helpers: 6.1 GB attributed".

## 5. Operating modes, state corruption and recovery (R-004)

| Mode | Entered when | Behaviour |
|---|---|---|
| `normal` | Integrity checks pass, reconciliation complete | Full functionality |
| `degraded` | DB integrity failure, schema mismatch, unexpected write errors, ownership records missing/inconsistent, simctl unavailable | **Observation continues read-only; admission suspended** (only `CONTINUE`); no destructive actions; all managed devices `quarantined` |
| `recovery` | User starts the explicit recovery procedure | Guided reconciliation; still no new grants until finished |

Rules:
- Never discard lease or ownership state automatically. On corruption the daemon **preserves** the original files (`state.sqlite`, `-wal`, `-shm`) by moving them into `recovery/<timestamp>/` with checksums, then opens a fresh store marked `degraded`.
- Ownership records (creation intents and confirmations) are append-only and also mirrored to a plain append-only journal file, so ownership can be reconstructed even if SQLite is lost.
- Recovery procedure (explicit, user-initiated): (1) show preserved files and last known leases; (2) rebuild device inventory from `simctl`; (3) match devices against ownership journal by exact UDID + name + type + runtime; (4) anything unmatched → `unmanaged`; matched but workload uncertain → `quarantined`; (5) user confirms; (6) daemon returns to `normal`.
- A device whose ownership or active workload status is uncertain is never granted.

## 6. IPC: one transport (R-009)

**Decision proposal:** a single versioned Unix domain socket protocol for all initial clients (CLI, MCP, SwiftUI app, menu bar). XPC is deferred.

| Criterion | Unix socket only | Unix socket + XPC |
|---|---|---|
| Clients supported | All (Swift app can use it via `NWConnection`/BSD sockets) | All |
| Implementation & test surface | One server, one codec | Two servers, two auth paths |
| launchd on-demand activation | Possible with `Sockets` key in LaunchAgent plist [A: verify for Homebrew install] | Native for XPC |
| Peer identity | UID, PID (+ audit token via `LOCAL_PEERTOKEN` [A]) | Audit token, code-signing requirement |
| Security gain of XPC | Code-signing requirement check for the GUI peer | Useful only once releases are signed; does not provide same-user isolation (`security-model.md` §2) |

Re-open XPC only for a concrete requirement (e.g. SMAppService-managed agent bundled in the app, or signed-peer checks becoming part of the approval design).

Protocol (transport-independent):
- Frame: 4-byte big-endian length + UTF-8 JSON; max frame 256 KiB (hypothesis).
- Envelope: `{"v":1,"id":"<uuid>","session":"<id>","method":"…","params":{…}}`; responses mirror `id`.
- Version negotiation on `hello`; unknown major version → refuse with a clear error.
- Limits: read timeout, per-session rate limit, connection cap (`security-model.md` §2.1).
- Initial methods: `hello`, `status`, `devices.list`, `resources.snapshot`, `host.topConsumers`, `lease.acquire|renew|release|list`, `build.slot.acquire|release`, `storage.plan`, `policy.explain`. Destructive execution methods do not exist until the approval surface is designed.

## 7. Process model

- `loadviand`: LaunchAgent in the user domain, on-demand. Exclusive `flock` on a pid file prevents two daemons.
- `loadvian`: CLI. Mutating commands require the daemon; `status` may read SQLite read-only when the daemon is down.
- `loadvian mcp`: stdio MCP server spawned by agents; a thin translator; registers a client session.
- App + menu bar: SwiftUI, read-mostly, same socket.

## 8. State

SQLite WAL at `~/Library/Application Support/Loadvian/state.sqlite` (`0600`, dir `0700`), single writer, one `BEGIN IMMEDIATE` transaction per mutation, `PRAGMA integrity_check` (or `quick_check`) at start-up and periodically at low priority. Tables: `clients`, `devices`, `ownership_records`, `leases`, `queue`, `build_slots`, `policy_events`, `audit_log`, `settings`, `schema_version`.

## 9. Polling strategy

| Signal | Mode | Interval (hypothesis) |
|---|---|---|
| Memory pressure | Dispatch source + level read at decision time | — |
| Device inventory | FSEvents on device sets → debounced `simctl list -j` | ≥ 1 s debounce |
| Host stats | Poll | 5 s idle, 1 s with active leases or visible dashboard |
| Process attribution | Poll | 5 s when dashboard visible or managed sims booted; 30 s otherwise |
| Storage | On demand; optional daily scan only at normal pressure on AC power | — |

## 10. Alternatives considered

| Alternative | Why not (now) |
|---|---|
| Contribute to Voltline simlease (Swift, MIT) | Credible; lacks daemon, MCP, GUI, host-wide and storage intelligence. Re-evaluated at the Phase 02 checkpoint |
| Build on manzanas (Apache-2.0, Go) | TCP listener, large UI-automation scope, in-memory leases |
| SimLease (no license) | Legally unusable |
| GUI-only app | Cannot coordinate when the app is closed |
| CoreSimulator private framework | Fragile; experimental only |
| Unix socket + XPC | Second transport without a concrete requirement (§6) |

## 11. Repository layout

Implemented in Phase 01 (read-only foundation):

```
Package.swift                 swift-tools 6.0, Swift 6 language mode, platforms macOS 26, zero third-party deps (D-024)
Sources/SRMCore               models (Codable/Sendable), Measured<T>, DiagnosticError, sanitizer, clock, subprocess runner
Sources/SimulatorKit          KnownCommand allow-list, simctl JSON parser, SimulatorDiscovery, XcodeLocator
Sources/ResourceKit           HostProbe (sysctl, host_statistics64, URL resource values), HostCollector
Sources/SRMCLI                command parsing, JSON envelope, exit codes (testable without spawning)
Sources/loadvian                   thin executable (developer harness, not installed globally)
Tests/<Target>Tests           unit + fixture tests (recorded host simctl capture, sanitized)
spikes/phase-01               throwaway read-only spike probe and capture tools (not part of the package)
benchmarks/ docs/
```

Phase 02 added `HostIntelKit` (process probe, attribution rules, scanner) and `ProviderKit`
(optional provider abstraction, read-only SimSlim provider, compatibility profiles); `ResourceKit`
gained rates and the sampling session. See `resource-intelligence.md` §1 and §11.2 below.
Phase 03 added `StorageKit` (read-only storage intelligence and non-executable cleanup plans,
see `storage-intelligence.md`) and the `loadvian storage …` commands.
M11 added `AdvisorKit` (pure recommendation engine, see `resource-advisor.md`).
Planned for later phases (not created yet): `PolicyKit`, `SchedulerKit`,
`SafetyKit`, `RecoveryKit`, `StateStore`, `loadviand`, `Apps/SRMApp`.

### 11.1 Phase 01 component boundaries

- **No module mutates anything.** The only external commands are `KnownCommand` cases
  (`simctl list -j`, `xcode-select -p`, `xcodebuild -version`); a test asserts none contains a
  mutating verb. `simctl bootstatus` is excluded because it can boot a shutdown device.
- **Dependency injection:** `CommandRunner`, `HostProbe`, `SRMClock` and `CLIDependencies` are
  protocols/values so tests never touch the host (except one explicit read-only smoke test).
- **Unknown is explicit:** `Measured<T>` carries `value`, `unit`, `source`, `validity`, `derivation`;
  a nil value can never be `valid`. Unrecognized simctl states and codes are preserved verbatim.
- **Subprocess safety (D-026):** see `SRMCore/Subprocess.swift`. Cancellation/timeout signal only the
  child the runner started; grandchildren are not signalled (documented limitation: a grandchild may
  outlive a timed-out command until it exits on its own).

### 11.2 Phase 02 component boundaries

- `HostIntelKit` and `ProviderKit` depend on `SRMCore` only (not on each other or on `ResourceKit`);
  `ProbeFailure` moved to `SRMCore` so every probe shares it.
- Pure cores, thin shells: `RateCalculator` and `Attributor` are pure functions over values;
  `SamplingSession` and `AttributionScanner` are actors owning only bounded in-memory state.
- Read-only process access: libproc + `KERN_PROCARGS2` for `launchd_sim` only (UUIDs extracted).
  No API in the package can signal, suspend or terminate a process other than the subprocess
  runner's own child.
- `SimSlimProvider` runs three fixed catalog commands; mutating and per-device operations are
  represented as disabled capabilities and non-executable plans.

### 11.3 Phase 03 component boundaries

- `StorageKit` depends on `SRMCore` only (D-037). Simulator inventory, runtime images, pressure and
  activity are passed in as values (`InventoryInputs`); the CLI composes them (`StorageEnvironment`).
- Pure cores: `StorageInventoryBuilder`, `ProtectionRules`, `StorageRiskClassifier`,
  `DerivedDataAttributor` and `CleanupPlanner` are deterministic functions over values.
  `StorageScanner` is an actor that serialises scans and owns only bounded state.
- Filesystem access is limited to a fixed allow-list of roots (D-039) and descriptor-relative,
  non-following traversal (D-040). No API in the package deletes, moves or writes a file.
- New external command: `simctl runtime list -j` only (D-046).

### 11.4 Localization (D-045)

- Languages: English (primary, fallback) and Turkish; the app follows the macOS preferred language
  with a System Default / English / Turkish override.
- App strings in String Catalogs (`.xcstrings`, Phase 06); CLI human-readable text localizable
  (Phase 07); notifications and menu bar (Phase 08); EN/TR public README (Phase 10).
- Never localized: CLI command names and arguments, JSON keys and enum values, error codes, IPC and
  MCP schemas, logs meant for machines, code, comments and technical docs.
- Core modules return codes and values; user-facing text is produced in presentation layers only
  (CLI render functions today), so localization does not touch domain logic. Errors carry a stable
  code plus structured arguments; messages are rendered from the code at the presentation edge.
- JSON output keeps raw, unit-explicit values (bytes, nanoseconds, ISO 8601 timestamps) and is
  byte-identical across locales; locale-aware formatters (`FormatStyle`, `ByteCountFormatStyle`)
  run only in presentation layers.
- A missing translation falls back to English, never to a key or an empty string. Adding a language
  means adding catalog entries, with no change to `SRMCore`, `StorageKit` or other domain targets.
- Locale-aware formatting for numbers, dates and byte sizes; completeness and fallback tests;
  no external translation API.

### 11.5 Phase 04 component boundaries

- `LeaseKit` (pure domain, depends on `SRMCore`): reason codes, records, timing/limits, transition
  tables, fence validation, invariant checker. No I/O.
- `StateStore` (depends on `LeaseKit`, system SQLite3): the only code that writes the authority
  database; every write one `BEGIN IMMEDIATE` transaction; DB-level invariants (`state-store.md`).
- `IPCKit` (depends on `LeaseKit`): protocol v2 (Phase 04-A, D-061), framing, Unix socket, peer credentials, runtime
  paths, instance lock, rate limiter, client. Used by `loadviand`, `loadvian` and tests.
- `SRMDaemon` (depends on all of the above plus the read-only collectors): `LeaseAuthority`,
  `RequestRouter`, `DaemonServer`, `SnapshotCache`. `loadviand` is a thin executable around it.
- Real simulators are observed through `SimulatorDiscovery` only (default namespace); no module
  issues a mutating `simctl` verb. Details: `daemon-architecture.md`, `ipc-protocol.md`,
  `recovery-model.md`.

Executable names: `loadvian` (CLI) and `loadviand` (daemon), formerly `srm` / `srmd` (D-115). Internal module and type names keep the `SRM` prefix.
