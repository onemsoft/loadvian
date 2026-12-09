# Simulator Resource Manager (working title)

> Status: **Phase 03 — Storage Intelligence & Safe Cleanup** (**APPROVED WITH EXPLICIT LIMITATIONS** 2026-12-09 after corrections R-015…R-018; report: `docs/phases/phase-03-report.md`; Phase 04 Simulator Pool & Exclusive Leasing has GO). Phases 01 and 02 accepted 2026-12-09. Read-only Swift foundation, resource intelligence, read-only SimSlim provider, read-only storage intelligence with non-executable cleanup plans, and a developer CLI; no daemon, no mutations, no cleanup. Private repository, not public.

## Developer harness (Phase 01)

Requires Apple silicon, macOS 26+ (tested only on macOS 27.2.1 + Xcode 27.2 + Swift 6.4.2) and a full Xcode for `simctl`.

```sh
swift build -j 2                     # limited parallelism on the 16 GB reference host
swift test  -j 2 --parallel --num-workers 2
.build/debug/srm --help
.build/debug/srm status [--json]
.build/debug/srm devices list [--json]
.build/debug/srm runtimes list [--json]
.build/debug/srm resources snapshot [--json]
.build/debug/srm storage summary [--json]   # Phase 03, lightweight under WARN
.build/debug/srm storage plan --json        # dry run; executable is always false
```

`srm` is a temporary name (Q-001) and a development harness: it is not installed globally, every command is read-only, and it never boots, creates, erases, deletes or shuts down simulators. JSON contract and exit codes: [docs/cli.md](docs/cli.md).

A native, local-first macOS resource intelligence and orchestration tool for developers who run several AI coding agents (Claude Code, Codex, Cursor) and Apple Simulator workloads on one Mac. It aims to measure real memory/CPU/swap/disk usage, admit simulator and build work only when the Mac can afford it, hand out simulators under exclusive leases, and explain developer storage with safe, previewed cleanup. SimSlim is supported as an optional optimization provider.

## Principles

Local-first · no cloud · no telemetry · no root · no silent destructive actions · public Apple interfaces · minimal footprint.

## Documentation

| Document | Contents |
|---|---|
| [docs/product-vision.md](docs/product-vision.md) | Problem, vision, users, non-goals |
| [docs/competitive-analysis.md](docs/competitive-analysis.md) | 15 projects verified, feature matrix, gaps |
| [docs/host-environment.md](docs/host-environment.md) | Verified reference Mac environment |
| [docs/technical-feasibility.md](docs/technical-feasibility.md) | Measurement APIs, storage semantics, IPC, dependencies |
| [docs/architecture.md](docs/architecture.md) | Proposed modules, daemon, protocol |
| [docs/resource-policy.md](docs/resource-policy.md) | Admission controller, build coordination, DerivedData identity |
| [docs/simulator-leasing.md](docs/simulator-leasing.md) | Pools, leases, recovery |
| [docs/storage-safety.md](docs/storage-safety.md) | Cleanup safety rules |
| [docs/storage-intelligence.md](docs/storage-intelligence.md) · [docs/storage-measurement-methodology.md](docs/storage-measurement-methodology.md) · [docs/storage-attribution.md](docs/storage-attribution.md) · [docs/cleanup-planning.md](docs/cleanup-planning.md) | Phase 03 storage intelligence, measurement, attribution, dry-run plans |
| [docs/simslim-integration.md](docs/simslim-integration.md) | Provider adapter, compatibility matrix |
| [docs/security-model.md](docs/security-model.md) | Safety and threat model |
| [docs/benchmark-plan.md](docs/benchmark-plan.md) | Performance budget, benchmark methodology |
| [docs/roadmap.md](docs/roadmap.md) · [docs/product-backlog.md](docs/product-backlog.md) | Phases and stories |
| [docs/decision-log.md](docs/decision-log.md) · [docs/open-questions.md](docs/open-questions.md) | Decisions and open items |
| [docs/reviews/phase-00-artlim-review.md](docs/reviews/phase-00-artlim-review.md) | Phase 00 review findings R-001…R-014 and resolutions |
| [docs/phases/phase-00-report.md](docs/phases/phase-00-report.md) · [docs/phases/phase-00-a-report.md](docs/phases/phase-00-a-report.md) · [docs/phases/phase-01-report.md](docs/phases/phase-01-report.md) · [docs/phases/phase-02-report.md](docs/phases/phase-02-report.md) · [docs/phases/phase-03-report.md](docs/phases/phase-03-report.md) | Phase reports (Turkish) |
| [docs/spikes/phase-01-engineering-spikes.md](docs/spikes/phase-01-engineering-spikes.md) | Spikes S-01…S-08 evidence and results |
| [docs/cli.md](docs/cli.md) | Developer CLI: commands, JSON envelope, exit codes |
| [benchmarks/README.md](benchmarks/README.md) | Benchmark scripts and fixture tests |

## License

MIT (proposed, pending approval).
