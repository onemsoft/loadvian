# Benchmarks

Prepared in Phase 00, hardened in Phase 00-A (review findings R-001, R-002, R-008, R-011, R-012).
**No live benchmark has been executed.** Methodology: `../docs/benchmark-plan.md`.

| Script | Mutates? | Purpose |
|---|---|---|
| `scripts/env_snapshot.sh` | No | Environment record (bounded commands, no identifiers) |
| `scripts/sample_host.sh` | No | Host sampler: pressure, swap, vm_stat counters, CPU, disk I/O, monotonic timestamps, actual interval, partial-row flags |
| `scripts/sim_footprint.sh` | No | Per-simulator footprint with attribution status/confidence; NA instead of 0 |
| `scripts/storage_sizes.sh` | No | Allocated-size inventory (`du -skx`); fail-safe on unknown/unsafe pressure; no override |
| `scripts/summarize.py` | No | Median/p90/peak, rates from monotonic deltas, missing counts |
| `scripts/scenario_single_sim.sh` | **Yes** | B1/B2 on a freshly created disposable device; `--i-approve` required; `--dry-run` available |
| `scripts/recover_benchmarks.sh` | Only with `--i-approve` | Cleans up interrupted runs using the ownership journal; deletes only exact `created` matches; intent-only devices are reported UNCERTAIN and never touched (D-029) |
| `tests/run_tests.sh` | No | Fixture tests with fake `xcrun`/`sysctl`/`vm_stat`/`iostat`/`ps`/`top`/`du` |

Ownership journal: `benchmarks/state/benchmark-journal.tsv` (git-ignored). Approved clone templates: `approved-templates.txt` (empty by default).
Results: `benchmarks/results/<label>/` (git-ignored).
