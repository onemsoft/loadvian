# Competitive Analysis

Status: Phase 00 — verified 2026-12-09; **Phase 02 update in §9** (differentiation checkpoint, see `reviews/phase-02-differentiation-gate.md`)
Method: every repository below was shallow-cloned from GitHub on 2026-12-09 and its README, LICENSE file, source layout and selected source files were read. Commit dates come from `git log -1` on the default branch; tags from `git ls-remote --tags`. Star/fork counts were **not** collected (GitHub REST API was not available to this research session) and are intentionally omitted rather than guessed.

Legend: **V** = verified from source/README at the stated commit, **R** = claimed in README only (not reproduced), **A** = assumption.

## 1. Reference projects (requested)

| Project | URL (verified) | License (LICENSE file) | Last commit | Latest tag | Language | Category |
|---|---|---|---|---|---|---|
| SimSlim | https://github.com/MobAI-App/simslim | MIT (© 2026 Interlap) | 2026-12-09 (`364ace3`) | v0.16.0 | Go CLI + SwiftUI app | Per-simulator daemon slimming, memory measurement, per-device disk cleanup |
| manzanas | https://github.com/BariBariGood/manzanas | **Apache-2.0** (+NOTICE) | 2026-11-09 (`713f8c1`) | v0.7.0 | Go daemon + Swift helpers + TS clients | Multi-agent simulator fleet: leases, warm pool, actions, journal |
| simfleet | https://github.com/entropyconquers/simfleet | MIT | 2026-09-29 (`be2bb05`) | npm 0.1.1 | TypeScript (Bun) + Swift tray | React Native fleet: slim sims/emulators, Metro port leases, build cache |
| SimCleaner | https://github.com/Stepanokdev/SimCleaner | MIT | 2026-10-14 (`3c64540`) | — | Swift/SwiftUI | Simulator & Xcode storage analysis and cleanup |
| MobileBuildMCP | https://github.com/getsentry/MobileBuildMCP | MIT (© 2025 Cameron Cooke) | 2026-10-22 (`2998ac7`) | v2.7.1 | TypeScript (Node) | MCP + CLI for xcodebuild/simulator/device workflows (formerly XcodeBuildMCP) |
| XcodesApp | https://github.com/XcodesOrg/XcodesApp | MIT | 2026-11-24 (`3231e33`) | 4.2.1 | Swift/SwiftUI + privileged XPC helper | Xcode/runtime installer and switcher, developer storage cleanup |
| SimpleSimulatorManager | https://github.com/Heckscheibe/SimpleSimulatorManager | MIT | 2026-11-26 (`c566da3`) | 1.5.0 | Swift/SwiftUI + Swift MCP | Menu-bar access to simulator app containers, snapshots, MCP |

## 2. Additional projects discovered

| Project | URL | License | Last commit | Language | Why it matters |
|---|---|---|---|---|---|
| SimLease (Simurgh) | https://github.com/RoshanDewmina/simlease | **No license file — all rights reserved** | 2026-10-16 | Go | Closest architectural match: daemon over Unix socket, MCP stdio + CLI, build slots, memory-pressure-aware queue, per-lease DerivedData/SPM isolation, reaper, journaled state, published benchmarks |
| simlease (Voltline) | https://github.com/Voltline/simlease | MIT | 2026-12-02 (v0.1.2) | Swift 6, no deps | Swift CLI, `flock`-guarded JSON state, memory/CPU budget admission, FIFO queue, clones on demand, optional simslim, idle shutdown. No MCP |
| simlease (anivaros) | https://github.com/anivaros/simlease | MIT | 2026-11-27 | Bash + jq | Purpose pools, healthy-device probing, launchd `gc` agent, detects running `xcodebuild` with UDID in args |
| simvalet | https://github.com/leeadkins/simvalet | MIT | 2026-12-01 | Python 3.9+, zero deps | Unix-socket daemon, SQLite state, FIFO tickets, **fenced leases** (fence tokens), warm handoff |
| Simlock (Callstack) | https://github.com/callstackincubator/simlock | MIT | 2026-12-09 (v0.10.0) | TypeScript | Self-hosted simulator/emulator cloud, gateway + workers, CPU/RAM capacity, fair queue, MCP/CLI/HTTP |
| DevCleaner | https://github.com/vashpan/xcode-dev-cleaner | **GPL-3.0** | 2026-05-18 | Swift | Classic Xcode cache cleaner (DerivedData, DeviceSupport, Archives). GPL: do not copy code |
| Control Room | https://github.com/twostraws/ControlRoom | MIT | 2026-11-20 | Swift/SwiftUI | Simulator control UI over simctl (status bar, push, location, permissions) |
| ios-simulator-mcp | https://github.com/joshuayoes/ios-simulator-mcp | MIT | 2026-12-05 | TypeScript | UI interaction MCP (tap/screenshot/describe); had command-injection CVEs fixed in 1.3.3 — a cautionary data point for our shell-safety rules |

## 3. Architecture notes per project (verified)

**SimSlim (V).** Root package `simslim` is a dependency-free Go library; `cmd/simslim` is the CLI (uses urfave/cli, bubbletea). Slimming = allowlist of launchd labels grouped into 16 categories; applied with `launchctl disable/enable` inside the simulator via `xcrun simctl spawn`. Rejects slim profiles on runtimes older than iOS/tvOS 18.5, watchOS 11.5, visionOS 2.5 (persistent overrides); `--no-reboot` path works on older runtimes but is lost at reboot. `measure` sums `phys_footprint` of every process under the simulator's `launchd_sim` (it shells out to `top -l 1 -stats pid,mem`). `doctor --requires push,storekit,…` checks feature daemons; `verify` detects profile drift. `watch` slims new devices (kqueue on device sets), including xcodebuild parallel-testing clones in the `testing` set. Disk cleanup is limited to `Devices/<UDID>/data` and to fixed categories (Caches, Logs, tmp, opt-in LinguisticData). Most commands support `--json`. README numbers (R): stock 4.0 GB / 258 processes vs slim 0.9 GB / 70 processes on an M1 Pro 16 GB.

**manzanas (V).** Go daemon `manzanasd` on TCP `127.0.0.1:7433` (HTTP + WebSocket, **no auth by default**, optional bearer token). Lease manager is **in-memory** (`internal/lease`: TTL default 300 s, max 3600 s, FIFO queue per label set, renew grace). Warm pool parks simulators with SIGSTOP and thaws with SIGCONT; footprint watchdog recycles idle runaways above 3 GiB. Host safety gates: running-sim cap (4 on Apple silicon), 1-min load > 2×cores, < 5 GiB free disk. **No memory-pressure or swap input** to admission (grep for `memory_pressure`, `swapusage`, `hw.memsize` found nothing). No xcodebuild coordination, no DerivedData/storage management. Integrates simslim for golden images. Much of the surface is UI automation (AXe, WDA, mirroring, MJPEG streaming), which is out of scope for us.

**simfleet (V/R).** Bun HTTP API on `127.0.0.1:8790`, browser dashboard, Swift tray helper compiled on first use. Focus is React Native (Metro port leases, Expo build cache). Requires simslim and Bun. Agent attribution for Claude Code/Codex. Not a general Xcode/iOS native resource manager.

**SimCleaner (V).** Swift app with App Store (sandboxed) and Pro (non-sandboxed, notarized, macOS 27/Xcode 27) editions plus `simcleaner` CLI (Pro). Measures APFS private size per file via `getattrlist(ATTR_CMNEXT_PRIVATESIZE)` with `FSOPT_NOFOLLOW`, does not cross volumes, shows min/max reclaimable ranges, re-checks items before deletion, destructive CLI commands exit 2 without `--yes`. Strong prior art for our StorageKit; no resource/lease functionality.

**MobileBuildMCP (V).** Node MCP server + CLI with a background daemon; build/test/run for simulators and devices; skips macro validation; **Sentry runtime telemetry on by default** with opt-out (`MOBILEBUILDMCP_SENTRY_DISABLED`). Does not coordinate resource admission across agents. Complementary: we should interoperate, not replace.

**XcodesApp (V).** Xcode/runtime installation and `xcode-select` switching through a privileged helper; added a Clean Up window. Out of our scope except as a reference for runtime inventory and for what *not* to do (privileged helper).

**SimpleSimulatorManager (V).** Menu bar container browser, DB snapshots, stale-app detection, `SimulatorManagerMCP` (Swift). No resource management.

**SimLease/Simurgh (V/R).** Go daemon (single writer), Unix-socket versioned JSON, MCP (official Go SDK) + CLI, Broker (queue, capacity, build slots, memory pressure), Provisioner (simctl clone/boot/delete), Isolator (per-lease DerivedData, module cache, SwiftPM dir), Watcher (PID liveness/heartbeat/TTL), Reaper, journaled Store reconciled on restart, `exec` injects `-derivedDataPath`, `-clonedSourcePackagesDirPath`, `-destination`. Public Apple interfaces only. Benchmarks published, including unflattering ones (R): solo overhead 48.7 s vs 7.3 s per task due to cold DerivedData. **No license** → cannot reuse code; ideas are not copyrightable but we must design independently.

**Voltline simlease (V).** Swift 6, no dependencies. `leases.json` + exclusive `flock` around each read-modify-write; history log; budget = RAM minus reserved (max(8 GB, 25%)) and CPU budget = perf cores ÷ 2, cost model per slim/full simulator; reclaim on owner process exit; explicit statement that it is a convention, not enforcement.

**simvalet (V).** Python daemon on a Unix socket with SQLite state, sweeper every 2 s, fenced leases (monotonic fence token returned to the holder and required on release) — the right pattern for preventing stale holders from acting after expiry.

## 4. Feature comparison matrix

✔ = present (verified), ◐ = partial/limited, ✗ = absent, ? = not determined.

| Capability | SimSlim | manzanas | simfleet | SimCleaner | MobileBuildMCP | Xcodes | SSM | SimLease (Roshan) | simlease (Voltline) | simvalet | Simlock | **Proposed** |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Native Swift core | ✗ (Go) | ✗ (Go) | ✗ (TS) | ✔ | ✗ | ✔ | ✔ | ✗ | ✔ | ✗ | ✗ | ✔ |
| Zero runtime deps / single binary | ◐ | ✔ | ✗ (Bun) | ✔ | ✗ (Node) | ✔ | ✔ | ✔ | ✔ | ◐ (Python) | ✗ | ✔ |
| Simulator discovery (simctl JSON) | ✔ | ✔ | ✔ | ✔ | ✔ | ◐ | ✔ | ✔ | ✔ | ✔ | ✔ | ✔ |
| Per-simulator memory (phys_footprint) | ✔ | ✔ | ✔ | ✗ | ✗ | ✗ | ✗ | ? | ✗ | ✗ | ? | ✔ |
| Host memory pressure / swap aware admission | ✗ | ✗ (load avg) | ✗ | ✗ | ✗ | ✗ | ✗ | ◐ (memory pressure) | ◐ (static budget) | ✗ | ◐ (CPU/RAM capacity) | ✔ (pressure + swap rate + hysteresis) |
| Exclusive leases + TTL | ✗ | ✔ | ◐ (claims) | ✗ | ✗ | ✗ | ✗ | ✔ | ✔ | ✔ (fenced) | ✔ | ✔ (fenced) |
| Durable lease state across restarts | ✗ | ✗ (in-memory) | ? | ✗ | ✗ | ✗ | ✗ | ✔ (journal) | ✔ (JSON+flock) | ✔ (SQLite) | ? | ✔ (SQLite WAL) |
| Process-liveness reclaim / orphan detection | ✗ | ◐ | ? | ✗ | ✗ | ✗ | ✗ | ✔ | ✔ | ✔ | ✔ | ✔ |
| Warm pool / reuse | ✗ | ✔ (SIGSTOP park) | ✗ | ✗ | ✗ | ✗ | ✗ | ✔ (templates) | ✔ (idle warm) | ✔ | ✔ | ✔ |
| Build concurrency slots | ✗ | ✗ | ◐ (RN build cache) | ✗ | ✗ | ✗ | ✗ | ✔ | ✗ | ✗ | ✗ | ✔ |
| Per-lease DerivedData isolation | ✗ | ✗ | ✗ | ✗ | ◐ | ✗ | ✗ | ✔ | ✗ | ✗ | ✗ | ✔ (opt-in) |
| Storage analysis (APFS private size) | ◐ (per device) | ✗ | ✗ | ✔ | ✗ | ◐ | ✗ | ✗ | ✗ | ✗ | ◐ | ✔ |
| Safe cleanup with preview & protected paths | ◐ (device data only) | ✗ | ✗ | ✔ | ✗ | ◐ | ◐ | ◐ (own clones) | ◐ (own clones) | ✗ | ◐ (own devices) | ✔ |
| Daemon slimming | ✔ | via simslim | via simslim | ✗ | ✗ | ✗ | ✗ | ✗ | via simslim | via simslim | ? | via simslim (optional provider) |
| MCP stdio | ✗ | ✔ | ✗ (skill) | ✗ | ✔ | ✗ | ✔ | ✔ | ✗ | ✗ | ✔ | ✔ |
| Native GUI | ✔ (SwiftUI) | web | web + tray | ✔ | ✗ | ✔ | ✔ (menu bar) | ✗ | TUI | ✗ | web | ✔ (SwiftUI + menu bar) |
| UI automation (tap/stream) | ✗ | ✔ | ✔ | ✗ | ✔ | ✗ | ✗ | ✗ | ✗ | ✗ | ✔ | ✗ (non-goal) |
| Multi-Mac / remote | ✗ | ✔ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ (Tailscale previews) | ✔ | ✗ (non-goal) |
| Default telemetry | ✗ | ✗ | ✗ | ✗ | ✔ Sentry (opt-out) | ? | ? | ✗ | ✗ | ✗ | ? | ✗ |
| Listens on TCP | ✗ | ✔ (no auth default) | ✔ | ✗ | ? | ✗ | ✗ | ✗ (Unix socket) | ✗ | ✗ (Unix socket) | ✔ (token) | ✗ (Unix socket / XPC only) |

## 5. Honest assessment

1. **The core problem is no longer unsolved.** Between October and December 2026 at least five open-source projects shipped simulator leasing for parallel AI agents (manzanas, SimLease, Voltline simlease, anivaros simlease, simvalet, Simlock). Three of them already combine leasing with some resource admission. SimSlim solves the per-simulator RAM problem effectively, and SimCleaner solves storage analysis well.
2. **No single project combines all of these** in a native, dependency-free, local-only form: memory-pressure + swap aware admission with hysteresis, durable fenced leases, build slots with DerivedData isolation, APFS-correct storage intelligence, SimSlim as an optional provider, a native SwiftUI dashboard/menu bar and MCP + CLI sharing one authority. The nearest is SimLease (Roshan), which has **no license** and is Go-only without GUI or storage features.
3. **The ecosystem is young and fragmented** (most projects < 6 months old, v0.x). Consolidation is likely; any new entrant must differentiate on quality of measurement, safety and integration, not on "leases exist".
4. **Integration options instead of duplication:**
   - Use **SimSlim** as an optional provider (MIT, active, `--json`) — do not reimplement slimming.
   - Do **not** reimplement UI automation (MobileBuildMCP, ios-simulator-mcp, manzanas already do it). Instead, expose leases that those tools can consume (UDID + `-derivedDataPath` env).
   - Contributing memory-pressure admission upstream to **Voltline simlease** (Swift, MIT) is a credible alternative path; see decision D-001 in `decision-log.md`.

## 6. Genuine competitive gaps (candidate differentiators)

| Gap | Evidence | Confidence |
|---|---|---|
| Admission driven by kernel memory pressure level + swap-out rate with hysteresis/cooldown, not static budgets or load average | manzanas uses load avg; Voltline uses static RAM budget; SimLease mentions memory pressure (implementation not reviewed in depth) | Medium |
| Unified "resource + storage" view: what is consuming RAM *and* disk across simulators, clones, DerivedData, with APFS private-size accounting | SimCleaner does storage only; SimSlim per-device only | High |
| Build coordination for native Xcode projects (slots, per-project DerivedData policy) integrated with simulator admission | Only SimLease has build slots | Medium |
| Native SwiftUI dashboard + menu bar over the same authority as CLI/MCP | No leasing project has a native GUI | High |
| Strict, documented safety model (fenced leases, protected paths, preview-only cleanup, no TCP listener, no telemetry) | Several projects listen on TCP or send telemetry by default | Medium |
| Observability of unmanaged load (simulators/builds started outside the tool) feeding admission | None found that does this explicitly | Medium |

## 7. Risks from the landscape

- Fast-moving competitors may close the gaps above before our Phase 05.
- SimLease could add a permissive license and a GUI, making it the obvious choice.
- Apple could change CoreSimulator behaviour (e.g. Device Hub in Xcode 27, noted by SimCleaner) affecting all tools equally.

## 8. Sources

All URLs in sections 1–2 were cloned successfully on 2026-12-09. Simlock details beyond the license file come from https://incubator.callstack.com/simlock/.

## 9. Phase 02 update (2026-12-09)

Method: the Phase 00 repositories were re-checked with `git ls-remote`/shallow clones; new projects were found by web/GitHub search for "simulator memory", "AI agent RAM mac", "simctl lease", "dev stack RAM". Only facts read from source/README are marked V.

### 9.1 Changes to known projects

| Project | Change since Phase 00 |
|---|---|
| SimSlim | Unchanged: v0.16.0 = HEAD `364ace3` [V] |
| Simlock (Callstack) | v0.11.0: changelog/ADR updates only; no new resource features found [V] |
| Others (manzanas, simfleet, SimCleaner, MobileBuildMCP, XcodesApp, SSM, SimLease variants, simvalet) | No change relevant to this analysis [V: HEAD/tag check] |

### 9.2 New projects

| Project | URL | License | Last commit | Language | Relevance |
|---|---|---|---|---|---|
| **Ramback** (CLI + MCP; engine of a closed-source menu bar app) | https://github.com/heykadirhan/ramback-cli | MIT (© 2026 Kadir Yılmaz) | 2026-10-27 (`7c9861f`) | Swift 6.2, ~2.5k LOC | **High overlap with host-wide resource intelligence.** Groups the dev stack (simulators incl. Xcode Previews, emulators, Gradle/Kotlin daemons, Xcode helpers, Docker by Compose project, bundlers, dev servers, tunnels, DBs, coding agents Claude Code/Codex/Cursor Agent/Gemini CLI with the servers they started); memory "as Activity Monitor counts it" (phys_footprint), one row per process; shows pressure and swap. Reads full process argv (KERN_PROCARGS2) for agent and simulator detection. **Acts**: `stop`, `free <GB>` (simctl shutdown, `adb emu kill`, `docker stop`, SIGTERM to process trees), MCP tools `list_running`, `stop`, `free_memory`, `find_free_port` [V] |
| Mac Memory Monitor | (menu bar app; source repository not identified) | ? | 2026-11-28 (announcement) | ? | Menu bar memory monitor that can pause idle Claude Code sessions [R, unverified] |
| simless (Abacus.AI) | GitHub `abacusai/simless` | Apache-2.0 | 2026-11 | Swift | Simulator-free SwiftUI checks: reduces the need for simulators in agent loops rather than managing them [V: README] |
| SimLease (jdelaire) | GitHub `jdelaire/SimLease` | MIT | 2026-11 | Swift | Command shims that serialize simulator use between agents; no memory awareness [V: README] |

### 9.3 Implemented-vs-implemented comparison (Phase 02 state)

Only shipped capabilities are compared. Our planned features (admission, leases, build slots, storage cleanup, MCP, GUI) are **not** counted.

| Implemented capability | srm (Phase 01–02) | Ramback | SimSlim | manzanas | SimLease (Roshan) |
|---|---|---|---|---|---|
| Per-process phys_footprint, exclusive grouping | ✔ | ✔ | ◐ (per device) | ◐ | ? |
| Coding-agent attribution | ◐ (path + verified ancestry; `node` scripts ambiguous without argv, Q-021) | ✔ (argv) | ✗ | ✗ | ✗ |
| Per-simulator attribution | ◐ (launchd_sim UDID, not live-verified) | ✔ | ✔ | ✔ | ? |
| Shared CoreSimulator services kept separate | ✔ | ? | ◐ | ? | ? |
| Explicit validity/confidence per value, missing ≠ 0 | ✔ | ✗ | ✗ | ✗ | ✗ |
| Derived rates (swap-in/out, page-in/out, CPU, disk) with discontinuity/sleep/reboot handling | ✔ | ✗ (levels only) | ✗ | ✗ | ? |
| Per-group CPU from CPU-time deltas, PID-reuse safe | ✔ | ? | ◐ (`ps` %cpu) | ? | ? |
| Bounded, non-overlapping sampler with skip/drop reporting | ✔ | ✗ (on demand) | ✗ | ? | ? |
| Stops/frees processes or simulators | ✗ (by design) | ✔ | ✔ (shutdown) | ✔ | ✔ |
| MCP | ✗ (planned) | ✔ | ✗ | ✔ | ✔ |
| GUI | ✗ (planned) | ✔ (closed source) | ✔ | web | ✗ |
| Leasing / admission | ✗ (planned) | ✗ | ✗ | ✔ (load avg) | ✔ (memory pressure) |

### 9.4 Assessment

1. "Show me what is eating RAM on my dev Mac, including agents and simulators" is now **an implemented, MIT, Swift product** (Ramback) with MCP and a menu bar app. Host-wide attribution alone is not a defensible differentiator; Ramback's argv-based agent detection is ahead of ours.
2. What remains unoccupied, as far as verified: **admission and coordination** of simulator boots and builds for parallel agents, driven by pressure dynamics (swap-out rate, pressure transitions) with explicit measurement validity, without ever terminating user processes. Ramback is a reactive "stop things" tool; leasing projects use static budgets or load average.
3. Our Phase 02 measurement layer (validity, confidence, rates, discontinuity handling) is a foundation for that admission logic, not a product by itself.
4. Interoperation over duplication: SimSlim stays an optional provider; Ramback-style attribution could be consumed or matched later, but our product must not compete on "stop/free".

Verdict and rationale: `reviews/phase-02-differentiation-gate.md`.
