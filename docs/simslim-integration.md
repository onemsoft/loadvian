# SimSlim Integration (Design)

Status: Phase 00. SimSlim reviewed at commit `364ace3` (2026-12-09), latest tag v0.16.0, MIT license (© 2026 Interlap). **Not installed on the reference host** [V]. No live optimization was performed.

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

## 2. Feature compatibility matrix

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
