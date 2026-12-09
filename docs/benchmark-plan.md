# Benchmark Plan & Performance Budget

Status: Phase 03 update (adds §9 storage measurements); Phase 02 revision (adds §7 methodology refinement and §8 live benchmark approval package; earlier content from Phase 00-A, review findings R-001, R-002, R-008, R-011, R-012). **No live benchmark has been executed.** Scripts are hardened and fixture-tested only. No number in this document is a measured result unless labelled [V].

## 1. Performance budget (targets for the tool itself; hypotheses)

| Metric | Target | Hard ceiling | How measured |
|---|---|---|---|
| Idle daemon `phys_footprint` | ≤ 15 MB | 30 MB | after 10 min idle |
| Idle app (menu bar only) | ≤ 40 MB | 80 MB | same |
| Dashboard open | ≤ 120 MB | 200 MB | same |
| Idle daemon CPU | ≤ 0.1 % of one core | 0.5 % | CPU time delta over 10 min |
| Active polling (1 s, 2 booted sims) | ≤ 0.5 % of one core | 1 % | same |
| One host sample incl. process walk (~800 pids) | ≤ 10 ms | 30 ms | signpost |
| Simulator discovery (cached / cold `simctl list -j`) | ≤ 5 ms / ≤ 500 ms | 20 ms / 1.5 s | wall clock |
| Lease acquire (REUSE, no boot) | ≤ 50 ms | 200 ms | CLI round trip |
| Policy evaluation | ≤ 1 ms | 5 ms | unit benchmark |
| MCP non-blocking tool response | ≤ 100 ms | 300 ms | stdio round trip |
| DerivedData scan (100k files) | ≤ 15 s at `.utility` QoS | 60 s | wall clock + CPU |

## 2. Measurement modes (approval boundaries)

Both modes need separate approval. Phase 00-A does **not** reboot the Mac, close applications, install SimSlim, boot devices or run destructive operations.

| | A. Controlled baseline | B. Real-world workload |
|---|---|---|
| Purpose | Reproducible, publishable numbers | Validate value on Onemsoft's actual working conditions |
| Power | AC power, Low Power Mode off | As used |
| Desktop apps | Minimal agreed set; recorded | Normal Onemsoft environment; recorded (top consumers list) |
| Memory pressure | Stable **normal** for ≥ 120 s before start (preflight enforced) | Recorded; safety limits still enforced (abort on critical/unknown) |
| Other workloads | No unrelated builds, no unrelated booted simulators (preflight enforced) | Recorded AI coding sessions (count, tools), no changes to existing projects |
| Workload app | **Neutral open sample application** (to be selected, Q-011) | Neutral app first; Chessaro, HayırMatik or other Onemsoft projects only with explicit approval, read-only use of their sources, separate DerivedData identity |
| Devices | Freshly created disposable devices only | Same |

## 3. Standard protocol

- Environment record: `env_snapshot.sh` (bounded commands; no serials/UUIDs).
- Sampling: `sample_host.sh` at 1 s nominal; each row has wall-clock UTC, **monotonic** time, **actual interval**, status (`ok`/`partial`) and the list of failed sub-measurements.
- Per-simulator: `sim_footprint.sh` every 5 s with attribution status and confidence; footprint `NA` unless matched.
- Warm-up: 60 s after `bootstatus` succeeds, then measurement window (default 300 s).
- Repeats: ≥ 5 runs per scenario, ABAB ordering; record run order.
- Outputs: raw CSV, env record, device record (UDID, boot-to-ready time), summary (`summarize.py`): median, p90, peak, sample count, missing count, interval quality.
- Missing values are never replaced by 0; rows with failed measurements are counted and reported.

### Recorded metrics and units

| Metric | Source | Unit |
|---|---|---|
| Memory pressure level | `kern.memorystatus_vm_pressure_level` | normal/warn/critical/unknown |
| Swap used / total | `vm.swapusage` | MiB |
| Swap-in / swap-out rate | `vm_stat` cumulative counters ÷ monotonic Δt | pages/s (× page size for bytes/s) |
| Page-in / page-out rate | same | pages/s |
| Free / active / inactive / speculative / wired / purgeable / compressor pages | `vm_stat` | pages (16 KiB on host [V]) |
| Host CPU user / sys / idle | `iostat` second report | % |
| Disk throughput / transfers | `iostat` (first disk; disk count recorded) | MB/s, tps |
| Load average (1 min) | `vm.loadavg` | — |
| Simulator footprint | `top -stats pid,mem` over attributed tree | MiB (phys_footprint) |
| Attribution confidence | `sim_footprint.sh` | high / partial / none |
| Boot-to-ready | monotonic Δ around boot + bootstatus | s |

Known measurement gaps (planned for the Swift sampler, Phase 02): per-process CPU time and disk I/O via `proc_pid_rusage`, per-core and P/E cluster CPU, thermal state.
Phase 02 update: the Swift sampler (`srm resources watch --json`, `srm host top --json`, `srm devices resources --json`) now provides every metric above natively (no `vm_stat`/`iostat`/`top` parsing) with explicit validity/confidence; see `resource-measurement-methodology.md`. Per-core/P-E CPU and thermal state remain gaps. The shell scripts stay as an independent cross-check.

## 4. Scenarios

| ID | Scenario | Mode | Mutates? |
|---|---|---|---|
| B0 | Host baseline, no simulators; storage inventory (`storage_sizes.sh`, allocated size) | A and B | No (heavy read I/O) |
| B1 | One iPhone simulator, freshly created disposable device, stock | A | Yes |
| B2 | One iPad simulator, same | A | Yes |
| B3 | Two concurrent simulators (iPhone + iPad) | A | Yes |
| B4 | Stock vs SimSlim slim on the same disposable device type | A | Yes + SimSlim install |
| B5 | Two concurrent `xcodebuild build` of the neutral app, separate DerivedData identities | A | Yes (build products only) |
| B6 | Controlled (queue, 1 slot) vs unmanaged scheduling of B5 + one simulator | A and B | Yes |
| B7 | Reuse warm device vs create+boot ×10 | A | Yes |
| B8 | Storage before/after an approved permanent deletion | A | Yes, destructive |

## 5. Script safeguards (implemented in Phase 00-A)

| Safeguard | Where |
|---|---|
| `--i-approve` required; `--dry-run` runs every preflight without mutation | `scenario_single_sim.sh` |
| Validated numeric parameters with ranges; strict uppercase UDID; label/device-type/runtime patterns | `lib/common.sh`, scenario |
| Preflight: runtime installed, device type known, **no other booted devices**, free disk ≥ limit, **5 consecutive normal pressure reads** (unknown = refuse) | scenario |
| Fresh device from explicit device type + runtime; cloning only from UDIDs listed in `approved-templates.txt` (empty by default) | scenario (R-012) |
| Ownership journal: `intent` before create, `created` with exact UDID after; ownership verified (UDID + name + type + runtime) before shutdown/delete; name prefix alone never trusted | `lib/journal.sh` |
| Bounded create (120 s), boot (180 s), bootstatus (420 s), shutdown (90 s), delete (120 s), every `simctl list` (30 s) | scenario |
| Continuous watchdog: abort on critical pressure or 3 consecutive unknown reads | scenario |
| INT/TERM/HUP/EXIT traps; long waits run as background jobs so traps fire immediately; idempotent cleanup | scenario |
| Cleanup deletes only after shutdown is confirmed; failures journaled as `cleanup_failed` | scenario |
| Recovery of interrupted runs (dry-run by default) | `recover_benchmarks.sh` |
| Storage scan refuses unknown/unsafe pressure, re-checks before every category and during `du`, no override flag | `storage_sizes.sh` (R-002) |
| Test hooks (fake binaries) honoured only with `SRM_BENCH_TEST_MODE=1` | `lib/common.sh` |

Fixture tests: `benchmarks/tests/run_tests.sh` (73 checks since Phase 01, fake `xcrun`, `sysctl`, `vm_stat`, `iostat`, `ps`, `top`, `du`; no real simulator calls). Synthetic parser fixtures plus sanitized recorded host fixtures from spike S-07 (`benchmarks/tests/fixtures/recorded/`, see `PROVENANCE.md`).

Recovery (R-001 edge case, D-029): `recover_benchmarks.sh` never adopts a device from an `intent` row plus a name match, even when the name is unique. Such devices are reported `UNCERTAIN`, journaled as `uncertain` with `--i-approve` (not an ownership record) and are never shut down or deleted; resolving them requires a future explicit per-UDID recovery authorization.

## 6. Limitations to document with results

`top` MEM is a point-in-time footprint; RSS is not used. The pressure level is coarse. APFS snapshots skew disk deltas. Laptop thermal throttling. Background apps vary between runs (mode B by design). The `launchd_sim` ↔ UDID mapping is a hypothesis until spike S-01.

## 7. Methodology refinement (Phase 02): separating SimSlim benefit from our own overhead

Three quantities must never be mixed in one number:

| Quantity | Definition | How measured |
|---|---|---|
| **Provider benefit** | Δ simulator footprint (and Δ process count, Δ boot-to-ready) between stock and slimmed state of the **same disposable device type/runtime**, both measured by the same instrument | `srm devices resources --json` device footprint, cross-checked with `simslim measure --json` (once device reads are validated); ABAB order, ≥ 5 runs each |
| **Our overhead** | Footprint/CPU of `srm` itself while sampling | `/usr/bin/time -l` on release builds (max RSS, user/sys time); per-tick `collectionSeconds`; later `srm` own group in `host top` |
| **Host effect** | Δ host pressure level distribution, swap-in/out rates, compressor occupancy during the window | `srm resources watch --json` at 2 s, same window as the benefit measurement |

Rules:

1. The sampler runs in **both** arms (stock and slim) with identical settings, so its overhead cancels in the provider-benefit delta; it is reported separately, never subtracted.
2. Provider benefit is reported per device and per category set (`--except` profile), with the runtime version and upstream SimSlim version.
3. Host effect is reported as distributions (median/p90 of swap-out B/s, share of samples per pressure level), not single values; intervals with `discontinuity`/`insufficient_data` are counted and excluded, never zero-filled.
4. Footprint of shared CoreSimulator services and Simulator.app is reported next to device totals (it does not shrink with slimming and must not be attributed to a device).
5. Results under `warning` pressure are labelled as such; publishable (mode A) numbers require stable `normal` pressure (Q-023).

## 8. Live benchmark approval package (prepared, NOT authorized)

Requested decision (Product Owner): authorize scenario **B4-lite** (stock vs SimSlim on one disposable device) and, separately, the compatibility verification in `compatibility-profiles.md` §4.

| Item | Proposal |
|---|---|
| Prerequisites | Q-005 approved and SimSlim 0.16.x installed; host pressure `normal` for ≥ 120 s (currently WARN all day, so likely an evening window or after closing apps the PO chooses — we never close apps ourselves) |
| Device | One **new** disposable device created by the benchmark tooling (`simctl create`, name prefix `srm-bench-`, journaled UDID; D-021/D-029). No existing user device is cloned, slimmed, shut down or deleted |
| Runtime | Newest installed iOS runtime (≥ 18.5 so slimming persists) |
| Steps | (1) create → boot → 60 s warm-up → 300 s measure (stock); (2) `simslim on <UDID>` (reboots the device) → 60 s warm-up → 300 s measure (slim); (3) `simslim off <UDID>`; repeat ABAB ×5; (4) shutdown + delete only the journaled disposable device |
| Measurements | §7 quantities; `simslim doctor --requires …` before/after; boot-to-ready; process count |
| Stop rules | Abort and shut down only our device on: pressure `critical` or `unknown`, swap-out > 50 MB/s for 30 s, disk free < 20 GB, any user-reported disruption |
| Expected changes | One device created then deleted (~1–3 GB transient disk); simulator launchd overrides inside that device only; no host configuration change |
| Duration | ~1 h 15 min for 5 ABAB pairs |
| Outputs | Raw NDJSON/CSV under the git-ignored `benchmarks/results/`, summary in a Phase 03 report; no device identifiers in public artifacts |
| Explicitly excluded | `simslim watch`, slimming any device not created by the benchmark, Onemsoft project builds (neutral sample app only, D-023) |

## 9. Storage measurement (Phase 03)

| Measurement | Status |
|---|---|
| Fixture scan throughput, debug and release, private size on/off | Done [V] — `StoragePerformanceTests` (opt-in, `SRM_STORAGE_PERF=1`); results in phase-03-report §17 |
| Lightweight CLI cost on the real host | Done [V] — phase-03-report §17 |
| Detailed scan of real developer storage (duration, entries/s, max RSS, completeness) | **Not run** — needs normal pressure and a PO-authorized window (Q-026). Proposal: `srm storage scan --max-duration 120 --max-entries 2000000 --json` once, release build, `/usr/bin/time -l`, abort on pressure change (built in) |
| Estimate vs observed free-space delta (±10 %) | Requires execution; deferred until Q-016 and an executor exist |
