# Resource Measurement Methodology

Status: Phase 02. Applies to `ResourceKit`, `HostIntelKit` and every CLI command that prints a measurement.
Evidence labels: **V** = verified on the reference host or by tests, **D** = documented by Apple/upstream source, **A** = assumption.

## 1. The metric contract

Every value is a `Measured<T>` and is serialized with all of these fields:

| Field | Meaning |
|---|---|
| `value` | Present **only** when `validity == "valid"`. A missing value is never encoded as `0`. |
| `unit` | Explicit unit string (`bytes`, `B/s`, `pages/s`, `%`, `% of one core`, `ticks`, `level`, `s`, `us`, `ns`). |
| `source` | The kernel/OS interface the value came from (for example `host_statistics64(HOST_VM_INFO64)`), or `delta …` / `sum …` for derived values. |
| `derivation` | `raw` (read directly) or `derived` (computed). |
| `validity` | `valid`, `unavailable`, `permission_denied`, `unsupported`, `invalid_output`, `insufficient_data`, `discontinuity`, `stale`, `skipped`, or a newer value preserved verbatim. |
| `confidence` | For valid values: `high` (direct documented counter), `medium` (aggregated or assumption-dependent), `low` (lower bound, heuristic or known double counting). Absent = not assessed (Phase 01 fields). |
| `detail` | Sanitized reason for a missing value, or a caveat on a valid one. |
| timestamp | Carried by the enclosing sample (`collectedAt`: wall clock, `CLOCK_MONOTONIC_RAW`, `CLOCK_UPTIME_RAW`). |

The `Measured` initializer enforces the invariants: a non-valid validity drops the value; a valid validity without a value becomes `unavailable`; confidence is dropped on non-valid values. JSON schema version stays `1` because all Phase 02 fields are additive (D-028).

## 2. Time

- Intervals use **monotonic time only** (`CLOCK_MONOTONIC_RAW`). Wall clock is display-only.
- `CLOCK_UPTIME_RAW` (excludes sleep) is captured next to it. If `Δmonotonic − Δuptime > 1 s`, the host slept inside the interval and every rate for that interval is `discontinuity`.
- `kern.boottime` is sampled; a different boot time means the counters restarted → `discontinuity`.
- The sample timestamp is taken **after** the counters are read so the interval covers the reads.

## 3. Rates (`RateCalculator`, pure and deterministic)

| Situation | Result |
|---|---|
| First sample | all rates `insufficient_data` ("first sample") |
| `Δmonotonic ≤ 0` | `invalid_output` |
| `Δmonotonic < 0.5 s` | `insufficient_data` (too noisy) |
| `Δmonotonic > 60 s` | valid, confidence `medium` (averaging hides bursts) |
| Sleep/wake inside interval | `discontinuity` |
| Reboot between samples | `discontinuity` |
| 64-bit counter decreased | `discontinuity` for that counter only; others stay valid |
| 32-bit CPU tick counter wrapped | unwrapped modulo 2³² (tick counters are `natural_t`) |
| Input missing in current sample | current sample's validity (for example `permission_denied`) |
| Input missing in previous sample | `insufficient_data` |
| Page size changed | `discontinuity` |
| Disk driver set changed (disk image attached/detached) | `discontinuity` for disk rates |
| Large counters | deltas are exact `UInt64`; conversion to `Double` happens only after subtraction |
| A genuine zero delta | a **valid** `0` (distinguishable from missing) |

Derived rates: swap-in/out B/s (pages × page size), page-in/out B/s, compressions/decompressions pages/s, CPU user (incl. nice)/system/idle % of all logical CPUs, disk read/write B/s.

## 4. Staleness

`Measured.checkingFreshness(sampledAt:now:maxAgeSeconds:)` returns `stale` (value dropped, age in `detail`) when the sample is older than the consumer's bound or when the clocks disagree (sample from the "future"). Consumers decide their bound; the future admission logic will treat `stale` like `unknown` (unsafe).

## 5. Sources (reference host: macOS 27.2.1, Apple M4, 16 GB)

| Metric | Source | Unit | Notes |
|---|---|---|---|
| Physical memory | `sysctl hw.memsize` | bytes | V (Phase 01) |
| Pressure | `sysctl kern.memorystatus_vm_pressure_level` (1/2/4) | level | Anything else → `unknown` (unsafe). D-027 |
| Swap occupancy | `sysctl vm.swapusage` | bytes | Informational only |
| Wired/active/inactive/speculative/free/purgeable/compressor pages | `host_statistics64(HOST_VM_INFO64)` | pages (+ derived bytes) | Page size from `host_page_size` (16 KiB) |
| Swap-ins/outs, page-ins/outs, (de)compressions | same, cumulative since boot | pages | Only meaningful as deltas |
| CPU ticks | `host_statistics(HOST_CPU_LOAD_INFO)` | ticks | 32-bit counters, wrap-aware |
| Load averages | `getloadavg` | runnable threads | Not a utilization percentage |
| CPU configuration | `hw.logicalcpu`, `hw.perflevel0/1.physicalcpu` | cores | V (Phase 01) |
| Boot time | `sysctl kern.boottime` | µs since epoch | Reboot detection |
| Volume capacity | `URLResourceValues` volume keys | bytes | `availableForImportantUsage` includes purgeable space |
| Disk throughput | IOKit `IOBlockStorageDriver` → `Statistics` (`Bytes (Read)`, `Bytes (Write)`, operations) | bytes, ops | Summed over drivers; **medium** confidence: disk images and the physical disk can both count the same I/O. No filesystem traversal |
| Process footprint | `proc_pid_rusage(RUSAGE_INFO_V4).ri_phys_footprint` | bytes | Same user only; other users → `permission_denied` (V, S-03) |
| Process resident size | `ri_resident_size` | bytes | Shared pages counted per process: **non-additive**, labelled separately |
| Process virtual size | `proc_pidinfo(PROC_PIDTASKINFO).pti_virtual_size` | bytes | Reserved address space; never summed |
| Process CPU time | `ri_user_time + ri_system_time` × Mach timebase | ns | Converted with `mach_timebase_info` |
| Process identity | `proc_pidinfo(PROC_PIDTBSDINFO)`: pid, ppid, uid, `pbi_start_tvsec/usec` | — | PID + start time survives PID reuse |

Recursive scans, `du`, `top`, `ps`, `vm_stat` and other subprocesses are **not** used for host metrics.

## 6. Footprint vs RSS vs virtual

- **Footprint** (`phys_footprint`) is what macOS charges a process (Activity Monitor's "Memory"): dirty + compressed + IOKit-mapped pages it owns. It is the only additive per-process memory figure and the one used for group totals.
- **RSS** double counts shared pages (frameworks, shared cache). It is reported separately as `residentBytesNonAdditive`, never substituted for footprint.
- **Virtual size** is reserved address space (hundreds of GB on arm64). Reported per process only, never summed.
- When a member's footprint is unreadable, the group total is a **lower bound** (`confidence: low`, `footprintUnreadableCount > 0`, `+` in text output).

## 7. Host vs attributed measurements

Host measurements (pressure, swap, VM counters, CPU ticks, disk) and attributed measurements (application groups) are kept in separate JSON objects (`host` vs `attribution` in `host top`; `rates` vs `attribution` in `resources watch`). The sum of attributed footprints is **not** host memory use: kernel, wired memory, other users' processes and the compressor are not attributable to applications.

## 8. Sampling

See `resource-intelligence.md` §4. Overhead is measured as the sampler's own collection time per tick (`collectionSeconds`) and with `/usr/bin/time -l` on release builds (phase-02 report §8).
