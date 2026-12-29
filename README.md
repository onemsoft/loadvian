<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/wordmark/png/loadvian-lockup-horizontal-dark.png">
    <img alt="Loadvian — Build smarter. Run lighter." src="assets/brand/wordmark/png/loadvian-lockup-horizontal-light.png" width="360">
  </picture>
</p>

<p align="center"><strong>Build smarter. Run lighter.</strong><br>Native macOS resource and simulator management for developers.<br>
A local-first app, CLI and MCP server for simulators, storage, safe cleanup and system resources, aware of the AI coding tools on your Mac.</p>

<p align="center">
  <a href="https://loadvian.com">loadvian.com</a> ·
  <a href="docs/installation.md">Install</a> ·
  <a href="docs/agent-integration.md">Agent integration</a> ·
  <a href="docs/benchmarks/README.md">Benchmarks</a> ·
  <a href="ROADMAP.md">Roadmap</a>
</p>

![Loadvian Overview on macOS, with sample data](docs/phases/m13-screenshots/overview-en-dark.jpg)

## Why Loadvian

Running Claude Code, Codex and Cursor side by side on one Mac is productive until every agent decides to build, test and boot a simulator at the same time. Each agent sees only its own task. None of them sees memory pressure, swap activity, the simulators other agents already booted, or the three `xcodebuild` runs already in flight. The result is contention: swap storms, stalled builds, duplicate simulators and a Mac that stops responding.

Loadvian gives the agents you connect to it a shared, local coordinator:

- **Resource intelligence.** Live memory pressure, physical footprint, swap occupancy and activity, CPU and disk, measured with public macOS interfaces. Unknown values stay unknown; they are never shown as zero.
- **Admission policy.** Before a build or test starts, an agent can ask `evaluate_workload` (a dry run) or `submit_workload`. Loadvian answers `allow`, `wait`, `defer`, `deny` or `request_user_approval`, with reason codes.
- **Simulator coordination.** Exclusive, fenced leases hand a simulator to exactly one agent at a time. Only devices you enroll are ever managed.
- **Resource-aware builds.** A real `xcodebuild` adapter runs authorized projects with a fixed argument list and managed DerivedData, inside the admission queue.
- **Storage insight.** Developer storage measured on demand (DerivedData, simulator devices and their installed apps, runtimes, caches) and a cleanup **plan**. You can delete the build output of one Xcode project at a time after you approve its preview. From 1.5.0 you can also empty the download cache of Composer or SwiftPM in the same way; the caches of npm, pip, uv, Yarn, pnpm and Homebrew are only measured. From 1.6.0 (both versions are not published) also the build output inside a SwiftPM or Xcode project, the contents of one simulator, or one runtime that no simulator uses. Nothing else is ever deleted, and nothing automatically.
- **Recommendations.** One advisor for the app, `loadvian recommendations` and the MCP tool `get_recommendations`: what slows the Mac down, what uses its space and what you can do now, each with its evidence and what is not known. Advice only.
- **AI Workspace.** A read-only, metadata-only view of what Claude Code, Codex and Cursor store on the Mac, with saved history and growth. Their data is never cleaned.
- **Simulator optimization (limited).** For a running **iOS 26.5 (23F73) iPhone** simulator, and from 1.6.0 **iOS 27.2 (24B8117) iPhone and iPad**, Loadvian can stop background services that testing does not need, until that simulator's next start, after you approve a preview. It writes no setting; a restart restores everything. Every other system version is refused.

**Coordination applies only to participating agents**: clients you configure to use Loadvian (through MCP or the CLI) and that ask before they act. Other AI agents, builds and processes on the Mac are not controlled; Loadvian only sees their effect on memory, CPU and disk.

## Safety model

Loadvian observes by default. **Active management is off by default** and every capability that changes something requires explicit authorization by you, in the app or in an interactive terminal:

| Capability | Default | How it is authorized |
|---|---|---|
| Observing host resources, simulators, storage summary | On | None needed (read-only) |
| Coordination (sessions, admission, leases) | Off | Activate production in the app or with `loadvian production activate` |
| Managing a simulator | Off | You enroll each device: `loadvian managed enroll <UDID> --pool <name>` |
| Running a build through Loadvian | Off | You authorize each project; agents can only *request* approval |
| Booting or shutting down a managed simulator | Off | Single-use approval you grant per request |
| Optimizing a running simulator (iOS 26.5 iPhone; from 1.6.0 also iOS 27.2 iPhone and iPad) | Off | You approve a preview per operation, in the app or with a typed code in the terminal; an agent can never start one |
| Deleting the build output of one Xcode project (Xcode 27.3 (27C47) only) | Off | You approve a list of exactly what is deleted. In the app one approval covers every item you selected, each named in the window; in the terminal each item needs its own typed code. An agent can never start one |
| Emptying the download cache of Composer or SwiftPM (from 1.5.0, checked tool versions only) | Off | You approve a list of exactly what is deleted. In the app one approval covers every item you selected, each named in the window; in the terminal each item needs its own typed code. An agent can never start one |
| Deleting build output inside a project (from 1.6.0): SwiftPM `.build/out`, Xcode `DerivedData/Build`; Next.js output is only shown | Off | You approve exactly one folder, in the app or with a typed code in the terminal. An agent can never start one |
| Erasing one simulator that is shut down (from 1.6.0) | Off | You approve exactly this simulator. Never one that is enrolled or leased. An agent can never start one |
| Shutting down one idle simulator that is not managed (from 1.6.0) | Off | You approve exactly this running simulator. Its apps and data stay; what an open app has not saved is lost. An agent can never start one |
| Removing one simulator runtime that nothing uses (from 1.6.0) | Off | You approve exactly this runtime. Never one that Loadvian needs. An agent can never start one |
| Deleting anything else, creating or deleting simulators, killing other processes | Not available | — |

No root, no privileged helper, no network listener, no telemetry, no account. Agents can never approve their own requests. Details: [docs/security-model.md](docs/security-model.md), [docs/production-activation.md](docs/production-activation.md).

## Install

Requirements: a Mac with **Apple silicon**, **macOS 26 or later** (tested on macOS 27.3.1 with Xcode 27.3), and Xcode for simulator features.

1. Download `Loadvian-1.4.0.dmg` from [GitHub Releases](https://github.com/onemsoft/loadvian/releases) and verify its checksum (see [installation](docs/installation.md#verify-the-download)).
2. Open the DMG and drag **Loadvian** to Applications. The app is signed with Developer ID and notarized by Apple.
3. Open Loadvian. The CLI ships inside the app at `/Applications/Loadvian.app/Contents/Helpers/loadvian`.

With Homebrew:

```sh
brew tap onemsoft/tap
brew trust onemsoft/tap
brew install --cask onemsoft/tap/loadvian
```

Building from source: [docs/installation.md](docs/installation.md#build-from-source).

## Use it

### CLI

```sh
LOADVIAN=/Applications/Loadvian.app/Contents/Helpers/loadvian
$LOADVIAN status                    # host condition at a glance
$LOADVIAN resources snapshot --json # memory, pressure, swap, CPU, disk
$LOADVIAN devices list              # simulators (read-only)
$LOADVIAN storage summary           # developer storage overview
$LOADVIAN policy evaluate --category build --project MyApp   # dry-run admission
```

Every command supports `--json` with a stable envelope and exit codes: [docs/cli.md](docs/cli.md).

### MCP server for AI agents

`loadvian mcp` is a local stdio MCP server. It has no network listener and needs no tokens.

```sh
# Claude Code
claude mcp add --transport stdio --scope local loadvian -- /Applications/Loadvian.app/Contents/Helpers/loadvian mcp

# Print ready-made snippets for other clients (never edits their files)
/Applications/Loadvian.app/Contents/Helpers/loadvian mcp --print-config codex
/Applications/Loadvian.app/Contents/Helpers/loadvian mcp --print-config cursor
```

Read-only tools are always available (`get_host_status`, `list_simulators`, `evaluate_workload`, …). Coordination tools appear only with `--enable-coordination` and work only after you activate production. Full reference: [docs/mcp.md](docs/mcp.md) · [docs/agent-integration.md](docs/agent-integration.md).

**What an agent receives.** Loadvian itself sends nothing over the network. A tool result, however, is handed to the MCP client you configured, and that client normally sends it to its model provider. Results can contain simulator names and identifiers, the project names and build identities given to Loadvian, names and versions of installed developer and AI tools, sizes of storage categories, and memory, CPU and disk figures. They never contain file contents, AI conversations, credentials, process arguments or full paths. Details: [docs/mcp.md](docs/mcp.md#5-what-a-tool-result-contains).

### Client compatibility

| Client | Status |
|---|---|
| Claude Code | **Verified** (2.1.355): tools found and called from an agent session |
| Codex | **Partially verified** (0.180.0-alpha.5): tools found and called by the client; no agent session tested |
| Cursor | **Not verified** (3.36.4): an earlier version read the configuration; no tool call confirmed |

MCP protocol support (tested by the server's own test suite against the specification) is not the same as real-client validation. Any MCP client that launches stdio servers should work; only the clients marked verified have been checked end to end.

## The app

| Recommendations | Simulators | Storage |
|---|---|---|
| ![Recommendations](docs/phases/m13-screenshots/recommendations-en-dark.jpg) | ![Simulators](docs/phases/m13-screenshots/simulators-en-dark.jpg) | ![Storage](docs/phases/m13-screenshots/storage-en-dark.jpg) |

The screenshots show sample data, not a real Mac.

A menu bar extra shows the Mac's condition at a glance. Optional local notifications, optional open-at-login and optional background-service startup are all off by default. English and Turkish.

## Measured overhead

On the reference Mac (MacBook Pro, Apple M4, 16 GB, macOS 27.2.1, single 60-second windows under WARN memory pressure): the background service used **5.4 MiB** physical footprint and **0.87 %** of one core; with the app window open, app and service together used about **123 MiB**. These are single-run measurements on one machine, not a claim about other Macs and not a claim of RAM, energy or build-time savings. Method and limits: [docs/benchmarks/README.md](docs/benchmarks/README.md).

## Known limitations

The current version is [1.4.0](https://github.com/onemsoft/loadvian/releases/tag/v1.4.0). This source is the candidate of 1.6.0. 1.5.0 and 1.6.0 are not published. Versions 1.1.0 and 1.2.0 were never published.

- Apple silicon and macOS 26+ only; tested on one reference configuration.
- Coordination covers only participating agents configured to use Loadvian; other agents and processes are observed, not controlled.
- Policy thresholds are starting values from the reference Mac, not universally calibrated.
- Cleanup covers only the build output of Xcode projects built with Xcode 27.3 (27C47) from 1.5.0 the caches of Composer and SwiftPM, and from 1.6.0 build output inside projects, one simulator or one runtime at a time. What was deleted cannot be restored; the next build takes longer, packages and runtimes are downloaded again, and the data of an erased simulator is gone.
- Sizes of folders are upper bounds. The free space of the disk can grow by less than what was deleted. The size Xcode reports for a simulator or a runtime is no bound at all: the gain can be much less, or more.
- MCP clients: see the table above. 1.0.0 was released with Claude Code verified, Cursor partially verified and Codex not verified.
- Simulator optimization works on iOS 26.5 (23F73) iPhone and, from 1.6.0, iOS 27.2 (24B8117) iPhone and iPad simulators. Everything else is refused as not verified.
- Energy impact and wake-ups were not measured (they require root tools).
- Real devices are observed, never managed. No Android support.

## Contributing and support

Contributions are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md). Release history: [CHANGELOG.md](CHANGELOG.md).

Engineering documentation lives in [`docs/`](docs/): architecture, daemon and IPC protocol, leasing model, policy engine, storage methodology and decision log. Phase reports in `docs/phases/` are the project's development record (in Turkish).

## License

[MIT](LICENSE). Copyright (c) 2026 Onur Ömer Kırıcı.

Loadvian is published by **Onemsoft Labs**. Created by Onur Ömer Kırıcı. "Loadvian" and the Layered Core symbol identify this project; the MIT license covers the code, not the brand. Brand assets use the Inter typeface under the [SIL Open Font License 1.1](assets/brand/fonts/inter/OFL.txt).

Contact: info@onemsoft.com
