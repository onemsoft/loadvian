# M20 — Own consumption and discovery speed

Status: **measured** on the reference Mac, 2026-12-24. Short windows on one machine under its normal load; not an average over Macs and not a release measurement (V-2902).

## Method

- CPU and memory: `benchmarks/scripts/loadvian-rusage.swift`. CPU is user and system time divided by wall time, in percent of **one core**; child processes that ended (`simctl`) are listed apart. Memory is `phys_footprint`, never RSS. Disk is `ri_diskio_byteswritten`.
- Build: SwiftPM release configuration, local signature, own bundle identifier, isolated service in a test home (`--test-namespace`). The measuring build has the development options compiled in, because the isolated service needs them to list simulators.
- Settings: refresh every 2 s (default), Turkish, menu bar on, three simulators installed, none running.
- Windows of 25 to 40 s after 8 to 12 s of rest; the long one is 900 s. One run per line.
- Mac16,1, Apple M4, 10 cores, 16 GB, macOS 27.3.1 (26C91), Xcode 27.3 (27C47). Load average about 2, browsers, editors and AI agents open. Memory pressure 1, except the "before" line, where it rose to 2 during the window.
- "Before" is commit `9a07468`. "After" is the source of `83b8fc0`, which equals the sources of the candidate. The first two dashboard windows ran shortly before its last small change (looked-up texts are kept), the third on the final source.

## Service and app

| State | Process | CPU before | CPU after | Footprint before | Footprint after |
|---|---|---|---|---|---|
| Service, no app | service | 0.79 % ¹ | **0.19 to 0.20 %** | 6.3 MiB | 5.1 to 5.2 MiB |
| Dashboard open | service | 0.89 % + 0.94 % `simctl` | **0.29 to 0.38 %** + 0.57 to 0.72 % ² | 6.3 MiB | 6.4 MiB |
| | app | 2.10 % | **1.05, 1.39 and 1.32 %** | 66 MiB | 119 to 137 MiB in the first minute, 66 MiB later |
| Menu bar only | service | not measured | 0.32 % + 0.32 % | | 6.4 MiB |
| | app | not measured | **0.34 %** | | 78 MiB, 52 s after the window was closed |
| Menu bar only, 900 s | service | not measured | 0.21 % + 0.33 % | | 6.5 MiB |
| | app | not measured | **0.23 %** | | 62 MiB |

¹ One minute after the app had been closed. ² 1.12 % before the simulator list was asked for less often.

Nothing was written to disk in any window. For comparison, v1.0.0 needed 0.87 % for the service alone and 2.19 % for the open window ([m5-c-overhead.md](m5-c-overhead.md)).

| Target of the brief | Result |
|---|---|
| Service at rest ≤ 0.5 %, ≤ 50 MiB | **Met:** 0.2 %, 5 MiB |
| Dashboard at rest ≤ 1 %, ≤ 150 MiB | Memory **met**; CPU **missed by a little**: 1.05 to 1.39 %. What is left is drawing the values that change every 2 s |
| No growth over time | No sign in 15 minutes with the window closed. Hours were not measured |
| Return to rest | The app fell from 137 to 78 MiB within a minute after its window was closed, later to 62 MiB |

Two other windows of the final source showed 0.21 and 0.33 % for the app, but the screen was locked and nothing was drawn. They are **not** dashboard values. For the third dashboard window the app was not the frontmost one at the start and the end; its CPU and memory show that it was drawing.

What was changed: D-412, the window's smallest size, the texts and the open app list (commit `83b8fc0`). Main costs before, from a stack sample: measuring the whole page for the smallest window size (almost half of the app's work), and asking macOS every 5 s for the space it could free (almost all of the service's sampling).

## Discovery

`benchmarks/scripts/discovery_bench.sh c312ba6 ba06716 WORKTREE`, 105,600 synthetic entries in 100 projects, release build, all states in turn, five runs. The working tree was the state committed as `9a07468`.

| Case | `c312ba6` (before the review) | `ba06716` (M19) | `9a07468` (M20) |
|---|---|---|---|
| No project in use | 0.28 to 0.37 s (one 1.05) | 1.40 to 1.68 s (one 2.53) | **0.68 to 0.70 s** (first two 1.44 and 1.65) |
| Every project in use | 0.28 to 0.29 s | 0.57 to 0.59 s | 0.57 to 0.59 s |

**M20-R1 (D-413), same script, 2026-12-24, three runs each in turn, Mac16,1, macOS 27.3.1, memory pressure 1, load about 2:**

| | `4cab058` | M20-R1 |
|---|---|---|
| Discovery, 105,600 entries, nothing in use | 0.72 to 0.76 s | **1.28 to 1.34 s** |
| Same, everything recently used (no process is read) | 0.57 to 0.59 s | 0.57 to 0.58 s |
| Process check of the discovery alone | 0.10 to 0.11 s | **0.69 to 0.70 s** |
| Process check before a deletion alone | 0.10 to 0.11 s | **0.87 to 0.93 s** |

CPU time equals the wall time (one thread). The gain of D-411 is given back where a decision depends on it; the target of 2 s is still met. All other numbers of this section describe `4cab058`.

Target of 2 s: **met**. Cause of the slowdown in M19 (TD-4006): the kernel was asked for every memory region of every process, about 1.28 million calls for 422 processes. It is now asked only for regions with a file, about 13,000 calls, 0.87 s to 0.09 s (D-411). The remaining 0.3 s is the private size of every file, a check that stays. `c312ba6` lacked both checks and is not a goal.

## Not measured

- The signed release build, energy and wake-ups.
- The app during a discovery, with many simulators running, or under critical memory pressure. Pressure was not produced artificially; that heavy scans and cleanups are refused from "warning" on is covered by tests.
- Hours of running.
