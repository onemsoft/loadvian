# M21: own consumption, process check and discovery

Status: **measured** on the reference Mac (Mac16,1, M4, 16 GB, macOS 27.3), 2026-12-25, memory pressure 1. Short windows on one machine under its normal load. Not a signed build.

## Window open and closed (TD-4020)

`benchmarks/scripts/closed_window.sh <source> <work folder> 12 30`: release build, own bundle identifier, isolated service, every page shown once, then the Overview; 12 s rest, 30 s window. The window is kept in front, because a covered window costs almost nothing. One run per state, directly after each other.

| | Baseline `d5216ae` | M21 | Target |
|---|---|---|---|
| Open: app CPU | 1.18 % (+ 0.31 % `simctl`) | **0.98 %** (+ 0.29 %) | ≤ 1 %, met by a hair |
| Open: app footprint | 146.8 MiB | **146.3 MiB** | ≤ 150 MiB, met by a little |
| Closed: app CPU | 0.20 % | **0.08 %** | ≤ 0.5 %, met |
| Closed: app footprint | 87.5 MiB | **79.7 MiB** | ≤ 85 MiB, met |
| Service CPU | 0.20 to 0.36 % | 0.24 to 0.37 % | ≤ 0.5 %, met |
| Service footprint | 5.8 MiB | 5.9 MiB | ≤ 50 MiB, met |

**Spread.** Other valid runs of the day, same method but the window not kept in front:

| Run | Open | Closed |
|---|---|---|
| Baseline | 0.67 %, 121.3 MiB | 0.14 %, 75.3 MiB |
| M21, first | 1.02 %, 139.5 MiB | 0.07 %, 81.3 MiB |
| M21, second | 1.31 %, 94.7 MiB | 0.16 %, **88.5 MiB** |
| M21, third | 0.84 %, 103.6 MiB | 0.03 %, 74.2 MiB |

So the open window is **at** the target, not safely below it, and the closed footprint can be above 85 MiB in the first minute. A run in which macOS reported the window as covered or not shown is not counted.

**Cause of TD-4020.** In the signed 1.5.0, after some time of use, a stack sample of the closed window showed `NSHostingView.layout` and `ViewGraph.update`: the views of the closed window were still laid out on every observed change. M21 removes the content of a closed window. In its closed window a 10 s sample shows no layout work. The large value of daily use (about 1 % and 102 MiB) came after longer use of a signed build and was not reproduced in these short runs; whether it is gone there is open (V-4011).

**Opening again:** 79.8 MiB closed, 136.4 MiB five seconds after opening through macOS, so the content is built again.

## Complete process check (TD-4018)

`OpenHandleScannerTests.testMeasureUnansweredPasses`, 25 checks per line. Load: loops that start and end short processes.

| Load | One pass (before): unknown | Up to four passes (M21): unknown | Time, median / longest |
|---|---|---|---|
| none | 0 of 25 | 0 of 25 | 0.93 s → 0.96 s |
| 2 loops | 3 of 25 | **0 of 25** | longest 3.6 s |
| 6 loops | 13 of 25 | **4 of 25** | 2.3 s / 5.9 s |

No false "in use". "Unknown" still refuses.

## Discovery

`RUNS=3 benchmarks/scripts/discovery_bench.sh d5216ae WORKTREE`, 105,600 synthetic entries in 100 projects:

| | Baseline | M21 | Target |
|---|---|---|---|
| No project in use | 1.19 to 1.46 s | **1.20 to 1.22 s** | ≤ 2 s, met |
| Every project in use | 0.58 s | 0.57 s | |

## Final candidate of 1.6.0 (`30d2f11`)

Same method, three runs after each other (window visible in all), memory pressure 1. Not a signed build.

| | Three runs | Target |
|---|---|---|
| Open: app CPU | 0.97 / 1.00 / 1.00 % (+ 0.28 % `simctl`) | ≤ 1 %, **at** the limit |
| Open: app footprint | 126.6 / 126.3 / 127.5 MiB | ≤ 150 MiB, met |
| Closed: app CPU | 0.08 / 0.08 / 0.07 % | ≤ 0.5 %, met |
| Closed: app footprint | 68.4 / 67.9 / 68.3 MiB | ≤ 85 MiB, met |
| Service CPU | 0.37 / 0.22 / 0.37 / 0.22 / 0.37 / 0.21 % (open, closed, …) | ≤ 0.5 %, met |
| Service footprint | 6.0 / 6.0 / 5.8 / 5.9 / 5.9 / 6.0 MiB | ≤ 50 MiB, met |
| Discovery, 105,600 entries, no project in use | 1.58 / 1.32 / 1.35 s | ≤ 2 s, met |

`simctl` runs as a program of its own and is not in the 1 %; with it the open window costs about 1.3 %. These short runs do not replace long use: TD-4018 and TD-4020 stay open until V-4011 on the signed, installed build.

## Not measured

The signed build, hours of use, the app during a map or many simulators running, energy.
