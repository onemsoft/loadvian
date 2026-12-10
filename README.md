# Loadvian

**Build smarter. Run lighter.** The resource manager for AI-powered development, by Onemsoft Labs.

> Brand: **Loadvian** was provisionally selected on 2026-12-10 (D-111; not yet legally cleared, Q-038). Formerly the working title *Simulator Resource Manager* (`srm`, `srmd`); renamed in M5-A (D-115). Upgrading from the old name: see [docs/agent-integration.md](docs/agent-integration.md#upgrading-from-srm).

> Status: **M4 completed, Beta accepted** (D-109). **M5-A** brand planning approved; controlled rename implemented (D-115), awaiting acceptance. Read-only resource, simulator and storage intelligence, a coordination daemon `loadviand` with exclusive leases and workload admission (production activation off by default), a SwiftUI app with menu bar extra, and a local MCP server. No LaunchAgent, no cleanup execution. Private repository, not public.

## AI agents (MCP, M4-A)

```sh
swift build -j 2 --product loadvian
.build/debug/loadvian mcp --print-config claude-code   # example config; never edits client files
```

`loadvian mcp` is a local stdio MCP server (no network, no telemetry) with read-only resource, simulator, storage, policy and queue tools; coordination tools are test-namespace only in M4-A. Details: [docs/mcp.md](docs/mcp.md), [docs/agent-integration.md](docs/agent-integration.md).

## Native app (Alpha, Phase 06)

```sh
scripts/build-app.sh                         # builds build/Loadvian.app (bundles loadviand)
open "build/Loadvian.app"
```

The daemon starts only when you press **Start Daemon**; quitting stops only a daemon the app started. Demo mode (Settings) uses a separate synthetic test namespace. Details: [docs/app.md](docs/app.md).

## Developer harness (Phase 01)

Requires Apple silicon, macOS 26+ (tested only on macOS 27.2.1 + Xcode 27.2 + Swift 6.4.2) and a full Xcode for `simctl`.

```sh
swift build -j 2                     # limited parallelism on the 16 GB reference host
swift test  -j 2 --parallel --num-workers 2
.build/debug/loadvian --help
.build/debug/loadvian status [--json]
.build/debug/loadvian devices list [--json]
.build/debug/loadvian runtimes list [--json]
.build/debug/loadvian resources snapshot [--json]
.build/debug/loadvian storage summary [--json]   # Phase 03, lightweight under WARN
.build/debug/loadvian storage plan --json        # dry run; executable is always false

# Phase 04: foreground daemon (no LaunchAgent). Default namespace observes only.
.build/debug/loadviand run                       # Ctrl-C stops it gracefully
.build/debug/loadvian daemon status [--json]
.build/debug/loadvian pool list | sessions list | leases list [--json]
# Lease mutations only against a test-namespace daemon with synthetic fixtures:
.build/debug/loadviand run --test-namespace --fixture pool.json --state-dir /tmp/x/state --runtime-dir /tmp/x/run
.build/debug/loadvian leases acquire --pool p --project demo --socket /tmp/x/run/loadviand.sock --json
```

`loadvian`/`loadviand` are temporary names (Q-001) and a development harness: nothing is installed globally, `loadviand` runs only in the foreground, and nothing boots, creates, erases, deletes or shuts down simulators. Lease mutations are refused by a default-namespace daemon (`not_test_namespace`). JSON contract and exit codes: [docs/cli.md](docs/cli.md).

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
| [docs/simulator-leasing.md](docs/simulator-leasing.md) | Pools, leases, state machines, invariants (§9 Phase 04) |
| [docs/daemon-architecture.md](docs/daemon-architecture.md) · [docs/ipc-protocol.md](docs/ipc-protocol.md) · [docs/state-store.md](docs/state-store.md) · [docs/recovery-model.md](docs/recovery-model.md) | Phase 04 daemon, IPC v1, SQLite store, recovery |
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
| [docs/mcp.md](docs/mcp.md) · [docs/agent-integration.md](docs/agent-integration.md) | MCP stdio server (`loadvian mcp`) and agent configuration (Claude Code, Codex, Cursor) |
| [docs/app.md](docs/app.md) · [docs/build-coordinator.md](docs/build-coordinator.md) | Native app (Alpha): build, launch, daemon and demo mode · Phase 05 coordinator |
| [benchmarks/README.md](benchmarks/README.md) | Benchmark scripts and fixture tests |

## License

MIT (proposed, pending approval).
