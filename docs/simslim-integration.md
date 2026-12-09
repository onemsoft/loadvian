# SimSlim Integration

Status: Phase 02 — read-only provider implemented (`ProviderKit`). Upstream re-verified 2026-12-09: repository https://github.com/MobAI-App/simslim, tag **v0.16.0 = HEAD `364ace3`**, MIT (© 2026 Interlap), Go. Homebrew tap https://github.com/MobAI-App/homebrew-tap (`Formula/simslim.rb`, commit `58eb530`). Installation on the reference host is **not authorized** (Q-005, §8). No live optimization was performed.

Sections 1–5 are the Phase 00 design review (kept for traceability; §2 is superseded by `compatibility-profiles.md`). Sections 6–9 are Phase 02.

## 1. What SimSlim provides (verified from source/README)

| Area | Capability | Interface |
|---|---|---|
| Version | `simslim --version` → `simslim <ver>` (set via ldflags) | CLI |
| Runtimes | iOS, tvOS, watchOS, visionOS. Persistent slim requires iOS/tvOS ≥ 18.5, watchOS ≥ 11.5, visionOS ≥ 2.5; `--no-reboot` works on older runtimes but is lost on reboot | CLI |
| Profiles | 16 categories (widgets, siri, search, icloud, store, pim, web, family, health, photos, apps, messaging, connectivity, telemetry, mdm, other); `--except`, `--keep`, JSON profile files (`name`, `description`, `except`, `keep`), strict validation | CLI + files |
| Feature checks | `doctor <udid> --requires push,storekit,…` (exit non-zero when broken); `doctor --list` | CLI, `--json` |
| Drift | `verify <udid> --profile p.json` | CLI, `--json` |
| Memory | `measure <udid>` sums `phys_footprint` under the device's `launchd_sim`; warns if dyld shared cache is missing/unshared | CLI, `--json` |
| Disk | `size`, `disk-plan` (read-only), `disk-clean --categories … --confirm` limited to `Devices/<UDID>/data` | CLI, `--json` |
| Reversibility | `off` re-enables all managed labels; `enable/disable` live per category; `erase` resets device | CLI |
| Watch mode | `watch` slims new devices and xcodebuild testing clones | long-running |
| Errors | Non-zero exit codes; boot/spawn timeouts configurable (`--boot-timeout`, `--spawn-timeout`) | CLI |

README benchmark (not reproduced): stock 4.0 GB / 258 processes vs slim 0.9 GB / 70 processes (M1 Pro, 16 GB).

## 2. Feature compatibility matrix (Phase 00; superseded by compatibility-profiles.md)

Derived from `features.go` (feature → daemon labels) and category descriptions. "Keep" = categories to add to `except` for the feature to work. **All rows are unverified on our host** and must be confirmed with `simslim doctor` + an app-level smoke test in Phase 02.

| Feature | SimSlim feature ID / labels | Default slim impact | Keep (`--except`) |
|---|---|---|---|
| StoreKit / IAP | `storekit` (storekitd + AMS daemons) | Broken | `store` |
| Push notifications | `push` (`com.apple.apsd`) | Broken | `store` or `--keep com.apple.apsd` |
| CloudKit | `icloud` (`com.apple.cloudd`), `keychain-sync` (`akd`) | Broken | `icloud` |
| Location services | No dedicated feature ID; `locationd` not in documented allowlist [A] | Likely unaffected | verify |
| Maps | `maps` (`com.apple.Maps.mapssyncd`) background only | MapKit rendering likely OK [A] | `apps` if issues |
| Widgets | `widgets` (`chronod`) | Broken | `widgets` |
| Live Activities | `widgets` (`liveactivitiesd`) | Broken | `widgets` |
| Background tasks (BGTaskScheduler) | Not mapped [A]; `dasd` status unknown | Unknown | verify |
| Accessibility testing (XCUITest, VoiceOver inspector) | Not mapped [A] | Likely OK | verify |
| SwiftUI apps | No daemon dependency | Unaffected [A] | — |
| SpriteKit / Metal rendering | Rendering in-process / backboardd | Unaffected [A] | — |
| Universal links | `universal-links` (`swcd`) | Broken | `web` |
| Siri / App Intents | `siri` | Broken | `siri` |

Policy: `qa-full` profile never slims. `dev-light` slims with a project-declared `requires` list mapped to `--except` categories and is followed by `simslim doctor --requires …` before handing out the lease.

## 3. Provider adapter

```swift
protocol OptimizationProvider {
    var id: String { get }                       // "simslim"
    func detect() async -> ProviderStatus        // path, version, compatible?
    func supports(runtime: RuntimeInfo) -> Support
    func plan(device: DeviceRef, profile: OptimizationProfile) async throws -> OptimizationPlan   // read-only
    func apply(_ plan: OptimizationPlan, approval: Approval) async throws -> OptimizationResult
    func revert(device: DeviceRef, approval: Approval) async throws
    func verify(device: DeviceRef, profile: OptimizationProfile) async throws -> DriftReport
    func doctor(device: DeviceRef, requires: [FeatureID]) async throws -> FeatureReport
    func measure(device: DeviceRef) async throws -> MemoryMeasurement
}
```

- Discovery: resolve `simslim` via explicit config path, then `/opt/homebrew/bin`, `/usr/local/bin`, `~/go/bin`. Never via `$PATH` from an untrusted environment. Record absolute path + version.
- Version gate: supported range declared in code (e.g. `>= 0.16.0 < 1.0.0`); outside range → provider disabled with explanation.
- All calls use `--json`, argv arrays, timeouts, and parse defensively (unknown fields ignored, missing fields → provider error).
- Our own `measure` (ResourceKit) remains authoritative; SimSlim `measure` is used only for cross-checking.
- `watch` mode is **not** used by the daemon: it mutates every simulator in a set, including user-owned ones, which conflicts with "never silently optimize a user-owned simulator".

## 4. Rules

1. Never apply SimSlim to a `user`-owned device. Pinned devices require per-device opt-in; disposable devices follow pool profile.
2. Every apply/revert is audited with provider version and resulting state.
3. Any live optimization benchmark uses an explicitly approved disposable simulator (see `benchmark-plan.md` B5).
4. Installing SimSlim is the user's choice (Homebrew tap `mobai-app/tap/simslim`); we never install it automatically.

## 5. Licensing and distribution

- MIT: we can invoke it as an external CLI with no obligations; we can also vendor code with attribution — **not planned** (external provider keeps boundaries and avoids Go toolchain in our build).
- SimSlim's README promotes MobAI (commercial). No license impact; note for brand neutrality.
- Dependency risks: single-maintainer-org project, rapid release cadence (v0.16.0, last commit same day), CLI output may change → version gate and JSON contract tests.

## 6. Phase 02 implementation (`ProviderKit`)

| Element | Implementation |
|---|---|
| Abstraction | `OptimizationProvider`: `status(includeCatalog:)`, `optimizationPlan(...)`, `restorationPlan(...)`; `ProviderStatus` (availability, sanitized executable, version, tested range, compatibility, read-only flag, capabilities, catalog, normalized errors) |
| Executable resolution | Explicit absolute candidates only: optional configured path, `/opt/homebrew/bin/simslim`, `/usr/local/bin/simslim`, `~/go/bin/simslim`. `$PATH` is never searched; relative paths, `..` and executables not named `simslim` are rejected |
| Commands run | Exactly three fixed argv vectors: `--version`, `profiles --json`, `doctor --list --json`. Verified in upstream v0.16.0 source: they print static catalogs and do not call `simctl` or touch devices. 10 s timeout, 2 MiB stdout cap, minimal environment (D-026) |
| Version gate | Parse `simslim <version>`; tested range `0.16.x`. Newer/older/unparseable (`dev`) → `incompatible`, catalog commands not run |
| Capabilities | Mutating operations (`optimize`, `restore`, `watch`, `disk_clean`, `clone`) always disabled: `mutation_disabled_phase_02`. Per-device reads (`status`, `measure`, `verify`, `doctor --requires`) disabled: `device_read_pending_validation` (they talk to CoreSimulator; to be validated on a booted device) |
| Runtime gate | Persistent slimming on iOS/tvOS ≥ 18.5, watchOS ≥ 11.5, visionOS ≥ 2.5; older → `session_only`; other platforms → `unsupported` (mirrors upstream `SupportsPersistentOverrides`) |
| Plans | `OptimizationPlan` / `RestorationPlan` are data only: `requiresAuthorization: true`, `executable: false`, strict UDID validation (8-4-4-4-12 hex, canonical upper case), categories validated against the parsed catalog (`^[a-z][a-z0-9-]{0,31}$`), upstream command shown as a **preview** (`simslim on --except … [--no-reboot] <UDID>`, `simslim off <UDID>`) |
| Errors | Normalized to `DiagnosticError`: `provider_unavailable`, `provider_incompatible`, `command_timed_out`, `command_failed`, `output_truncated`, `empty_output`, `invalid_output`, `invalid_identifier`, `usage` |
| CLI | `srm providers list`, `srm providers simslim status [--catalog] [--json]`. No mutation command exists in the CLI |
| Tests | Fake runner fixtures in the upstream JSON shape (synthetic data, no upstream content copied), absent/available/untested/timeout/failed/malformed cases, plan validation, runtime gate |

Not done (by brief): no bundling, no redistribution, no watch mode, no automatic optimization/profile change/reboot, no use on user-owned devices.

## 7. Q-005 installation status

Determined read-only on the reference host in Phase 02 (Remote Control session; see phase-02 report §10): result recorded in the report. As of the Phase 00 check SimSlim was **not installed**.

## 8. Installation approval request (Q-005) — for the Product Owner

| Item | Verified fact |
|---|---|
| What | SimSlim CLI v0.16.0 (MIT, © 2026 Interlap), Go binary |
| Official install | `brew install mobai-app/tap/simslim` (README + tap formula) |
| Tap ownership | GitHub org **MobAI-App** owns both `simslim` and `homebrew-tap` (same org as the source repository) |
| Provenance | Formula pins source tarball `v0.16.0` (sha256 `e2b21e29…8b56`) and a bottle from the GitHub release `v0.16.0` (sha256 `7608e888…84e6`) |
| Bottle | Only `arm64_sequoia`. Homebrew normally pours an older-macOS bottle on newer macOS, so macOS 27 should get the bottle — **assumption, not verified**. If Homebrew decided to build from source, it would first install **`go`** (build dependency) |
| Dependencies | Runtime: none. Build: `go` (only if building from source). `depends_on arch: :arm64`, `:macos` |
| What changes on the Mac | Clones the tap to Homebrew's Taps directory; installs `simslim` into the Cellar; symlinks `/opt/homebrew/bin/simslim`; Homebrew may auto-update its own metadata first. No LaunchAgent, no daemon, no background service (only `simslim watch` runs continuously, and only when started by hand) |
| What installing does NOT do | It does not slim, boot or modify any simulator. Every mutation remains disabled in srm until separately authorized |
| Recommended exact command | `HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install mobai-app/tap/simslim` (avoids unrelated Homebrew updates/cleanup) |
| Verification after install | `simslim --version` (expect `simslim 0.16.0`), `srm providers simslim status --catalog --json` |
| Uninstall | `brew uninstall simslim && brew untap mobai-app/tap` (and `brew uninstall go` only if it was installed for a source build) |
| Risk | Low for installation itself; single-org project with fast release cadence → version gate pins `0.16.x` |

Requested decision: approve / reject installing SimSlim with the command above. Until approved, all SimSlim work uses fixtures and fakes.

## 9. Live optimization benchmark

Not authorized in Phase 02. The approval package (disposable device, conditions, stop rules, measurements) is in `benchmark-plan.md` §8.
