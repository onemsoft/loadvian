# Simulator Intelligence (M7-A)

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
