# SimSlim Integration

Status: M9 (D-215–D-218, D-231–D-234) — Loadvian can optimize a running simulator until its next start after the user's approval; §10 is the current contract. Verified on disposable simulators: iOS 26.5 iPhone (V-2504, V-2501), iOS 27.2 iPhone and iPad (V-2505). SimSlim supplies only the list of services. Sections 1–5 are the Phase 00 review, 6–9 the read-only provider of Phase 02 and the installation record; they are kept as history, and §10 replaces the rules in §4.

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

- MIT: we can invoke it as an external CLI with no obligations; we can also vendor code with attribution. No program code is included; since D-299 the reviewed **service list** is, with the notice in `THIRD_PARTY_NOTICES.md`.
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

### 10.1 Method (D-231)

Loadvian stops an explicit list of background services in a **running** simulator with Apple's own commands. The services stay stopped until the simulator is shut down or restarted, then all of them start again.

| Topic | Rule |
|---|---|
| Stop | `/usr/bin/xcrun simctl spawn <UDID> launchctl bootout system/<label>`, one fixed argv per service, at most four at a time |
| Way back | The user restarts the simulator (Simulator app: Device > Restart, or `simctl`). Loadvian runs no command for it; it holds the simulator, waits up to 10 minutes and verifies the new start (D-238) |
| Never | `launchctl disable`/`enable`, `unload -w`, `simctl --disabledJob`, a written or replaced override file, a shell |
| SimSlim | Not needed and not run (D-299). The service list derived from it is built in |

The method of M9 to M9-R2 (SimSlim's persistent overrides) was removed: SimSlim cannot delete an override, so a simulator without stored overrides had no exact way back (Q-057). Writing CoreSimulator's private override file was rejected by the PO.

### 10.2 Gates (everything else refuses)

| Gate | Value |
|---|---|
| Service list | Built in (`BuiltInServiceCatalog`, D-299) and pinned by its SHA-256 in a test. Until 1.3.0: the output of exactly the verified SimSlim 0.16.0 build |
| Runtime | Exact match of system version, build and device family with a row of `OptimizationCompatibility` (D-236). Rows: **iOS 26.5 (23F73) iPhone; iOS 27.2 (24B8117) iPhone and iPad** (the last two since D-433, not released). Checked in the preview and again under the hold, before the first command. Every other iOS runtime can be read (`status`, memory), recovered and restored, not optimized |
| Start of the simulator | The approved one, compared by the service at `reserve` and `begin` and by the client before each command (D-235, §10.4) |
| Boot state | Booted; otherwise `not_running` |
| Memory pressure | Normal or warning |
| State | Exactly one `launchd_sim` process, the same before and after reading, and a complete `launchctl list`. The override store is read without following links; foreign owners and unknown content are refused |
| Second choice | May stop more. One that needs a stopped service is `restore_first` |

### 10.3 Profiles

| Profile | Stays on |
|---|---|
| `balanced` | search, icloud, store (push, StoreKit), pim, web (universal links), photos |
| `maximum` | nothing of the 16 reviewed groups |

The user can keep further groups. A service shared with a kept group stays on. A group Loadvian has not reviewed is never stopped. Five catalog entries are XPC services inside system frameworks; apps register them again whenever they load the framework, so they are no targets (`SessionOptimizer.onDemand`, D-232). On iOS 26.5 `balanced` stops 106 services.

### 10.4 Operation

`preview → approval → optimization.reserve → same preview again under the hold → measure → record on disk → optimization.begin → stop → read back → record → wait 45 s → measure → read back again → record → optimization.finish`

**Approval (D-220).** The preview holds the start of the simulator, the service list and the catalog identity, and its `id` is a digest of the whole content. The hold carries that `id`. Another catalog, target or start of the simulator is `plan_changed`.

**One start of the simulator (D-235).** The start is the `launchd_sim` process: its pid and start time. The user approves it with the preview; the hold carries it; the service reads it from the process list itself and compares at `reserve` and `begin`; the client compares directly before every `simctl` command and starts no further one after a mismatch. An unreadable process list counts as a mismatch.

*Bound to one start (D-284).* `simctl` accepts a UDID, not a start. Each stop command is therefore created suspended with `simctl spawn -w`. Loadvian resumes it only when it is exactly one new, stopped, direct child of the approved `launchd_sim` with the expected arguments, and that process is still the simulator's start. A process ends with the start that created it, so a resumed command cannot reach another start. A command that appears anywhere else, or does not appear in 10 seconds, is ended and never resumed. The reading afterwards stays:

- Optimize: the approved process still being the current one proves that every finished command reached it. Any other reading, also "shut down", is `uncertain`: the record stays `applying`, the hold stays, and the downgrade check reports it.
- Restore: Loadvian runs no command, so there is no such window (D-238).
- `recover` reads the new start. If services are missing there, the record goes on for that start (`partial`), and a restore of it needs its own approval. If nothing is missing, or it is shut down, the record is closed.

If the client ends while a command is suspended, that command stays suspended, does nothing, and ends with that start of the simulator.

**Restore (D-238).** After the approval the hold and the record (`restoring`) stay while Loadvian waits. Another start with every service: `verified`. No restart in time: `not_applied`, the simulator is still optimized. Shut down and not started: `uncertain` (`restart_not_finished`); `recover` then refuses with `not_running` until the simulator runs again and its services can be read.

**First service.** One service is stopped alone and the override store is compared. If it changed, nothing else is stopped.

| Result | Meaning | Record | Hold |
|---|---|---|---|
| `verified` | Optimize: exactly the chosen services are not loaded, twice, in the same start, with an unchanged override store. Restore: a new start with every service from before, except those the user turned off since | `optimized`; `resolved` after a restore | released |
| `not_applied` | The previous state was read back in the same start | as before, or `resolved` | released |
| `partial` | A known state in between | `partial` | released |
| `uncertain` | See below | as it is on disk, normally `applying`/`restoring` | kept until recovery |

**`verified` means read back, saved and confirmed (D-237).** If the state was read but the record could not be saved, or the service did not confirm the end, the result is `uncertain` without a memory comparison. `recoveryRequired` is then true and `problem` names the reason: `command_interrupted`, `session_changed`, `restart_not_finished`, `state_unreadable`, `journal_failed`, `end_not_confirmed`. CLI (non-zero exit status) and app show the reason and `recover` as the next step.

A command's exit status never decides the result. Nothing is retried automatically. A started operation cannot be cancelled.

**Record (version 4).** One private file per simulator, `~/Library/Application Support/Loadvian/optimization/<UDID>.json` (0600, atomic, flushed to disk and read back): the start of the simulator (`launchd_sim` process and start time), the catalog services that were loaded, the stored overrides at the start of the operation, the target and the catalog identity. It describes that one start only. After a restart it is out of date (`reverted`), and the next optimization replaces it. An unreadable record refuses optimizing and restoring and is never deleted.

**Journal and hold (D-228).** The record names the hold that wrote it and counts its writes. A write replaces only the record the operation knows, in one step under a file lock shared by all processes. The final entry is on disk before the hold ends; afterwards the operation neither writes nor deletes anything. Only the record of a deleted simulator is deleted, under the hold. A hold whose record belongs to another operation counts as a hold without a record.

**Recovery** (`loadvian optimize recover <UDID>` or "Check Result"): changes no simulator. Take the hold over (the earlier process ended, no process works on the simulator) → read the real state → write the record durably → release. A failure at any step keeps the simulator held; run it again (D-222). A new start of the simulator with every service resolves the record; one that lacks services keeps it (D-235). A hold without a readable record stays, unless two complete inventories show that the simulator was deleted.

**Device states:** `standard`, `optimized`, `partial`, `reverted` (shut down or restarted since), `changed` (by something else), `external` (services turned off in the simulator's own settings), `in_progress`, `needs_recovery`, `unknown`.

### 10.5 Measurement

Sum of `phys_footprint` of the simulator's own processes, installed apps excluded; five readings 3 s apart, before the change and 45 s after the state was verified. The result is the difference of the medians ± the sum of both half ranges; the ± value is the spread of the readings, not the variation between runs. There is **no** difference, only the reason, when a side was not measured, a reading or a process could not be read (D-230), there are fewer than three readings, or the number of running apps changed (D-225). Both sides need at least 30 s of uptime and may be at most 5 min apart; beyond 10 min of uptime they must belong to the same start of the simulator (D-234). PosterBoard and the widget renderer are packaged as apps but belong to the stopped services, so they count as memory and not as apps. SimSlim's published savings are never shown as Loadvian results.

## 11. Physical evidence (2026-12-23)

One disposable iPhone 17, iOS 26.5 (23F73), Xcode 27.3, 16 GB Mac, normal memory pressure, no other simulator running. Created for this work and deleted afterwards.

### 11.1 Probe of the method (V-2504)

| Question | Result |
|---|---|
| Does `bootout` write a setting? | No. The override store (17 entries the system wrote itself at the first boot) had the same content, inode and time after 1 and after 110 stops, after use, and after restarts. `launchctl print-disabled` was the same as well |
| Do services come back by themselves? | None of 110 after 1 min and after 6 min without app use. After using Settings, Contacts, Photos, Maps and Safari, four were registered again without a process: XPC services inside frameworks. That class (five entries) was removed from the targets |
| Memory | Control start without optimization: 2,966 MB (2.5 min after boot), 2,983 MB (4 min), 2,984 MB (5 min). Optimized start: 2,963 MB before; 1,393 MB (4 min), 1,405 MB (5 min), 1,408 MB (9 min). About 1,580 MB (53 %) less than the control at the same uptime |
| Usability | SpringBoard kept its process; the five apps opened, a web page loaded, `simctl push` was accepted; no new crash report |
| Way back | After a restart all 173 catalog services were loaded within 20 s |
| `simctl boot --disabledJob` | No effect: the service was loaded, the file went to `/private/tmp` as predicted |

**First boot of a new runtime:** while the system built its shared cache, the simulator's processes showed about 26 GB of footprint and the Mac reached memory pressure *warning* with 14 GB of swap. The device was shut down until the cache was complete. This was without any optimization; all measurements were made afterwards.

### 11.2 The implementation (V-2501)

`Tests/SRMCLITests/PhysicalOptimizationTests.swift` runs the real service, commands and host readings with an isolated daemon, journal and tool folder. It is skipped without two environment variables and refuses any simulator not named for it. MB is 2^20 bytes, as in the product.

| Case | Result |
|---|---|
| Optimize `balanced` | Verified: 106 services stopped, read back twice, override store unchanged. **1,461 MB less (51 %)**, 2,883 → 1,422 MB |
| Use of Settings, Contacts, Photos, Maps, Safari afterwards | Still exactly 106 services stopped |
| Restore | Verified: new start, every service from before loaded, override store unchanged |
| Client killed after 39 of 106 stops | Next process: `needs_recovery`, a new optimization refused; `recover` found `partial` (36 stopped); restore verified in 5 s |
| Optimize `maximum` | Verified. **1,840 MB less (64 %)**, 2,875 → 1,035 MB |
| Restarted by another command while optimized | `reverted`, 0 services stopped, `downgrade-check` safe |

**Findings**
- The first run gave no memory difference (`different apps`): PosterBoard and the widget renderer were counted as running apps (fixed, D-234).
- One run was refused with `host_process` before any change. The simulator panel of the Claude desktop app keeps `simctl spawn <UDID> notifyutil …` running while it shows a simulator, and Loadvian counts that as work of another tool. The refusal is correct under D-223 and D-229 and was not relaxed; the run passed after the panel was closed. Consequence: a simulator shown in that panel cannot be optimized (S-2225).

### 11.3 One start of the simulator (V-2506, V-2507)

New disposable iPhone 17, iOS 26.5 (23F73), deleted afterwards; memory pressure *warning* at the start. Source `49020ce`, `testEOneStartOfTheSimulator`.

| V-2506 | Result |
|---|---|
| Restarted after the approval | `plan_changed`; nothing stopped, nothing held |
| Restarted between the check and the command of the 40th stop | That command did reach the new start and stopped one service there. Reported as `uncertain` (`session_changed`), listed by `downgrade-check`; `recover` found exactly this service (`partial`); a new approval and restart verified |
| Undisturbed `balanced`, then a restore by a restart from outside | Both verified, 106 services. Before the restart the simulator stayed in the approved start and `in_progress`. No memory comparison, because the simulator had just been started; not the purpose of this run |
| Only shut down during a restore | `uncertain` (`restart_not_finished`); `recover` refused with `not_running`; after the next start it verified and released |

**V-2507, one attempt with one service.** `simctl spawn -w <UDID> launchctl bootout …` created a suspended `launchctl` whose parent was the current `launchd_sim`. The service stayed loaded until `SIGCONT`, then it was stopped and `simctl` returned the exit status. In a second run the simulator was restarted while the process was suspended: the process ended with its start and the service in the new start stayed loaded. This supports a binding by comparing the parent before resuming. It is not a proof for other system versions, for many commands at once, or for a client that ends in between.

**Not covered:** other runtimes, iPad, a Mac restart, single app functions beyond opening the apps, long use, and the approval steps in the app.

### 11.4 The app's screens (V-2508, 2026-12-23)

Development build of `e41039b` plus the option of D-282, started with a marked test home and an isolated service (`--test-namespace --observe-simulators`); the installed app, its service and its store were not running and were not touched. Device: a disposable iPhone 17 on iOS 26.5 (23F73), created for this check and deleted after it. The iOS 27.2 devices stayed shut down.

| Step | Result |
|---|---|
| Detail panel | "iOS 26.5 (23F73) · iPhone · verified", state Standard, current memory |
| Optimization sheet | Profile, groups that can be kept, the note that it lasts until the next start, and the acknowledgement; the button stays off until it is ticked |
| Approval while another tool held the simulator (a `simctl spawn` watcher of another app), twice | Refused with "a build, a test or another tool is using the simulator", nothing stopped, no record written |
| Approval with a preview from an earlier start (simulator restarted in between) | Refused, nothing stopped. Not isolated: the watcher above was attached at that moment and its refusal came first, so the screen for a changed start was not seen. The rule itself is covered by V-2506 (§11.3) and the unit tests |
| Optimize (Balanced) | 106 services stopped, record `optimized`, read back twice; memory 2.80 GB before, 1.45 GB after ("1.35 GB less, ±1.4 MB, 48 %") |
| Restore | Loadvian asked for the restart and waited (record `restoring`); after `simctl shutdown` and `boot` by hand the record became `resolved` and the panel showed "Restored" |
| App ended by force during the operation (record `applying`) | After the next start: "Check needed", Optimize off, "Check Result" offered; the check read the simulator and reported "Partly applied" with the stopped groups (record `partial`); restore and a restart by hand ended in `resolved` |

Not covered: the installed app with the default namespace (the gate is closed, D-278), iOS 27.x and iPad (V-2505), VoiceOver (V-2901). Findings: S-3006 and S-3007 in `docs/product-backlog.md`.

### 11.5 Stop commands bound to one start (V-2507, D-284, 2026-12-23)

New disposable iPhone 17, iOS 26.5 (23F73), deleted afterwards. Isolated service and private folder; `testFStopCommandsAreBoundToOneStart`.

| Step | Result |
|---|---|
| Probe by hand: `simctl spawn -w … launchctl bootout` | A `launchctl` in state stopped (`T`), parent the current `launchd_sim`, arguments `launchctl bootout system/<label>`; the service stayed loaded until `SIGCONT`, then `simctl` returned 0 and it was gone |
| Probe: the suspended command ended with `SIGKILL` | The service stayed loaded |
| Probe: simulator restarted while a command was suspended | The command ended with its start; the service was loaded in the new start |
| Test: simulator restarted directly before the 40th stop command was created | Result `uncertain`. In the new start **106 of 106** services of the plan were loaded and no suspended command was left; `recover` reported Standard. Without the binding the same step stopped one service in the new start (§11.3) |
| Test: undisturbed Balanced with bound commands, then restore by a restart from outside | Verified, read back twice, about 80 s for 106 services including both measurements; restore verified; stored settings unchanged |

| Test `testGACommandCreatedUnderAnotherStartIsEndedNotResumed` (added after the audit, second disposable iPhone 17, deleted): simulator restarted between the comparison of the start and the creation of the second command | The first command was resumed under the approved start. The second was **seen suspended under the new start** (one process, state stopped), was never resumed, and was gone afterwards; both services were loaded in the new start; result `sessionChanged`. It was ended by `simctl`, which Loadvian cancels first, before Loadvian's own search found it |

The first test alone does not prove that a command was created under the new start: if the restart takes longer than the wait, the command is cancelled before it exists. The second test closes that.

Limits: one run per scenario; Xcode 27.3 (27C47). Creating a command suspended (`-w`) is behaviour of Xcode's `simctl`, and the compatibility table pins the system build of the simulator, not the Xcode version. If a later `simctl` ignored `-w`, the command would run unbound: Loadvian then reports a failure or a changed start, never a success, but could not prevent it. Not covered: other system builds, iPad, and a client that ends while commands are suspended (they are left suspended and end with the start; seen by hand for one command).

### 11.6 Built-in service list (V-3104, D-299, 2026-12-24)

New disposable iPhone 17, iOS 26.5 (23F73), approved by the Product Owner for this check and deleted after it. Source `ccae150` (`Sources` equal to `bc412e6`), isolated service and private folder, `testAOptimizeMeasureAndRestore`. SimSlim was not used: the preview names the list as "built in 0.19.0, 050a3dabb4cb". One run.

| Step | Result |
|---|---|
| First attempt | Refused, nothing stopped: the simulator panel of the Claude desktop app held the simulator (`simctl spawn … notifyutil`, S-2225). After the panel was detached the same command ran |
| Optimize `balanced` | Verified: 106 services stopped, read back twice, stored settings unchanged. 2,402 MB less (±24 MB, 58 %). The simulator had been started about two minutes before, so the value before includes work of the start; do not compare it with §11.2 |
| Use of Settings, Contacts, Photos, Maps, Safari afterwards | Still exactly 106 services stopped |
| Restore by a restart from outside | Verified: every service from before loaded again, stored settings unchanged |

**"Seems idle" with a running simulator (app, isolated service).** Not shown during about six minutes with the restarted simulator and no app in use. Most readings were 1.5 to 2.5 % of a core, but single ones reached 5.7 to 6.1 %, and one reading of 5 % or more within the last five minutes is enough to withhold the advice. That errs on the safe side; the thresholds need calibration (TD-3110). A shown advice has therefore only been tested with synthetic data.

### 11.7 iOS 27.2 on iPhone and iPad (V-2505, D-433, 2026-12-25)

Two new simulators, `Loadvian-M21-iPhone` (iPhone 17 Pro) and `Loadvian-M21-iPad` (iPad Pro 11-inch M5), iOS 27.2 (24B8117), approved by the Product Owner, one booted at a time, deleted afterwards. The three simulators of the user are unchanged. Working copy that became `31bd428`, isolated service and private folder, `PhysicalOptimizationTests`, profile `balanced`. Logs: `build/validation-m21/` (local).

| Step | iPhone | iPad |
|---|---|---|
| A: optimize, use system apps, restart | Passed. 104 services stopped and stayed stopped, all back after the restart, settings unchanged | Passed, the same |
| Memory, comparable runs | 1,286 MB less (±6, 51 %) and 973 MB less (±1, 47 %) | 1,539 MB less (±0, 54 %; the restore step of this run failed, see below) and 988 MB less (±69, 47 %) |
| B, C: process ends in the middle, the next one recovers and restores | Passed after the leftover commands were ended by hand (TD-4025) | Passed, the same |
| H: recovery after the user restarted the simulator instead | Passed | Not run |
| E: restart before, during and after the operation, shutdown while waiting | Passed | Passed |
| F, G: stop commands act only in the approved start | Passed | Passed |
| I: optimize right after a start, twice | With the fix, round 1 verified in two separate runs. Round 2 was never reached: the restore was refused while the Claude app watched the simulator | Not run; E contains one such start |

On the iPhone A and E were repeated with the fix below; B, C, F, G and H ran before it. On the iPad everything ran with it.

**Failed runs and why.** (1) First run on the iPhone, minutes after its first start: partial, 102 of 104 (TD-4027). (2) Right after a restart: partial, because `com.apple.siriactionsd` was still listed when the result was read. This was a fault of Loadvian and is fixed; the step then passed. (3) Refusals with `device_in_use`: the simulator panel of the Claude desktop app attaches itself to a started simulator (S-2225). Loadvian was right; the runs were repeated without the panel. (4) Two faults of the test itself: it restarted the simulator before Loadvian was waiting for it, and it began measuring before the iPad had settled. All failed logs are kept.
