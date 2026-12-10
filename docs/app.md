# Native macOS App (Alpha, Phase 06)

Status: implemented 2026-12-10, awaiting the M3 Alpha acceptance gate. Decisions: D-085–D-089.

The app is a read-only observer of the host plus a client of `srmd`. It never mutates simulators, never deletes files and never executes builds. Production-namespace mutations stay disabled.

## Build and launch

Requirements: Apple silicon, macOS 26+, Xcode with the Swift 6 toolchain. No extra dependencies.

```sh
scripts/build-app.sh            # release build (-j 2), assembles build/Simulator Resource Manager.app
scripts/build-app.sh debug      # debug build
open "build/Simulator Resource Manager.app"
```

The bundle contains `Contents/MacOS/SRMApp`, the daemon as `Contents/Helpers/srmd` and the compiled String Catalog. It is ad-hoc signed for local use only (Developer ID signing and notarization: M5, S-1602). `build/` is git-ignored.

For development without a bundle: `swift run SRMApp` (the app then looks for `srmd` next to its own executable in `.build/<config>/`; build it with `swift build -j 2 --product srmd`).

## Daemon

- The app works without a daemon: host metrics, simulators and storage are observed locally and read-only.
- **Start Daemon** (Overview, Workloads, Settings or the toolbar menu) launches `srmd run` as a foreground child process, only on that explicit action. No LaunchAgent, no root, no shell. The app probes the socket first; `srmd`'s instance lock refuses a second authoritative daemon.
- On a fresh host the launcher creates `~/Library/Application Support/SimulatorResourceManager` (0700); `srmd` creates `authority/` itself.
- The daemon log is `$TMPDIR/srm-app/srmd.log` (Settings → Show Daemon Log).
- Quitting the app stops only a daemon the app started (SIGTERM, graceful drain; preference "Stop the daemon this app started when quitting", default on). A daemon started elsewhere (for example `srmd run` in a terminal) keeps running.
- Disconnects are retried with bounded backoff (1, 2, 4, 8, 16, 30 s). The last values stay visible with a "Stale" label; nothing is shown as live after its freshness window.

## Demo mode

Settings → Demo mode starts a separate `--test-namespace` daemon in `$TMPDIR/srm-demo` with three `synthetic-demo-*` devices and a signals fixture (Normal / Warning / Critical). Every demo value carries a "Demo data" label and a banner is shown. **Run Scenario** (Workloads) opens a session, leases a synthetic device and submits fixture workloads through the real policy engine and coordinator; workloads are started and completed as lifecycle steps only, nothing is executed. Leaving demo mode or quitting stops the demo daemon.

## Data sources and cadence

| Data | Source | Cadence |
|---|---|---|
| Memory, pressure, CPU, swap | `HostCollector` (sysctl/Mach, no subprocess) | Settings interval (1–10 s) while visible, ≥ 15 s when hidden |
| Disk capacity | Volume resource values | 30 s |
| Process attribution | `HostIntelKit` | Only while the Resources page is visible; slower at WARN pressure |
| Simulators | `xcrun simctl list -j` (read-only) | On open, then at most once a minute while Overview/Simulators is visible |
| Storage | Lightweight summary (no recursive traversal) | On demand |
| Pool, sessions, leases, policy, workloads | `srmd` (protocol v3, v2 fallback) | Settings interval while visible |

History is a 300-point in-memory ring buffer; nothing is written to disk.

## Localization

English (fallback) and Turkish in `Sources/SRMApp/Resources/Localizable.xcstrings`. The language follows the system by default and can be overridden in Settings without restarting. System-provided menu items follow the system language. `LocalizationCatalogTests` checks completeness, placeholder parity and reason-code coverage.

## Known limitations (Alpha)

No approval surface (Q-016/Q-036), no production mutations, no detailed storage scan from the app, no persistent history, no app icon, ad-hoc signature only. See `docs/product-backlog.md` (S-1601–S-1609).
