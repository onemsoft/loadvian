# Resource Intelligence (Phase 02)

Status: implemented in Phase 02 as read-only, in-process measurement. No daemon, no LaunchAgent, no state store, no admission, no control of other processes.

## 1. Module map

| Module | Responsibility | Depends on |
|---|---|---|
| `SRMCore` | Metric contract (`Measured`, validity, confidence), clocks (monotonic + uptime), `RingBuffer`, models (`HostSample`, `HostRates`, `CPUTicks`, `LoadAverages`, `DiskIOCounters`) | — |
| `ResourceKit` | Host probes (sysctl, Mach, IOKit), `HostCollector` (snapshot + sample), pure `RateCalculator`, `SamplingSession` | SRMCore |
| `HostIntelKit` | Process probe (libproc), `Attributor` (pure rules), `AttributionScanner` (aggregation, CPU deltas), simulator device attribution | SRMCore |
| `ProviderKit` | `OptimizationProvider` abstraction, read-only `SimSlimProvider`, compatibility profiles | SRMCore |
| `SimulatorKit` | Simulator inventory (Phase 01, unchanged contracts) | SRMCore |
| `SRMCLI` / `loadvian` | Developer harness commands | all |

Module contracts from Phase 01 are preserved: `HostProbe` gained Phase 02 requirements with default implementations (unsupported, never zero), `CLIDependencies` keeps its Phase 01 initializer, `ResourceSnapshot` gained an optional `loadAverages` field.

## 2. Native metric collection matrix

| Metric | Collected | Validity handling | Confidence |
|---|---|---|---|
| Physical memory | ✔ | non-positive → invalid | high |
| Wired / active / inactive / speculative / free / purgeable / compressor pages | ✔ | probe failure → validity from errno | raw counters |
| Swap occupancy (total/used/available/encrypted) | ✔ | — | informational |
| Swap-in / swap-out rate | ✔ derived | §3 of methodology | high (medium for long intervals) |
| Page-in / page-out rate | ✔ derived | same | same |
| Compressions / decompressions rate | ✔ derived | same | same |
| Memory pressure level | ✔ | unknown level → `unknown` | high |
| CPU user / system / idle % | ✔ derived from ticks | 32-bit wrap aware | high |
| Load averages 1/5/15 | ✔ | non-finite → unavailable | high |
| CPU configuration (logical, P/E cores) | ✔ | — | high |
| Volume capacity (total/available/important) | ✔ | — | high |
| Disk read/write B/s | ✔ derived | driver set change → discontinuity | **medium** (double counting possible) |
| Boot time | ✔ | — | used for discontinuity detection |

Not collected (by design): GPU, energy, thermal, network throughput, per-volume I/O, recursive directory sizes.

## 3. CLI surface

| Command | What it measures | Bounded by |
|---|---|---|
| `loadvian resources snapshot` | One host snapshot (Phase 01 + load averages) | single shot |
| `loadvian resources watch` | Host samples + derived rates; optional `--attribution` | `--count` (default 10) or `--duration`; Ctrl-C |
| `loadvian host top` | Exclusive application groups (footprint, RSS, CPU, confidence) + separate host summary | two scans `--interval` apart (default 1 s) |
| `loadvian devices resources` | Booted simulators' footprint/CPU, shared CoreSimulator services, Simulator.app | two scans |
| `loadvian providers list` | Optional providers and availability | single shot |
| `loadvian providers simslim status` | SimSlim detection, version gate, capabilities, compatibility profiles | 10 s timeout per command |

## 4. Adaptive sampling (`SamplingSession`)

- Single loop task per session: collections **never overlap**. Fixed-rate schedule; if a collection overruns its slot, the missed slots are skipped and reported as a `ticksSkipped` event (no catch-up burst).
- Host interval default 5 s (0.5–3600 s), attribution default every 10 s. Under `warning` pressure the attribution interval doubles, under `critical`/`unknown` it quadruples (`attributionDeferred` event). Host sampling itself is never stretched: it is cheap and most valuable under pressure.
- Bounded history (`RingBuffer`, default 120 samples, oldest dropped and counted).
- Bounded output: `AsyncStream` with `bufferingNewest(8)`; ticks a slow consumer could not take are dropped and reported (`ticksDropped`).
- Pressure transitions between consecutive samples are reported as `pressureChanged` events. `DispatchSource` memory-pressure events are not used as a trigger in Phase 02 (D-027: no initial event; the sysctl read on every sample is authoritative).
- Cancellation: consumer stop or task cancellation ends the loop at the next sleep; an unbounded session is refused (both bounds nil → no ticks).
- Injectable clock and sleeper make every timing rule testable without real time.

## 5. What this phase does not do

No admission decisions, no thresholds enforced, no leasing, no build scheduling, no persistence, no daemon, no IPC, no MCP, no UI. Thresholds remain hypotheses (Q-019).
