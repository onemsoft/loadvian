# M5-C Resource Overhead Measurements

Status: **verified measurements** on the reference Mac, 2026-12-10, single run per state. They describe this machine under these conditions only; they are not averages, not a calibration, and not a claim about other hardware. No RAM, SSD lifespan or build speed improvements are claimed from them.

## Method

- Sampler: `benchmarks/scripts/loadvian-rusage.swift` (compiled with `swiftc -O`). It reads `proc_pid_rusage(RUSAGE_INFO_V4)` at the start and end of a window. Read-only: it never signals or attaches to the observed processes.
- Memory: `ri_phys_footprint` (what Activity Monitor shows as Memory) at the end of the window; RSS is shown for comparison only and is never summed.
- CPU: (user + system time delta) / wall time, in percent of **one core**, averaged over the window. Reaped child processes (for example `simctl` runs) are reported separately.
- Disk writes: `ri_diskio_byteswritten`, OS-reported logical bytes. These are not physical SSD (NAND) writes.
- Windows: 60 s each, after a settle period (service 20 s, app 15 s). One run per state; no repetition, so no variance is reported.
- Build: `scripts/build-app.sh release` (SwiftPM release configuration, ad-hoc signed local build). Service started from the bundle (`Loadvian.app/Contents/Helpers/loadviand run`), app opened with `open`. Default namespace, active management disabled, no workloads, no leases.

## Environment

| Item | Value |
|---|---|
| Hardware | Mac16,1, Apple M4, 10 cores, 16 GiB |
| macOS | 27.2.1 (26B131) |
| Xcode | 27.2 (27B52) |
| Uptime at start | 8 h 58 min, load average 3.75 / 3.93 / 3.71 |
| Memory pressure | level 2 (WARN) throughout |
| Swap | 3045 MiB used of 4096 MiB (occupancy, not activity) |
| Booted simulators | 0 |
| Other load | Browsers, editors and AI agent sessions were running (the user's normal workload; not controlled) |
| App settings | Turkish UI, sampling interval 2 s, menu bar extra on |

## Results

| State | Process | Footprint | RSS | CPU (avg, % of one core) | Logical writes in window |
|---|---|---|---|---|---|
| Service only, no app | loadviand | 5.4 MiB | 11.0 MiB | 0.87 % | 0 B |
| App window visible (Overview) | loadviand | 6.4 MiB | 13.2 MiB | 0.94 % | 0 B |
| | Loadvian app | 116.9 MiB | 109.5 MiB | 2.19 % | 0 B |
| Window closed, menu bar only (first window) | loadviand | 6.3 MiB | 13.2 MiB | 0.84 % | 0 B |
| | Loadvian app | 119.6 MiB | 112.0 MiB | 0.63 % | 0 B |
| Window closed, menu bar only (next window) | loadviand | 6.3 MiB | 12.4 MiB | 0.82 % (+0.17 % reaped children) | 0 B |
| | Loadvian app | 67.3 MiB | 80.4 MiB | 0.48 % (no children) | 0 B |

Combined (service + app), from the rows above:

- Window visible: about 123 MiB footprint and about 3.1 % of one core.
- Menu bar only: 74 to 126 MiB footprint and 1.3 to 1.5 % of one core.

The app released about 52 MiB some time after its window was closed. The second hidden window shows that state.

## Storage footprint

| Item | Size (`du`) |
|---|---|
| `Loadvian.app` (release, as measured) | 20 MiB (app executable 11 MiB, `loadviand` 7.0 MiB); 28 MiB after the CLI was bundled later in M5-C |
| State directory `~/Library/Application Support/Loadvian` | 180 KiB (SQLite 104 KiB, WAL 12 KiB, shared memory 32 KiB) |

The service had written 160 KiB in total since start, which was store initialisation. It wrote nothing during any measurement window.

## Sampling behaviour (from source, `RefreshCadence.make`)

- **Window visible:** host sample every *interval* seconds (1 to 10, default 2). Service poll every max(2, 2 × interval). Process attribution every max(5, 2.5 × interval).
- **Hidden or menu bar only:** host sample every max(15, 5 × interval) seconds, service poll at twice that, no process attribution.

## Interpretation and limits

- **Verified:** the service stays in single-digit MiB of footprint. With nothing to coordinate it uses under 1 % of one core.
- **Verified:** the app's footprint is dominated by SwiftUI and AppKit. Closing the window lowers its CPU use by about 3.5 to 4.5 times in these runs.
- **Open:** the service's idle CPU (about 0.8 to 0.9 %) comes mostly from its own periodic host sampling. Lowering it is a v1.x optimisation candidate (backlog), not a release blocker.
- **Not measured:**
  - wake-ups and energy impact (needs `powermetrics`, which requires root);
  - per-file I/O (`fs_usage` requires root);
  - results under normal memory pressure;
  - variance across repeated runs.
- **Caveat:** the system was at WARN pressure with heavy unrelated load. Numbers on an idle machine may differ in either direction.
