# SimSlim Integration

Status: M9 (D-215–D-218) — Loadvian can optimize and restore a simulator through SimSlim after the user's approval; see §10, which is the current contract. Not yet run on a real simulator (V-2501). Sections 1–5 are the Phase 00 review, 6–9 the read-only provider of Phase 02 and the installation record; they are kept as history, and §10 replaces the rules in §4.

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

**Decision:** Q-005 **APPROVED** by the Product Owner on 2026-12-09 (D-036), together with the Phase 02 acceptance. Scope: bottle install only; a source build or a Go install would need separate approval; no watch mode, no simulator mutations, no live benchmarks.

**Installation result (2026-12-09, reference host: Apple silicon, macOS 27.2.1, Homebrew 7.0.15, memory pressure WARN throughout):**

| Step | Result |
|---|---|
| Tap | `brew tap mobai-app/tap` → commit `58eb530976ea3a62c22c93323e8301aec8c6fe7f` (expected) |
| Formula check | stable 0.16.0, MIT, no runtime dependencies, `go` build-only; source tarball sha256 `e2b21e29…8b56`; bottle `arm64_sequoia` sha256 `7608e888…84e6` |
| Homebrew trust | Homebrew 7 refuses formulae from untrusted taps. The PO approved **formula-level** trust only (`brew trust --formula mobai-app/tap/simslim`; Homebrew reported it as already trusted after the tap). The whole tap was **not** trusted |
| Dry run | would install only `mobai-app/tap/simslim 0.16.0`; no `go` |
| Install | exact approved command; **poured** `simslim-0.16.0.arm64_sequoia.bottle.tar.gz` on macOS 27 (the §8 assumption is now verified); independently computed bottle sha256 matched the formula; `go` not installed; 6 files, 6.3 MB |
| Version | `simslim --version` → `simslim 0.16.0`; `brew info` → `stable 0.16.0 (bottled)`, installed on request |
| Read-only catalog | `simslim profiles --json` and `simslim doctor --list --json` returned valid JSON (no simulator access) |
| srm integration | `srm providers list` → `simslim available 0.16.0 tested read-only`; `srm providers simslim status --json --catalog` → ok, availability `available`, compatibility `tested` (0.16.x), read-only, 16 categories, 27 features, 12 capabilities, 2 compatibility profiles, 0 errors |
| Simulators | no booted simulator before or after; nothing created, booted, optimized, restored or deleted; watch mode not used; no benchmark |

Host changes: tap `mobai-app/tap`, formula-level trust for `simslim`, package `simslim 0.16.0`. Rollback: `brew uninstall simslim && brew untap mobai-app/tap`.

## 8. Installation approval request (Q-005) — approved 2026-12-09 (kept for the record)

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

## 10. Active optimization (M9)

### 10.1 Upstream review (2026-12-23)

| Topic | Finding (source read at v0.16.0, changes to v0.18.1 reviewed) |
|---|---|
| License, maintenance | MIT, © 2026 Interlap. Active; latest v0.18.1 (2026-12-22); fast releases, one organization |
| Mechanism | `launchctl disable`/`enable` of an allow-list of launchd services inside the simulator, then a restart of the simulator. No root, no Full Disk Access, no network, no change to the runtime or to app data |
| Persistence | CoreSimulator keeps the overrides in `/private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/disabled.plist`. They survive a simulator restart and an erase, not a clone. A Mac restart may clear them (indirect evidence, not verified) |
| `off` | Turns on **all** managed services. This is the Apple standard, not the previous state |
| `on --keep …` | Sets the managed set exactly: listed labels on, the rest off |
| Way back | Turning a service on again writes an explicit "enabled" override. SimSlim cannot remove an override, so a service that had none before does not return to its original state |
| Always enabled | Three labels are always turned on again; a simulator where they are disabled cannot be restored exactly and is refused |
| 0.17+ | `simslim auto` can manage simulators in the background; Loadvian refuses a simulator it manages |

Decision: keep SimSlim as an optional external tool (D-215). Rewriting it would copy a fast-moving allow-list; vendoring would add a Go toolchain. Loadvian owns what SimSlim does not provide: approval, coordination with leases and running work, the previous state, read-back, recovery and comparable measurement.

### 10.2 Gates (everything else refuses)

| Gate | Value |
|---|---|
| Tool | Exactly the verified SimSlim 0.16.0 build: SHA-256 of the executable and of its `profiles --json` output (`SimSlimTrust.releases`). Any other file is never executed, not even for its version |
| Restore after an update | Loadvian runs a private copy of the verified build (`~/Library/Application Support/Loadvian/tools`, 0700/0500, hashed before every use). When the installed file changes, that copy still restores but does not optimize |
| Runtime | iOS/iPadOS 18.5 up to, not including, 28. Supported by the upstream source, **not yet verified live by Loadvian** |
| Boot state | Booted or Shutdown |
| Way back (D-227) | Every service to be turned off already has an override (disabled or explicitly enabled) in the original state. Otherwise `baseline_not_restorable`. **A simulator that never ran has none and is refused; most others are expected to be refused as well** (assumption until V-2501; Q-057) |
| Foreign changes | The same services have an override as in the original state, and those SimSlim never touches have the same one. Otherwise `foreign_change`: restoring is possible, optimizing is not |
| Memory pressure | Booted: normal or warning. Shutdown (it is booted for verification): normal |
| State | Store and launchd must agree for a booted simulator; links, foreign owners and unreadable files are refused |

### 10.3 Profiles

| Profile | Stays on |
|---|---|
| `balanced` | search, icloud, store (push, StoreKit), pim, web (universal links), photos |
| `maximum` | nothing of the 16 reviewed groups |

The user can keep further groups. A service shared with a kept group stays on. A group Loadvian has not reviewed is never disabled. "Standard" is reached by restoring.

### 10.4 Operation

`preview → approval → optimization.reserve → same preview again under the hold → measure → record of the original state on disk → optimization.begin → SimSlim once → read back → record → measure → optimization.finish`

**Approval (D-220).** The preview holds the tool identity (version, executable and catalog digest) and its `id` is a digest of the whole content. The hold carries that `id`. A different tool, catalog, target or simulator state is `plan_changed`.

| Result | Meaning | Record | Hold |
|---|---|---|---|
| `verified` | exactly the wanted overrides were read back | `optimized`, or `resolved` after a restore | released |
| `not_applied` | the previous state was read back | as before | released |
| `partial` | a known state in between | `partial`; restore or optimize again | released |
| `uncertain` | timeout, interruption or unreadable state | stays `applying`/`restoring` | kept until recovery |

SimSlim's exit status never decides the result. Nothing is retried automatically. A started operation cannot be cancelled.

**Record.** One private file per simulator, `~/Library/Application Support/Loadvian/optimization/<UDID>.json` (0600, atomic, flushed to disk and read back). It holds every stored override before Loadvian's first change (managed, always-enabled and foreign; off and explicit "enabled") and the tool identity; another profile keeps that first original state. A missing, unreadable or incompatible record refuses optimizing **and** restoring and is never deleted. There is no fallback to the Apple standard (D-221).

**Verified restore (D-227).** The override store is exactly the recorded one: off, explicitly on and none are three different states, for managed and foreign services alike. Any difference is `partial`: the report counts it and the record stays open. When only differences remain that SimSlim cannot change, a further restore is refused (`original_not_reachable`); if they disappear, the next restore closes the record without running the tool.

**Journal and hold (D-228).** The record names the hold that wrote it and counts its writes. A write replaces only the record the operation knows, in one step under a file lock shared by all processes. The final entry (`resolved` after a restore) is on disk before the hold ends; afterwards the operation neither writes nor deletes anything, so a delayed client cannot touch the record of the next one. `resolved` entries stay and are replaced by the next operation. Only the record of a deleted simulator is deleted, under the hold. A hold whose record belongs to another operation counts as a hold without a record.

**Recovery** (`loadvian optimize recover <UDID>` or "Check Result"): changes no simulator. Take the hold over (the earlier process ended, no process works on the simulator) → read the real state twice → write the record durably → release. A failure at any step keeps the simulator held; run it again (D-222). A hold without a readable record stays, unless two complete inventories show that the simulator was deleted.

**Device states:** `standard`, `optimized`, `partial`, `reverted` (nothing disabled any more, for example after a Mac restart), `changed` (by something else), `external` (never by Loadvian), `in_progress`, `needs_recovery`, `unknown`.

### 10.5 Measurement

Sum of `phys_footprint` of the simulator's own processes, installed apps excluded; five readings 3 s apart, before the change and 45 s after the state was verified. The result is the difference of the medians ± the sum of both half ranges. There is **no** difference, only the reason, when a side was not measured, a reading or a process could not be read (also when not even its owner could be established, D-230), there are fewer than three readings, the uptime is outside 30 s–10 min or differs by more than 5 min, or the number of running apps changed (D-225). Otherwise the result is `comparable`, or `indicative` when it is unstable or within its own uncertainty. In practice a simulator that has run for a long time gets no comparison. SimSlim's published savings are never shown as Loadvian results.
