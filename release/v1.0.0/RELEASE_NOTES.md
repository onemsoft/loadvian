# Loadvian 1.0.0

**Build smarter. Run lighter.** Loadvian is the resource manager for AI-powered development: a native macOS app, background service, CLI and local MCP server that help the AI coding agents you connect to it share one Mac's memory, CPU, simulators and build capacity.

## Highlights

- **Resource intelligence:** live memory pressure, footprint, swap occupancy and activity, CPU and disk in the app, the menu bar, the CLI and MCP.
- **Admission policy:** agents ask before they build or test, and get `allow`, `wait`, `defer`, `deny` or `request_user_approval` with reasons.
- **Simulator coordination:** exclusive, fenced leases for simulators you enroll.
- **Resource-aware builds:** a real `xcodebuild` adapter for projects you authorize.
- **Local MCP server:** `loadvian mcp` with 13 read-only and 7 coordination tools. No network listener, no tokens, no telemetry.
- **Safe by default:** active management is off; every action that changes something requires your explicit authorization. No root, no file deletion, no simulator erase or creation.
- English and Turkish.

## Install

1. Download `Loadvian-1.0.0.dmg` and `Loadvian-1.0.0.dmg.sha256` below.
2. Verify: `shasum -a 256 -c Loadvian-1.0.0.dmg.sha256` → `Loadvian-1.0.0.dmg: OK`
3. Open the DMG, drag Loadvian to Applications, open it.

SHA-256: `d8fbf6fac9505e00757a8d04b56541ad34d65a770b4cce3468fb5ccdc64cda31` · Size: 10,428,677 bytes · Signed with Developer ID, notarized and stapled.

Requirements: Apple silicon, macOS 26 or later (tested on macOS 27.2.1 with Xcode 27.2). Full guide: [docs/installation.md](https://github.com/onemsoft/loadvian/blob/v1.0.0/docs/installation.md). Agent setup: [docs/agent-integration.md](https://github.com/onemsoft/loadvian/blob/v1.0.0/docs/agent-integration.md).

## Agent compatibility

| Client | Status |
|---|---|
| Claude Code | Verified with a real client (tool discovery and read-only tool calls) |
| Cursor | Partially verified (configuration read and server registered; tool calls not yet confirmed) |
| Codex | Not yet verified |

## Measured overhead

Reference Mac (Apple M4, 16 GB, macOS 27.2.1), single 60 s windows under WARN pressure: service 5.4 MiB footprint and 0.87 % of one core; app and service with the window open about 123 MiB. Not a claim about other Macs or about savings. [Details](https://github.com/onemsoft/loadvian/blob/v1.0.0/docs/benchmarks/README.md).

## Known limitations

- Apple silicon and macOS 26+ only; tested on one reference configuration.
- Coordination covers only participating agents configured to use Loadvian; other agents and processes are observed, not controlled.
- Policy thresholds are starting values, not universally calibrated.
- No cleanup execution; storage plans are dry-run data.
- Energy impact not measured.
- Real devices are observed, never managed.

Published by Onemsoft Labs · MIT License · Changelog: [CHANGELOG.md](https://github.com/onemsoft/loadvian/blob/v1.0.0/CHANGELOG.md)
