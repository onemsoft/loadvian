# Changelog

All notable changes to Loadvian are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [1.0.0] — 2026-12-10

First public release.

### Added

- Native macOS app (SwiftUI) with Overview, Resources, Simulators, Storage, Active Management, Workloads, Queue, Policies, Sessions, Integrations and Settings; English and Turkish.
- Menu bar extra with normal, warning, critical and unavailable states.
- Optional local notifications, optional open at login and optional background-service startup (all off by default).
- Background service `loadviand`: per-user coordinator over a local Unix socket with SQLite (WAL) state, sessions, exclusive fenced simulator leases, workload admission and a FIFO queue.
- Resource policy engine: admission decisions `allow`, `reuse`, `wait`, `defer`, `deny`, `request_user_approval` based on memory pressure, swap activity, CPU, disk and build slots.
- Active management, off by default: user-enrolled simulators, user-authorized projects, single-use approvals for boot and shutdown, and a real `xcodebuild` adapter with fixed arguments and managed DerivedData.
- `loadvian` CLI with `--json` output for status, resources, devices, runtimes, storage, policy, workloads, queue, leases, approvals and production.
- `loadvian mcp`: local stdio MCP server with 13 read-only tools and 7 coordination tools; no network listener, no telemetry.
- Read-only storage summary for developer data (DerivedData, simulators, runtimes, caches) with dry-run plans.
- Optional SimSlim provider detection (read-only).
- Signed (Developer ID) and notarized DMG distribution.

### Known limitations

- Apple silicon and macOS 26+ only; tested on macOS 27.2.1 with Xcode 27.2.
- Claude Code verified as a real MCP client; Cursor partially verified; Codex not yet verified.
- No cleanup execution. Coordination applies only to participating agents configured to use Loadvian.
- Overhead measured on one Mac in single runs; energy impact not measured.

[1.0.0]: https://github.com/onemsoft/loadvian/releases/tag/v1.0.0
