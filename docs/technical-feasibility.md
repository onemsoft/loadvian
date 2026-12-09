# Technical Feasibility

Status: Phase 00. Labels: **[V]** verified on the target host or in reviewed source code, **[D]** documented Apple API / tool, **[U]** works but undocumented (stable in practice, must be guarded), **[P]** private / fragile (excluded from the stable product), **[A]** assumption to validate in a Phase 01/02 spike.

## 1. Resource intelligence — measurement mechanisms

| Signal | Recommended mechanism | Class | Notes / tradeoffs |
|---|---|---|---|
| Physical memory size | `sysctlbyname("hw.memsize")` | D | Constant; read once |
| Per-process memory | `proc_pid_rusage(pid, RUSAGE_INFO_V4…)` → `ri_phys_footprint` | D (libproc header, public) | Same value Activity Monitor "Memory" shows; includes compressed and swapped dirty memory. Works for same-user processes without root [A: verify for every simulator process; all run as the user]. Avoid RSS sums: they double-count shared pages and omit compressed pages [V: SimSlim docs + host capture] |
| Process tree | `proc_listallpids` + `proc_pidinfo(PROC_PIDTBSDINFO)` (ppid, comm, start time) | D | Cheap (< 1 ms per 1,000 pids [A]). Identify simulator trees by the `launchd_sim` root whose ancestry/arguments map to a UDID [A: exact mapping method to be spiked; SimSlim maps via `launchd_sim` per device] |
| Kernel memory pressure (event) | `DispatchSource.makeMemoryPressureSource(eventMask: [.normal,.warning,.critical])` | D | Push-based, zero polling cost. Coarse (3 levels) |
| Kernel memory pressure (level) | `sysctlbyname("kern.memorystatus_vm_pressure_level")` → 1 normal, 2 warn, 4 critical | U [V: returned 2 on host] | Needed for on-demand reads at admission time. Guard: if unavailable, fall back to dispatch source state |
| Memory composition | `host_statistics64(HOST_VM_INFO64)` → free, active, inactive, speculative, wired, compressor pages, swapins/swapouts, pageins/outs | D (Mach) | Counters are cumulative; compute rates between samples |
| Swap | `sysctlbyname("vm.swapusage")` → `xsw_usage` | D/U | Used/total. Swap *rate* (swapouts/s from `HOST_VM_INFO64`) is the better pressure signal than swap *usage*, which on macOS stays high long after pressure ends [V: 95 % used with 79 % CPU idle on host] |
| Host CPU | `host_statistics(HOST_CPU_LOAD_INFO)` ticks delta; `host_processor_info` per core | D | Per-cluster (P/E) split possible via `hw.perflevel*` core counts |
| Process CPU | `ri_user_time + ri_system_time` delta from `proc_pid_rusage` | D | Units are Mach absolute time on Apple silicon — convert with `mach_timebase_info` [A: confirm units on macOS 27] |
| Load average | `getloadavg()` | D | Lagging; secondary signal only |
| Thermal state | `ProcessInfo.processInfo.thermalState` | D | Useful for build throttling |
| Disk capacity | `URLResourceValues.volumeAvailableCapacityForImportantUsage` (includes purgeable) and `volumeAvailableCapacity` (strict) | D | Report both; `diskutil` did not print purgeable on macOS 27 [V] |
| Disk I/O (process) | `ri_diskio_bytesread / ri_diskio_byteswritten` | D | Cheap per-process deltas |
| Disk I/O (device) | IOKit `IOBlockStorageDriver` "Statistics" dictionary | D | Optional; only for dashboard |
| Simulator boot state | `xcrun simctl list devices -j` (`state`), `xcrun simctl bootstatus <udid> -b` for readiness | D | Authoritative. **Simulator.app window state is irrelevant**: devices boot headless via `simctl boot` and closing a Simulator window is not assumed to shut a device down [A: closing-window behaviour to be confirmed in spike S-01, without extra boots unless approved] |
| Device-set changes | FSEvents / `DispatchSource` (kqueue) on `~/Library/Developer/CoreSimulator/Devices` and `~/Library/Developer/XCTestDevices` | D | Lets discovery be event-driven instead of polling `simctl` |
| Build activity | Process table: `xcodebuild`, `SWBBuildService`/`XCBBuildService`, `swift-frontend`, `clang`, `ld` trees + managed-wrapper registry | D | Unmanaged builds are *observable* but not *controllable* |
| CoreSimulator framework | `CoreSimulator.framework` (SimServiceContext, SimDevice) | **P** | Faster and richer than `simctl`, but private and version-coupled. Excluded from stable product; may be evaluated as an *experimental* backend only |

### 1.1 Host-wide attribution and simulator process mapping (R-006)

- Application grouping: walk all pids (`proc_listallpids`), read ppid/start time (`PROC_PIDTBSDINFO`), executable path (`proc_pidpath`), and group helpers under their app bundle (path prefix `/Applications/<App>.app/`) or agent executable (`claude`, `codex`, `cursor-agent`, `node` with known parents). Confidence per group: `high` / `partial` (some values unreadable → lower bound) / `unknown`.
- Sums of `phys_footprint` are **attributed totals**, not host usage: shared pages, compressed/swapped pages, GPU and kernel memory mean process sums and host counters do not reconcile exactly. Host usage always comes from host counters.
- Simulator mapping hypothesis (spike S-01): each booted device has one `launchd_sim` whose argv contains `…/Devices/<UDID>/…` (or the device-set path for XCTest clones); its descendants are the device's processes. Alternatives to evaluate: `simctl spawn <udid> launchctl print` (inside-device view), `simctl list -j` `dataPath`, process environment (`SIMULATOR_UDID`) — environment reading of other processes needs `KERN_PROCARGS2` and is the same-user boundary [A].
- Attribution states: `matched/high`, `matched/partial`, `not_found`, `ambiguous`, `error`. Anything but `matched` produces `unknown` memory, never 0. The benchmark script `sim_footprint.sh` already follows this contract.

**Cost estimate [A]:** one full sample (host stats + pressure + swap + pid walk + rusage for ~300 pids) should be < 5 ms CPU on an M4. Validate in Phase 02 with `benchmarks/scripts/measure_self_overhead.sh`.

**`simctl` latency [A]:** `simctl list -j` spawns a process and talks to CoreSimulatorService; expected 100–400 ms. Cache results and refresh on FSEvents rather than polling.

## 2. Storage intelligence

### 2.1 Locations (verified on host unless noted)

| Category | Path | Owner | Default safety class |
|---|---|---|---|
| Simulator devices (default set) | `~/Library/Developer/CoreSimulator/Devices/<UDID>` | CoreSimulator | Protected (user data). Deletion only via `simctl delete`, only with explicit approval |
| XCTest parallel-testing clones | `~/Library/Developer/XCTestDevices` | xcodebuild | Candidate when no xcodebuild/xctest is running (0 entries on host) |
| SwiftUI Preview devices | `~/Library/Developer/Xcode/UserData/Previews/Simulator Devices` [A] | Xcode | Candidate when Xcode not running |
| Runtimes | `simctl runtime list -j`; disk images under `/Library/Developer/CoreSimulator/Volumes`, cryptexes under `/private/var/run/com.apple.security.cryptexd/mnt` [V] | system | **Protected**. Read-only reporting; deletion only via `simctl runtime delete` in a separately approved future feature |
| DerivedData | `~/Library/Developer/Xcode/DerivedData/<Project>-<hash>` (+ `ModuleCache.noindex`, `CompilationCache.noindex`, `SDKStatCaches.noindex`) [V] | Xcode | Candidate only when no build for that project is active; regenerable at the cost of a cold build |
| Archives | `~/Library/Developer/Xcode/Archives` (absent on host) | user | **Protected** (dSYMs for crash symbolication) |
| Device support | `~/Library/Developer/Xcode/iOS DeviceSupport` (1 entry) | Xcode | Candidate for versions no longer connected; re-downloadable |
| SwiftPM caches | `~/Library/Caches/org.swift.swiftpm`, `~/Library/org.swift.swiftpm` [V] | SwiftPM | Caches candidate; `~/Library/org.swift.swiftpm` contains configuration/collections → protected |
| Simulator logs | `~/Library/Logs/CoreSimulator` (9 entries) | CoreSimulator | Candidate (diagnostics value — age-based) |
| Per-device caches/logs/tmp | `Devices/<UDID>/data/**/{Caches,Logs,tmp}` | apps | Delegate to SimSlim `disk-plan`/`disk-clean` or implement same bounded rules |
| CoreSimulator caches | `~/Library/Developer/CoreSimulator/Caches` (incl. dyld shared cache) | CoreSimulator | **Do not delete dyld cache**: removing it makes every simulator process load private copies (≈10× memory per SimSlim issue #46) |

### 2.2 Size semantics (revised, R-008)

| Field | Definition | API | Notes |
|---|---|---|---|
| Logical size | Sum of file lengths | `totalFileSizeKey` / `fileSizeKey` | Not what `du` reports |
| Allocated size | Allocated blocks; APFS clones counted fully per reference; sparse files by allocation | `totalFileAllocatedSizeKey`; **`du -skx` reports this** | Phase 00 docs previously mislabelled `du` output as logical size; corrected |
| APFS private size | Bytes not shared with other files, where supported | `getattrlist(ATTR_CMNEXT_PRIVATESIZE, FSOPT_ATTR_CMN_EXTENDED \| FSOPT_NOFOLLOW)` [V: used in SimCleaner, MIT] | `unknown` when unsupported or `st_nlink > 1` |
| Estimated reclaimable | A range with stated holds (snapshots, open files, Trash on same volume) | derived | Never "exact"; private size alone is not reclaimable space |
| Observed free-space delta | Δ `volumeAvailableCapacity` around an operation | measured | Observation only; concurrent writers affect it |

Rules: never follow symlinks, never cross volumes (`st_dev`), unknown stays unknown, low QoS with byte/entry/time budgets, and pause or abort scans when memory pressure is not normal or cannot be read. Details: `storage-safety.md`.

## 3. Inter-process communication (revised, R-009)

| Option | Pros | Cons | Verdict |
|---|---|---|---|
| **Unix domain socket** (`0600` socket in a `0700` dir) + length-prefixed versioned JSON | Works for CLI, MCP, scripts and the Swift app; peer UID/PID; no network exposure; used by SimLease and simvalet [V] | Own framing, versioning and limits | **Single transport for all initial clients** |
| XPC Mach service (`XPCSession`/`NSXPCConnection`) | launchd activation, audit token, code-signing requirement checks | Second server and auth path; awkward for Homebrew installs; does not provide same-user isolation | **Deferred** until a concrete requirement exists |
| Loopback TCP/HTTP | Easy tooling | Reachable by any local process and by browsers (DNS rebinding); manzanas ships unauthenticated by default [V] | Rejected |
| SQLite only, no daemon | Nothing to manage | Nobody enforces TTLs/heartbeats/pressure between calls | Read-only status fallback only |
| `flock` + JSON | Trivial; Voltline uses it [V] | Not queryable, no event loop | Rejected as primary |

The protocol is defined independently of the transport (`architecture.md` §6), so a second transport can be added later without changing message semantics.

## 4. Language, packaging and dependencies

- Swift 6.4.2 toolchain available on host [V]. Swift Package Manager workspace with library targets (`SimulatorKit`, `ResourceKit`, `HostIntelKit`, `StorageKit`, `SchedulerKit`, `PolicyKit`, `SafetyKit`, `RecoveryKit`, `StateStore`) and executables (`daemon`, `cli`, `mcp`), plus an Xcode project only for the SwiftUI app.
- **SQLite:** link the system `libsqlite3` (SQLite 3.54.0 on host [V]) through a thin in-house wrapper; avoids GRDB/SQLite.swift dependencies. Tradeoff: more code to own; benefit: zero third-party runtime deps.
- **Argument parsing:** `swift-argument-parser` (Apple, Apache-2.0) is the only proposed third-party dependency (build-time; compiled in). Phase 01 ships with **no** dependencies and a hand-written parser (D-024, Q-022).
- **MCP:** the official Swift MCP SDK exists (`modelcontextprotocol/swift-sdk`) [A: verify license, maturity and transport support at Phase 07]. Alternative: implement the stdio JSON-RPC subset ourselves (~1 kLOC) to keep zero deps. Decision deferred (D-006).
- **Process execution:** `Foundation.Process` with argument arrays only (`executableURL` + `arguments`), never `/bin/sh -c`. Absolute path to `xcrun` resolved via `xcode-select -p`/`xcrun --find`.
- **Homebrew:** a formula can build from source with `swift build -c release` (Voltline simlease does this [V]); the GUI app is better shipped as a cask with a notarized DMG (Phase 10).

## 5. Feasibility verdict per capability

| Capability | Feasible with public APIs? | Risk |
|---|---|---|
| Simulator discovery & boot state | Yes (`simctl -j`, FSEvents) | Low |
| Per-simulator memory | Yes (`proc_pid_rusage` + tree mapping) | Medium (UDID ↔ process mapping must be validated) |
| Host pressure/swap/CPU | Yes (Mach + sysctl + dispatch source) | Low; one undocumented sysctl guarded |
| Leasing with crash recovery | Yes (daemon + SQLite + PID/start-time liveness) | Medium |
| Admission control | Yes (policy over the above signals) | Medium (threshold tuning needs benchmarks) |
| Build coordination | Partial: only for builds launched through the wrapper/MCP | High expectation risk — must be communicated honestly |
| Storage analysis (APFS-correct) | Yes (`getattrlist` private size) | Low–medium (scan cost) |
| Safe cleanup | Yes, preview-first via `simctl` and bounded `FileManager` ops | Medium (safety-critical; Phase 03) |
| Slimming | Delegate to SimSlim | Dependency risk (see `simslim-integration.md`) |
| Controlling unmanaged `simctl`/`xcodebuild` | **No** — no interception without hooks/shims or privileged components | Documented limitation |

## 6. Phase 01 findings (read-only spikes, see `docs/spikes/phase-01-engineering-spikes.md`)

| Topic | Finding | Status |
|---|---|---|
| Pressure level | `kern.memorystatus_vm_pressure_level` readable as the user in ~27 µs; `DispatchSource` memory-pressure source delivers no initial event → sysctl is the source of truth, dispatch source is a change trigger (D-027) | Partially verified |
| Per-process footprint | `proc_pid_rusage` readable for all 538 same-user processes; 196 other-user processes denied (reported as `permission_denied`, never zero); full walk 5.65 ms | Verified |
| Host-wide grouping | Bundle-path grouping works for GUI apps + helpers; `node`-hosted CLI agents are not attributable by path (Q-021) | Partially verified |
| UDID → process tree | Not observable: no simulator was booted (Q-007) | Blocked |
| `simctl list -j` cost | 186–236 ms, 119 KB, n=3 under WARN pressure (Q-023 for a normal-pressure distribution) | Partially verified |
| Socket activation | `Sockets` / `launch_activate_socket(3)` documented in macOS 27.2 SDK; no prototype (Q-009) | Desk only |
| DerivedData identity | `info.plist` `WorkspacePath` present and valid for 4/4 project dirs | Partially verified |
| Host statistics | `host_statistics64(HOST_VM_INFO64)` page size 16 384; counters agree in magnitude with `vm_stat` captured seconds apart | Verified (single sample) |

## 7. Phase 02 findings (reference host, release build, pressure WARN)

| Item | Result |
|---|---|
| Host sample (sysctl + Mach + IOKit disk stats) | 0.2–0.65 ms per tick (`collectionSeconds`) [V] — within the 10 ms budget |
| Full process attribution scan (~528 pids, libproc, rusage, bundle plists) | 35 ms wall clock (first run, cold plist cache) [V] — over the 10 ms "sample incl. process walk" budget, so attribution runs every 10 s (stretched under pressure), not every host tick |
| `srm resources snapshot` | 0.43 s real (process start dominated), 11.2 MB max RSS [V] |
| `srm host top` (two scans 1 s apart) | 1.16 s real, 0.06 s CPU, 15.4 MB max RSS [V] |
| `srm resources watch --count 3 --interval 2` | 8.3 MB max RSS, ~0 CPU [V] |
| Readable process memory | same-user processes readable; other users `permission_denied` (as S-03) [V] |
| CPU per group | from CPU-time deltas over ~1.1 s [V] |
| IOKit disk statistics | available without privileges; 26.6 MB/s read observed in a burst [V]; double counting with disk images possible [A] |
| Simulator attribution | implemented; **not live-verified** (0 booted devices) |


## 8. Phase 03 findings (storage, reference host, pressure WARN)

| Item | Result |
|---|---|
| `O_NOFOLLOW_ANY` | Available on macOS 27.2; combined with `O_NOFOLLOW` → `EINVAL`; alone it rejects a symlink final component with `ELOOP` [V] |
| `getattrlistat(ATTR_CMNEXT_PRIVATESIZE)` | Works per file without privileges; clones report 0 private bytes [V]; roughly halves scan throughput [V] |
| Fixture scan throughput (release, 21 021 entries) | ~434 k entries/s without private size, ~206 k entries/s with it; 3 open directories peak [V] |
| `simctl runtime list -j` | Read-only; gives `sizeBytes`, `kind`, `deletable`, `lastUsedAt`, mount state; image paths are system locations and are not retained [V] |
| Lightweight storage commands (release) | 0.2–1.2 s wall (simctl dominated), ~14 MB max RSS [V] |
| DerivedData Xcode hash | Recomputed hash matched 4/4 projects on the host [V]; more projects needed (Q-027) |
| Detailed real-host scan | Not run: pressure never normal, no measurement window (Q-026) |

## 9. Phase 04 findings (daemon, IPC, SQLite; reference host, pressure WARN)

| Item | Result |
|---|---|
| `SQLITE_OPEN_NOFOLLOW` | Rejects a symlink in **any** path component (`/tmp`, `/var` → `/private/...`, extended code 1550); resolve the parent directory with `realpath`, keep the file name unresolved [V] |
| Swift 6 top-level closures | A `DispatchSource` handler written in top-level `main.swift` code is main-actor isolated and traps (`dispatch_assert_queue`, SIGTRAP) when it runs on another queue; install it from a nonisolated function [V] |
| `getpeereid` / `LOCAL_PEERPID` | Work without privileges on Unix sockets [V]; attribution only, not authentication |
| `CLOCK_MONOTONIC_RAW` vs uptime | Used for deadlines (includes sleep); divergence detection implemented, sleep not exercised live [A] |
| Daemon footprint | ~4.3 MB `phys_footprint` idle, ~5.2–5.4 MB after 64 leases; ~0.2 % CPU idle at 250 ms tick [V] |
| IPC / lease latency | `hello` p50 0.5 ms; acquire/release p50 ~2.5 ms, SQLite transaction p50 ~0.2 ms [V] |
| Startup / crash restart | ~20–30 ms to first `hello`; restart with 32 leases ~31–36 ms [V] |
| Concurrency | Zero double grants across in-process, two-connection and 8-process races (light load) [V] |
