# Product Capability Inventory (input for M5 planning)

Date: 2026-12-10 · Baseline: commits `872b0dc` (M4-C) and `5f6ccf2` (roadmap/backlog), M4 completed and Beta accepted (D-109). Accepted as the M5 planning baseline (D-110).

> **Release state (2026-12-10, D-131):** Loadvian v1.0.0 is publicly released. Sections 1–5 below are the historical M5 planning baseline and are kept unchanged. Shipped in v1.0.0 after this baseline: Loadvian brand and app icon (D-111–D-118), Developer ID signed, notarized and stapled DMG (D-127), optional open-at-login and service-on-launch switches, both off by default (D-122), public distribution through GitHub Releases and the `onemsoft/tap` Homebrew cask, and the website https://loadvian.com/. Unchanged in v1.0.0: production activation off by default; no cleanup or delete executor; no telemetry; Claude Code verified as a client, Cursor partially verified, Codex not verified. Release notes: `release/v1.0.0/RELEASE_NOTES.md`. Development is complete; future items stay in `docs/product-backlog.md`. M6 Onemsoft HQ integration is deferred (D-132).
Every row is taken from the code, `loadvian --help`, the protocol definition or an accepted phase report. Labels: **verified** = exercised on the reference Mac in an accepted phase; **implemented** = covered by targeted tests only; **disabled** = present but gated off; **not implemented** = backlog only. Nothing here is a release commitment.

## 1. Components

| Component | What it is | State |
|---|---|---|
| `loadvian` | Developer CLI harness (hand-written parser, no dependencies, `--json`, documented exit codes) | verified; not installed globally |
| `loadviand` | Per-user foreground daemon, Unix socket (0700 dir), SQLite WAL state store, protocol v2–v4 | verified; started only explicitly (CLI or app), no LaunchAgent |
| `loadvian mcp` | Native MCP stdio server inside `loadvian` (MCP 2026-07-28 + older handshakes) | verified with Claude Code (D-093); Codex/Cursor not verified |
| SRMApp | SwiftUI app (`scripts/build-app.sh`, ad-hoc signed, bundles `loadviand` as helper) | Beta accepted (D-109) |
| Libraries | SRMCore, SimulatorKit, ResourceKit, HostIntelKit, ProviderKit, StorageKit, LeaseKit, StateStore, IPCKit, PolicyKit, SRMDaemon, SRMCLI, SRMMCP, SRMAppCore | ~28k Swift lines (Sources), ~450 test methods |

## 2. Capabilities by area

### Resource intelligence (M1)
| Capability | Surface | State |
|---|---|---|
| Host snapshot: memory composition (phys_footprint semantics), pressure, swap occupancy, VM counters, CPU, volume | `loadvian status`, `resources snapshot`, app Overview/Resources, MCP `get_host_status` | verified |
| Derived rates (swap in/out, page, CPU, disk), bounded watch | `resources watch` | verified |
| Application-group attribution (Xcode, agents, browsers, simulators) | `host top`, app Resources | verified |
| Per-booted-simulator attribution | `devices resources` | implemented; S-01 live validation open (Q-007, S-210) |
| Simulator and runtime inventory (`simctl list -j`, read-only) | `devices list`, `runtimes list`, app Simulators, MCP `list_simulators` | verified |
| SimSlim provider detection, version and capabilities (read-only) | `providers list`, `providers simslim status`, MCP `get_provider_status` | verified; provider mutations not available |

### Storage intelligence (M1)
| Capability | Surface | State |
|---|---|---|
| Lightweight storage summary (no recursion) | `storage summary`, app Storage, MCP `get_storage_summary` | verified |
| Bounded detailed scan (normal pressure only, fixed root allow-list) | `storage scan` | implemented; real-host window not authorized (Q-026) |
| Per-simulator and runtime storage views | `storage devices`, `storage runtimes` | verified |
| Cleanup plan preview (`executable: false`) | `storage plan` | implemented; **no executor** (Q-016, Q-028, S-406) |

### Coordination (M2, M4-B)
| Capability | Surface | State |
|---|---|---|
| Sessions, leases with fencing, FIFO lease queue, quarantine | `leases *`, `sessions list`, `pool list`, MCP `manage_session`, `manage_lease`, `list_leases` | verified in test namespace; production only after user activation |
| Pure policy engine (pressure, swap, CPU, disk, slots; decisions allow/reuse/wait/defer/deny/request approval) | `policy status/evaluate`, MCP `get_policy_status`, `evaluate_workload` | implemented; thresholds uncalibrated (S-1506, Q-019) |
| Workload coordinator (in memory, FIFO, reservations, deadlines) | `workloads *`, `queue status`, MCP `submit_workload`, `update_workload`, `get_queue_status` | verified (fixtures + one real pilot) |
| Production activation (scopes `simulators`, `workloads`; default off) | `production status/activate/deactivate`, app Production | verified once in pilot; **off on the reference Mac** |
| Trusted approvals (app or interactive TTY with typed code; agents cannot approve) | `approvals *`, app Production, MCP `request_approval` (request only) | verified |
| User enrollment of real simulators (exact UDID), one-time boot/shutdown | `managed enroll/unenroll/resolve/boot/shutdown`, MCP `manage_device` | verified in Chessaro pilot (D-104) |
| Controlled `xcodebuild` adapter (argv only, managed DerivedData, `-jobs 2`, process identity, orphan accounting) | `build run`, `managed authorize-project`, MCP `run_build` | verified in Chessaro generic + leased simulator pilots (D-100, D-104) |
| Protocol | 33 IPC methods incl. `daemon.*`, `session.*`, `lease.*`, `queue.*`, `policy.*`, `workload.*`, `production.status`, `approval.*`, `device.power`, `workload.attach` | implemented |

### Agent ecosystem (M4-A)
| Capability | State |
|---|---|
| 13 read-only MCP tools (default) + 7 coordination tools (`--enable-coordination`) | verified with Claude Code |
| `loadvian mcp --print-config claude-code|codex|cursor` (prints only, never edits client files) | implemented |
| Agent workflow and templates (`docs/agent-integration.md`, `docs/templates`) | documented |

### Native app (M3, M4-C)
| Capability | State |
|---|---|
| Pages: Overview, Resources, Simulators, Storage, Production, Workloads, Queue, Policies, Sessions, Integrations, Settings, About | verified (Alpha + Beta) |
| One shared model, bounded cadence (visible: 1–10 s; hidden: ≥ 15 s host / ≥ 30 s daemon), stale/unavailable labels | verified |
| Explicit daemon start/stop of app-launched daemons only; isolated demo namespace with synthetic scenario | verified |
| Menu bar extra (status levels, compact display, read-only panel, navigation, menu-bar-only lifecycle, explicit quit) | verified (D-106) |
| Local notifications (8 categories, transition-based, cooldown, preferences, navigation) | engine verified with synthetic tests; delivery check pending the PO's visual confirmation (S-1801) |
| EN/TR localization (runtime switch), Light/Dark/System | verified |

## 3. Deliberately absent or disabled
No cleanup/delete executor, no provider mutations (optimize/restore/disk-clean), no LaunchAgent or launch at login, no XPC/TCP, no telemetry or remote notifications, no automatic production activation, no automatic simulator adoption, no process termination or signalling of foreign processes, no Developer ID signing/notarization, no persistent metric history, no app icon; brand name selected (Loadvian, D-111) but not yet applied to the product, no global installation (Homebrew/DMG).

## 4. Open questions that gate M5 work
Q-001 brand name (provisionally answered: Loadvian, D-111; Q-038–Q-041 follow-ups); Q-006/Q-011/Q-020/Q-023/Q-025 benchmark windows and sample app; Q-009/Q-031 launchd/LaunchAgent; Q-012 signing identity; Q-015 macOS 26 test host; Q-016/Q-028 cleanup executor and deletion semantics; Q-019 threshold calibration; Q-022 argument parser; Q-026 real-host storage scan window; Q-032 retention (see `docs/open-questions.md` for the full list).

## 5. M5 backlog already recorded (by theme)
- **Hardening and measurement:** S-1401 retention, S-1402 benchmarks/stress/fuzzing, S-1403 and S-1608 overhead measurement, S-1506 policy calibration, S-1501 workload history; M4-B carry-overs (stale simulator inventory and safe refresh, admission threshold calibration, build waiting time, helper-process retention threshold, S-01 booted idle attribution, real-world confirmation of the latest CLI completion and shutdown corrections, D-105).
- **Release and identity:** S-1601/S-1610/S-1611 brand and icon, S-1602 + S-1802 signing/notarized DMG, Homebrew (Phase 10), S-1803 launch at login.
- **App quality:** S-1606 history, S-1607 accessibility/UI tests, S-1609/S-1612–S-1617 visual polish, S-1801 notification delivery confirmation.
- **Agents:** S-1701 Codex/Cursor verification, S-1703 MCP output schemas/cancellation, S-1705 localized CLI output, S-1706 MCP read loop.
- **Evaluate in M5, defer if it delays v1.0:** S-1804 WidgetKit widgets.
- **Post-v1 candidates (unassigned):** S-211, S-212, S-407–S-412, S-406 follow-up (roadmap "Future Milestone Candidates").
