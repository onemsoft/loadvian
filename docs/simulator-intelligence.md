# Simulator Intelligence (M7-A, M7-C)

Status: implemented on branch `v1.1/m7-a-simulator-intelligence` (D-134, D-135), awaiting Product Owner acceptance. Read-only: nothing on this page can boot, shut down, erase, delete or change a simulator, a runtime or a file.

## 1. Data sources (verified)

| Value | Source | Cost |
|---|---|---|
| Devices, boot state, runtime availability, device type, `lastUsedAt`, `dataPathSize` | `xcrun simctl list -j` (existing `SimulatorDiscovery`) | One subprocess on open, then at most once a minute while Overview/Simulators is visible (unchanged) |
| Runtime image sizes | `simctl runtime list -j` via the existing lightweight storage summary | Once when the page first opens (no recursive traversal) |
| Management state, leases, sessions | Existing daemon poll (`pool.list`, `leases.list`, `sessions.list`) | No new request |
| Per-device allocated/logical/private size | Existing `StorageScanner` on the device-set root only (`SRMCommandLine.measureDeviceStorage`) | Only on explicit request (see §3) |

SimSlim stays an optional, status-only provider; M7-A does not need it and installs nothing.

## 2. Measurement semantics

| Shown as | Meaning | Not |
|---|---|---|
| Measured on disk (table value after measuring) | `st_blocks × 512` summed over the device directory; hard links counted once | Reclaimable space: APFS clones and snapshots share blocks, so deleting a device can free less |
| Logical | Sum of `st_size`; sparse files count their full length | Disk usage |
| Private (APFS) | `ATTR_CMNEXT_PRIVATESIZE`: blocks not shared with clones; only when every file reported it | Exact reclaimable space |
| Estimated reclaimable ("up to …") | Upper bound = measured allocated size of a complete measurement | A promise: clones, snapshots and hard links can make the real gain smaller; Trash frees nothing until emptied |
| `≈ 9.3 GB` (italic, secondary), "Approximate size (simctl)" | Not measured; simctl's `dataPathSize` (logical) | Measured disk usage; it is never summed into "Device data" |
| Incomplete | The scan did not finish for this device (cancelled, budget, pressure, permission) | A partial value; partial totals are never shown |
| Unknown | No measurement and no simctl size | Zero |

- Runtimes are shared: their reported image size is counted once per runtime ("Runtimes" tile, Runtimes table) and never added to a device.
- "Device data" sums complete device measurements only and says how many of how many devices were measured.
- Timestamps: every device measurement carries its own time; the summary shows the oldest included one.
- **Freshness (product default, D-135):** a measurement is **stale after 6 hours** (clock icon, "Stale" label) and stays visible with its age. Reasoning: device data changes with builds, tests and app installs, but rarely by gigabytes within an hour; 6 h keeps a morning measurement useful through a work session and marks it old by the next one. There is no automatic re-measurement, so the threshold only changes a label, never causes I/O. Reviewed after M7-A feedback and kept.
- Last used: simctl's `lastUsedAt`, parsed as ISO 8601 and shown in the app language and local time zone (`Fmt.dateTime`); Unknown when absent or unparseable. The raw value is not shown. Never derived from directory modification times, and a change in it is never treated as evidence that a device was restarted (simctl updates it for other reasons too).
- Device details show the measured size and estimate first; logical/private bytes and the semantics text are under a collapsed "Technical details" group and in help tags.
- Agent identity: lease project, session label and client kind from the daemon; labels are self-reported and unverified. Nothing is inferred from process names. Agents that do not use Loadvian are invisible (D-130).

## 3. On-demand measurement (D-135)

- Starts only from the "Measure device storage" button; can be cancelled at any time (cooperative cancellation every 1,024 entries / 0.25 s).
- Each simctl-listed device folder is its own scan request (canonical path check, symlinked folders skipped, `O_NOFOLLOW_ANY`). Devices that completed before a cancellation, budget or pressure stop keep a complete measurement; the device in progress is Incomplete; devices not started keep their previous record. An incomplete result never replaces an earlier complete one. The summary sums complete devices only and says "x of y measured", so a stopped run is never shown as a complete total.
- **Demo mode never scans:** the button is disabled and `DeviceMeasurementGate` refuses before any filesystem access.
- Refused before starting when memory pressure is not normal (`ScanPolicy`), when the Mac condition is Warning/Critical, or when the resource policy is constrained. A pressure change during the scan stops it.
- Budget: 90 s, 1,000,000 entries, depth 48; one scan at a time; `.utility` priority off the main thread; no DerivedData attribution, no other root.
- Result cache: `UserDefaults` key `loadvian.simulators.deviceStorage.v2` (per-device timestamps; ≤ 2,000 records, a few hundred bytes per device; the M7-A draft key `loadvian.simulators.storageCache` is no longer read). Reused across views and launches.
- Expected cost: I/O-bound metadata walk (`fstatat` + one `getattrlistat` per file) of the device set; memory bounded by the scanner (≤ 200,000 hard-link identities, ≤ 10,000 groups). Not executed on the reference Mac during M7-A (no real-host detailed scan without approval); verified with fixtures only.

## 4. Cleanup preparation for M7-B (read-only)

`CleanupReadiness.observe` (SRMAppCore) reports, per device, and never decides eligibility (`evaluated == false` always):

| Group | Items |
|---|---|
| Observed signals | `unavailable_device` (simctl unavailable), `large_shutdown_device` (shut down and ≥ 1 GB complete allocated measurement) |
| Blocking constraints | `running` (or unrecognized state), `leased`, `managed`, `management_unknown` (service not observed), `protected_storage` (StorageKit `ProtectionRules.forDevice`), `not_measured` |
| Cannot be established | `user_data_value`, `external_references` (Xcode schemes, test plans, scripts), `last_use` (simctl reports none), `approval_surface` (Q-016) |

Existing capabilities that reduce M7-B scope: `StorageKit` protection rules and reason codes, `CleanupPlanner` (plans with `executable: false`), `RuntimeDependencyResolver` (runtime ↔ device references, runtime removal disabled), bounded `StorageScanner` with cancellation and pressure stops, per-device measurements and cache from M7-A, daemon lease/pool state, and the trusted approval records of M4-B.

Not established and required before any M7-B mutation: a trusted per-item approval surface (Q-016), revalidation immediately before execution (boot state, lease, Xcode/xcodebuild activity), and a verified before/after free-space delta (S-412).

## 5. Installed applications (M7-C, D-143…D-148)

Status: implemented on branch `v1.1/m7-c-simulator-app-intelligence`, awaiting Product Owner acceptance. Read-only.

### 5.1 Discovery mechanism (verified on iOS 26.5, Xcode 27 host)

- `xcrun simctl listapps <udid>` **requires a booted device** (verified: shut-down device → `SimError 405 "Unable to lookup in current state: Shutdown"`). It is not used.
- Instead the device's on-disk layout is read (`StorageKit.SimulatorAppInventoryCollector`):

| Path below `~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Containers` | Read | Used for |
|---|---|---|
| `Bundle/Application/<UUID>/.com.apple.mobile_container_manager.metadata.plist` | ≤ 256 KB plist | `MCMMetadataIdentifier` (bundle id), `MCMMetadataInfo.StaticDiskUsage` (installer-reported size, shown with `≈`) |
| `Bundle/Application/<UUID>/<Name>.app/Info.plist` | ≤ 1 MB plist | display name (`CFBundleDisplayName` → `CFBundleName`), version, build, icon names |
| `Bundle/Application/<UUID>/<Name>.app/<icon>.png` | ≤ 512 KB, lazily, PNG only | icon thumbnail (≤ 64 px) |
| `Data/Application/<UUID>/…metadata.plist` | identifier only | matches the app's own data container |
| `Shared/AppGroup/<UUID>`, `Data/PluginKitPlugin/<UUID>` | listing only | counted as shared app groups / extension data |

- Never read: databases, documents, preferences or any other container content; application binaries are never opened or executed. Assets.car is not decoded and no private framework is used: an app without loose PNG artwork shows the native macOS generic application icon (`NSWorkspace.icon(for: .applicationBundle)`), the same for every such app.
- Every open uses `O_NOFOLLOW_ANY | O_NONBLOCK`, regular files only, size caps; directory types come from `fstatat(AT_SYMLINK_NOFOLLOW)`; every appended component is validated (`SafeRead.isSafeComponent`); listings are bounded (4,000 containers per kind, `truncated` reported).
- User-installed vs system: everything in `Bundle/Application` is user-installed (confirmed by location; system apps live in the runtime image and are never listed). `*.xctrunner` bundles are "probable UI test runners" (Xcode naming; heuristic), listed in a separate section that is collapsed by default, with their own count. Data containers without an installed bundle are split by identifier namespace: `com.apple.*` → "Probably system app data" (prefix heuristic; never presented as authoritative ownership), others → "Data without an installed app".
- Missing or malformed metadata stays unknown and is reported per app (`container_metadata_unreadable`, `no_app_bundle`, `multiple_app_bundles`, `info_plist_unreadable`, `identifier_mismatch`); nothing is guessed.

### 5.2 Presence (filters)

`AppPresence` from one-level listings only: `apps(n)` (n UUID directories in `Bundle/Application`), `none(evidence)` with positive evidence inside a recognized layout (`no_bundle_directory` while `Data/Application` exists; `empty_bundle_directory`), or `unknown(reason)` (device folder missing or unreadable, symlinked, listing truncated, `no_container_directory`, `layout_unrecognized`, `layout_unverified`). **Unknown is never Empty.**

**Layout compatibility (D-148).** The container layout above was validated on **iOS 26.5 only**. Limitations:

- A missing `data/Containers` is `unknown("no_container_directory")`: it is not taken as proof that the device is empty or was never started (on this host 11 of 20 devices have no `Containers`, and simctl reports no `lastBootedAt` to corroborate).
- `Containers` without `Bundle/Application` and without `Data/Application` is `unknown("layout_unrecognized")`.
- On any runtime other than iOS 26.5 (`AppLayoutSupport.verifiedRuntimeIdentifiers`) an empty result is downgraded to `unknown("layout_unverified")`; found apps are still shown (positive evidence) with a note that the list may be incomplete. Other platforms (watchOS, tvOS, visionOS) and future runtimes are unverified until checked.
- Apple does not document this layout; a future Xcode or runtime may change it. The read stays bounded and read-only either way, and an unrecognized layout degrades to unknown, never to empty.

### 5.3 Storage semantics

| Shown as | Meaning |
|---|---|
| Package (reported) `≈` | `StaticDiskUsage` reported by the installer; not measured, never summed |
| Package (measured) | Allocated bytes of the app's bundle container (`Bundle/Application/<UUID>`, includes installer metadata) from a complete scan |
| Data (measured) | Allocated bytes of the app's own `Data/Application` container(s); "None" when no container exists (e.g. never launched) |
| Measured app storage (package + data) | Sum over listed apps with both values measured completely; "so far" when not all were |
| Shared app groups / Extension data | Counted once each, never attributed to an app (attribution would need entitlements from the code signature; deferred) |
| System app data / Data without an installed app / Other system containers | Unattributed, shown separately |
| "All app containers" vs "Measured so far" | Sum of every completely measured group below `data/Containers`; "Measured so far" when any group or the scan was incomplete |

- One bounded scan of `data/Containers` with the existing `StorageScanner` (group depth 3 = one group per container): 45 s, 400,000 entries, private size off, `.utility`, cancellable, refused unless memory pressure is normal and the host is not constrained, and while another device or developer-storage scan runs. A group is complete only when the scan finished and the group had no unreadable, vanished, replaced, mount-boundary or depth-skipped entries; incomplete groups are never shown as values. Hard links are counted once, in the first group that reached them.
- Apps + shared + other = container total (tested); the device total (§2) additionally includes everything outside `data/Containers`.

### 5.4 Resource use

- Presence probe: one listing per device (≈ 4 `open`+`readdir` calls), on opening the Simulators page and on refresh, at most once a minute; skipped at critical/unknown pressure and in demo mode. Plus one listing each of the Previews and XCTestDevices sets (census).
- Probe reuse (closure review): apps can be installed or removed only on a booted device, so a device that is shut down now and was shut down at the previous probe keeps its known result without a listing. Booted, new, changed-state and unknown devices are listed again; the whole set is listed again after 10 minutes or on an explicit refresh. A metadata read of the selected device also updates its presence.
- Metadata: only for the selected device, cached in memory (≤ 8 devices, LRU, not persisted; stale label after 30 min, no automatic refresh). Allowed at normal and warning pressure (lightweight level).
- Icons: decoded lazily per visible row through `AppIconCache` (≤ 96 entries incl. cached failures, thumbnails ≤ 64 px).
- No subprocess, no polling, no main-thread filesystem work (detached `.utility` tasks), cancellation on device change or Cancel.

### 5.5 Filters (D-146)

| Filter | Rule |
|---|---|
| Used in the Last 7 Days (TR: Son 7 Günde Kullanılanlar) | simctl `lastUsedAt` within **7 days**; missing/unparseable → not recent |
| With Apps / Without Apps (TR: Uygulama İçerenler / Uygulama Bulunmayanlar) | `AppPresence` after layout qualification only; unknown matches neither |
| Probable Test Clones (TR: Olası Test Kopyaları) | Name heuristic only: `Clone <n> of …` (Xcode) or `SRM-Bench-*` (Loadvian benchmark clones) |

Preview devices and Xcode test devices are **not filters**: Xcode keeps them in separate device sets (`~/Library/Developer/Xcode/UserData/Previews/Simulator Devices`, `~/Library/Developer/XCTestDevices`) that are counted and shown as a disabled, informational "Separate device sets (counted, not listed)" section of the menu, never as selectable rows.

Secondary filters sit in one compact "More Filters" menu and combine with the main filter; choosing one while the main filter is Running switches it to All. The default stays Running. Classification never affects cleanup.

### 5.6 Reveal in Finder

"Show in Finder" selects `~/Library/Developer/CoreSimulator/Devices/<UDID>` after `StorageRootResolver.resolve` (UUID-shaped, canonical, real directory, no symlink). Disabled in demo mode. Nothing is created or modified.

## 6. Reset and runtime removal (M21-E, D-429)

Both are open since D-438 (`CleanupReleaseGate.simulatorReset`, `.runtimeRemoval`), only beside the production service. Loadvian never deletes folders of simulators; it only calls Apple's `simctl`.

| | Reset of one simulator | Removal of one runtime |
|---|---|---|
| Command | `simctl erase <UDID>` | `simctl runtime delete <image id>` |
| Lost | every app, data, accounts, settings, test data of this simulator | the runtime; it must be downloaded again |
| Needs | exact UDID, state Shutdown, no lease, hold, build, test or optimization | no booted simulator at all, no simulator that uses it, not the last of its platform, not needed by a verified function, no lease, hold, build, test or optimization anywhere, complete and consistent lists, a dry run that names exactly this image |
| Bound to | UDID, name, runtime, device type and the list of all other simulators and images; not the size. The state is read again under the hold | image id, build number, bundle, the list of devices and images |
| After | the same UDID is there and Shutdown; free space measured | the image is gone, every other one is there; free space measured |

`simctl runtime delete` shuts booted simulators down by itself; that is why any booted simulator refuses. The approval is used once and lasts 120 s, counted from the moment the plan is shown for confirmation. If the command does not end clearly, the hold stays. `cleanup recover` and the app then read again and never repeat a command: a runtime that is gone is settled as removed, one that is Ready as not removed; whether a simulator was erased cannot be told from outside, so the user looks and releases it. While a command that names the simulator or image still runs, nothing is settled (D-436). Since D-441 each run has a durable record, written before the command and completed before the hold ends (`docs/storage-cleanup.md` §10.17).

**In the app** the question for one simulator or runtime shows what is lost, needs a checkbox and expires after 120 s. While a gate is closed there is no button.

**Evidence:** synthetic tests (`SimulatorMaintenanceTests`, `CleanupReservationTests`); physically V-4008 and V-4013 (reset of disposable simulators) and V-4009 (removal of one disposable runtime), all with development builds and an isolated service (`docs/phases/m21-validation-plans.md`). The signed build has done neither.

## 7. Why a runtime has no action (M21-A)

Every runtime card says one of: needed by simulators (with their names), needed by Loadvian, not used by a simulator, not available, unknown. The old hint "not used for 90 days" is gone: macOS does not record it reliably. Removal is shown as a step in Xcode: Settings → Components.
