# Phase 01 Engineering Spikes (S-01 … S-08)

All spikes ran **read-only** on the reference host on 2026-12-09 (MacBook Pro M4, Mac16,1, 16 GB,
macOS 27.2.1 build 26B131, Xcode 27.2 build 27B52, Swift 6.4.2). No simulator was booted, shut down,
created, erased or deleted; no process was signalled; nothing was installed; no LaunchAgent was
created. Kernel memory pressure was **WARN (level 2)** for the whole session and swap was ~92 %
occupied (15.1 GB of 16 GB), so latency numbers below are *under pressure*, not a baseline.

Evidence tools (committed): `spikes/phase-01/probe.swift` (throwaway Swift prototype, compiled to
`/tmp`, not part of the package), `spikes/phase-01/capture_fixtures.sh`,
`spikes/phase-01/tools/sanitize_simctl.py`. Raw outputs stay in `spikes/phase-01/out/` (git-ignored).
The probe prints aggregates only: no executable paths, process names outside fixed groups, project
names, user names or process arguments (except UDID-shaped substrings of `launchd_sim` arguments).

Result vocabulary: **verified**, **partially verified**, **rejected**, **blocked**, **deferred**.

| Spike | Result | One-line conclusion |
|---|---|---|
| S-01 UDID → `launchd_sim` tree | **Blocked / deferred** | No simulator was booted; mapping not observable without a boot |
| S-02 `simctl list -j` latency, FSEvents | **Partially verified** | 186–236 ms under WARN (n=3); FSEvents deferred |
| S-03 `proc_pid_rusage` access | **Verified** (same user) | 538/538 same-user processes readable; other users denied |
| S-04 Host-wide grouping | **Partially verified** | App bundles group well by path; CLI agents under `node` cannot be attributed by path |
| S-05 Pressure signals | **Partially verified** | sysctl read in ~27 µs; `DispatchSource` gives **no initial event** |
| S-06 Socket activation (Homebrew) | **Partially verified (desk only)** | `Sockets` + `launch_activate_socket(3)` present in SDK/man page; no prototype run |
| S-07 Recorded parser fixtures | **Verified** | Real host captures added; all parsers pass (Linux awk; macOS run in build report) |
| S-08 DerivedData identity | **Partially verified** | 4/4 project dirs have `info.plist` `WorkspacePath` that exists; stability across runs not yet tested |

---

## S-01 Map UDID → `launchd_sim` process tree (R-006, Q-007)

- **Objective:** a reliable, public-data rule that maps a booted device UDID to its process subtree.
- **Method:** probe enumerates processes with `proc_listallpids`, selects executables ending in
  `/launchd_sim`, reads `KERN_PROCARGS2` **only for those**, extracts UDID-shaped substrings, walks the
  subtree via `pbi_ppid`, sums `phys_footprint`. Cross-check with `simctl list devices booted -j`.
- **Environment / live:** live, read-only. **Evidence:** `launchd_sim_count = 0`, `booted_udids = []`.
- **Result:** **blocked / deferred.** The brief forbids booting a device for this, and none was booted.
- **Limitations:** the rule (argument path contains `.../Devices/<UDID>/...`) is a hypothesis.
- **Implications:** Phase 02 attribution of simulator memory remains `not_found` until validated.
- **Approval needed:** either (a) run the committed probe while Onur happens to have a simulator booted,
  or (b) explicit approval for one disposable boot under D-021 rules.

## S-02 `simctl list -j` latency and FSEvents coverage

- **Method:** probe ran `/usr/bin/xcrun simctl list -j` through a bounded `Process` runner.
  Because pressure was not normal, iterations were reduced from 10 to **3** (gate built into the probe).
- **Evidence:** 235.9 ms, 199.2 ms, 186.1 ms; exit 0; 119 057 bytes each; no timeout.
- **Result:** **partially verified.** A single inventory read costs ~0.2 s under WARN; n=3 is not a
  distribution (no median/p90 claim). FSEvents coverage was **deferred**: observing it needs device
  state changes (boot/shutdown/create), which are prohibited in Phase 01.
- **Implications:** on-demand `simctl list` is acceptable for a CLI; a daemon must not poll it in a
  tight loop. `simctl list` may cause launchd to start CoreSimulatorService on demand (documented
  in `KnownCommand`); it does not boot devices.

## S-03 `proc_pid_rusage` access as the same user

- **Method:** `proc_pid_rusage(RUSAGE_INFO_V4)` over all PIDs; classify by `pbi_uid`.
- **Evidence:** 736 processes; same user: ok 538, denied 0, failed 0; other users: ok 2, denied 196;
  `proc_pidinfo(PROC_PIDTBSDINFO)` unavailable for 198 (non-owned) processes; self readable;
  PID 1 not readable. Full walk: **5.65 ms**.
- **Result:** **verified** for same-user processes (simulators, IDEs, browsers, agents all run as the
  user). Root/system processes are not readable without privileges and must be reported as
  `permission_denied`, never zero (no root helper — D-017/security model).
- **Implications:** a host-wide walk is cheap enough for periodic sampling (exact period: Phase 02).

## S-04 Host-wide grouping (Claude, Codex, Cursor, Chrome, Brave)

- **Method:** group same-user processes by fixed markers in the executable path
  (`/Claude.app/`, `/Cursor.app/`, `/Codex.app/`, `/Google Chrome.app/`, `/Brave Browser.app/`,
  `/Xcode.app/`, `/Simulator.app/`, `CoreSimulator`, `/bin/node`, `claude`/`codex` CLI paths); sum
  `phys_footprint` per group. Paths were never printed.
- **Evidence (attributed phys_footprint, not host usage):** Chrome 35 procs ≈ 9.26 GB; Brave 33 ≈
  5.57 GB; Cursor 29 ≈ 4.45 GB; Claude desktop 21 ≈ 4.09 GB; `node` (unattributed) 27 ≈ 2.15 GB;
  CoreSimulator 5 ≈ 62 MB; 383 same-user processes unmatched. Codex desktop / CLI markers: no match.
- **Result:** **partially verified.** Bundle-path grouping works for GUI apps and their helpers
  (helpers live inside the bundle). CLI agents (Claude Code, Codex CLI, MCP servers) typically run as
  `node`, so path alone cannot attribute them: 27 processes / 2.15 GB stayed `ambiguous`.
- **Limitations:** sums double-count shared memory and do not dedupe compressed pages; they exceed
  physical RAM by design and must never be presented as host usage (D-022).
- **Implications / open:** attributing `node` needs ancestry (parent app / terminal) and possibly
  argument inspection. Argument inspection is sensitive; it needs an explicit policy decision (Q-021).

## S-05 Pressure signals: sysctl vs `DispatchSource`

- **Method:** read `kern.memorystatus_vm_pressure_level`; read `vm.swapusage` and
  `host_statistics64(HOST_VM_INFO64)`; register `DispatchSource.makeMemoryPressureSource([.normal,
  .warning, .critical])` and observe for 3 s.
- **Evidence:** sysctl level 2, errno 0, read time **27 µs**; swap 15.84 GB used of 17.18 GB,
  encrypted; page size 16 384; `DispatchSource` delivered **no event within 3 s** while the level was
  already WARN.
- **Result:** **partially verified.** The dispatch source reports *transitions*, not the current state,
  so startup must read the sysctl first; the source can only be a change trigger. Behaviour under
  repeated transitions and stale-snapshot detection were not observable in a passive 3 s window.
- **Implications:** `ResourceKit` reads the sysctl on every snapshot (cheap) and maps unknown
  levels to `unknown` (never `normal`). Proposed as D-027.

## S-06 Unix socket on-demand activation for Homebrew-style installs (Q-009)

- **Method:** desk research only: `man launchd.plist` (Sockets section; SockType, SockPassive,
  SockNodeName, SockServiceName, SockFamily, SockProtocol, SockPathName), SDK header
  `usr/include/launch.h` (`launch_activate_socket` declared). No plist written, nothing loaded.
- **Result:** **partially verified (desk).** The documented mechanism exists on macOS 27.2 SDK; a
  Homebrew formula can ship a LaunchAgent plist with `Sockets` → `SockPathName`. Not validated: path
  permissions, socket ownership, behaviour on upgrade, interaction with `brew services`.
- **Approval needed:** a throwaway prototype requires loading a LaunchAgent into the user's launchd,
  which is prohibited in Phase 01 → deferred to Phase 04 with explicit approval.

## S-07 Recorded parser fixtures

- **Method:** `capture_fixtures.sh` captured `vm_stat`, `sysctl vm.swapusage`, `iostat -c 2 -w 1`,
  `top -l 1 -n 15 -o mem -stats pid,mem`, `ps -axo pid=,ppid=,rss=`, `xcrun simctl list -j`
  (bounded with timeouts). Sanitized copies are in `benchmarks/tests/fixtures/recorded/` (provenance in
  `PROVENANCE.md`) and `Tests/SimulatorKitTests/Fixtures/recorded-simctl-list.json` (20 UDIDs replaced
  with fake `FA4E0000-…` UDIDs, `/Users/<name>` → `/Users/USER`).
- **Result:** **verified.** New `run_tests.sh` checks parse the recorded outputs (vm_stat with 16 KiB
  pages, swapusage, 3-disk iostat, 15 top rows); the Swift parser parses the recorded inventory
  (2 runtimes, 133 device types, 20 devices, zero issues). macOS (BSD awk, bash 3.2) results are in the
  Phase 01 report.

## S-08 DerivedData identity (read-only, no builds)

- **Method:** list top-level `~/Library/Developer/Xcode/DerivedData` (no recursion), match
  `<Name>-<28 lowercase letters>`, read each `info.plist` `WorkspacePath`, check that path exists.
  No names or paths printed.
- **Evidence:** 8 top-level dirs; 1 shared cache dir; 4 match the hash pattern; 4 `info.plist`
  readable; 4 have `WorkspacePath`; 4 paths exist; 3 dirs did not match the pattern (contents not inspected).
- **Result:** **partially verified.** `WorkspacePath` gives the project/workspace part of the
  D-016 identity; scheme and configuration class are not recorded there and must come from the build
  request. Stability across runs (same identity after Xcode updates) was not testable without builds.

## Approvals still required

1. S-01: a moment when a simulator is already booted (or one approved disposable boot).
2. S-02 FSEvents and S-05 transitions: observing device/pressure changes (no boots by us).
3. S-06: loading a throwaway LaunchAgent (Phase 04).
4. S-04: policy for reading process arguments of `node` processes (Q-021).
