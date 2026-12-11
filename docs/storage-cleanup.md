# Storage Intelligence & Safe Cleanup (M7-B)

Status: v1.1 / M7-B, implemented on `v1.1/m7-b-storage-cleanup` and awaiting Product Owner acceptance.
Decisions: D-138 to D-141. **Cleanup execution is disabled in every production build** (D-140).

Labels: [V] verified by a test, [A] assumption, [P] proposal, [O] open.

## 1. Developer storage dashboard

- **Scan.** The Storage page runs one detailed scan when the user presses *Scan Storage*. The scan uses `scanDeveloperStorage` in `SRMCLI`, which wraps the Phase 03 `collectStorage(detailed: true)`. It uses the fixed root allow-list only and has a 180 s / 2,000,000-entry budget. It runs at utility priority on a detached task and can be cancelled.
- **When a scan is refused.** It is refused in demo mode. It is also refused when memory pressure is not normal, when the host is constrained, or when the service's policy is constrained. There is no periodic or automatic scan. The result is cached in `~/Library/Caches/com.onemsoft.labs.loadvian/developer-storage.json` and shown with its age.
- **Groups.** The groups are simulator devices, runtimes, DerivedData, test results, caches, archives and other. A group shows only the sum of its **complete** items, together with "measured n of m". An item that was not measured or was measured only partly is shown as unknown ("—"), never as 0, and it is never added to a total. [V `StorageDashboardTests.testUnknownIsNeverZeroAndPartialIsNeverSummed`]
- **No double counting.** Runtimes are reported once, from the runtime inventory, and are never charged to a device. The allow-listed roots never contain each other, so a file is never counted under two roots. [V `testAllowListedRootsNeverOverlap`]
- **Kinds of size.** Logical, allocated, private and reclaimable sizes stay separate (storage-measurement-methodology.md). *Reclaimable* is always an upper bound.
- **APFS limits.** Clones and snapshots share blocks. Allocated size can therefore overstate what a removal frees, and private size covers only files whose private size could be read. Local snapshots and purgeable space can also delay the free-space change. None of this is hidden: the free-space change is reported as observed, not as caused by Loadvian.

## 2. Cleanup candidate review

`CleanupReviewBuilder` (StorageKit) derives a review from `CleanupPlanner.plan`. It is not a second planner. Each candidate carries:

- the exact item (DerivedData directory name or simulator UDID)
- reasons and blockers as codes
- allocated size and reclaimable upper bound (nil when incomplete)
- risk, rebuild costs, whether data is lost, reversibility, and when it was measured.

| Class | Meaning |
|---|---|
| `protected` | Protection rules, a pin, an available device, a managed device, archives, runtimes, unknown locations |
| `blocked_by_active_work` | Running or transitioning simulator, active lease, possible active build or test, running workload |
| `insufficient_evidence` | Measurement incomplete or missing, or lease, management or workload state unknown |
| `requires_review` | Everything else, including every category without a supported operation |
| `potentially_eligible` | Only an operation-supported item with every condition proven. It means "may be proposed for an explicitly approved operation", **never** "safe" |

Being old, large, shut down or unavailable is never enough by itself. A device is potentially eligible only when all of these hold:

- simctl reports it as **unavailable** and **Shutdown**
- its measurement is complete
- it is not pinned, not leased and not managed
- the service answered the coordination query.

A DerivedData project folder (`<Name>-<28 letters>`) is potentially eligible only when every one of its sub-items is a complete potential candidate and the service reports no running or admitted workload. [V `CleanupReviewTests`] No item is selected by default. Selection checkboxes appear only on potentially eligible rows.

## 3. Protection and pinning

- **Pins.** Pinned devices are stored locally (`UserDefaults` `loadvian.simulators.pins`, canonical upper-case UDIDs) and set with *Pin* in the device detail. A pin makes a device `protected` in the review, and it is checked again in the preflight. [V]
- **Protected or blocked.** Existing `ProtectionRules` stay authoritative: device data, runtimes, archives, CoreSimulator caches, SwiftPM configuration, active build, test or simulator, and unknown locations. Source code, credentials, AI conversation history and user settings are never under an allow-listed root and cannot be targets.
- **Not executable.** Only DerivedData project folders and simulator UDIDs have an operation. Everything else is `not_executable`.

## 4. Trusted approvals (resolves Q-016 for this scope)

- **Where an approval comes from.** An approval (`CleanupApproval`) is granted only on the app confirmation surface (`appConfirmation`), after an explicit acknowledgement in the confirmation sheet. The `agent` and `cli` surfaces are refused (`untrusted_surface`). No MCP tool or CLI command can review, approve, reserve or run a cleanup. [V `CleanupExposureTests`, `testAgentsAndCLICannotGrantAndIneligibleItemsCannotBeApproved`]
- **What it binds.** An approval binds the plan id, the operation, the target and the identity. For a directory, the identity is its canonical path plus `st_dev`/`st_ino`; for a simulator, it is the UDID, name and runtime. It also binds the risk, the estimated size and an expiry (default 5 min, maximum 15 min).
- **When it is refused.** Validation refuses a plan, operation, target or identity mismatch, expiry, unknown ids and replays. An approval is consumed exactly once, immediately before the operation. A refused preflight does not consume it. [V]
- **Lifetime.** Approvals live only in the app process (`CleanupApprovalBook`, at most 64 outstanding) and are never persisted. Quitting the app revokes them all.
- **Limits of the trusted surface.** This model binds approval to deliberate user action in Loadvian's own window. It is not a boundary against hostile code running as the same user (security-model.md). The daemon side relies on the existing peer verification (`TrustedSurfacePolicy`).

## 5. Limited execution behind a development gate

- **The gate.** The gate is the compile-time flag `LOADVIAN_CLEANUP_EXECUTION` (set **only** in debug builds, `Package.swift`) **and** the runtime variable `LOADVIAN_DEV_CLEANUP_EXECUTION=1`. It is also off in demo mode, whatever the development variable says, and the executor refuses synthetic demo targets (`DE000000-` UDIDs, `Demo*` DerivedData folders) with `demo_target` even when the gate is on; in demo mode the page shows only the synthetic `DemoStorageFixture` (D-142). Release builds contain no execution path that can be enabled. With the gate off, the confirmation button is disabled, and the executor refuses every item with `feature_disabled` without reserving or touching anything. [V]

| Operation | How | Reversibility |
|---|---|---|
| DerivedData project folder | `FileManager.trashItem` (Finder Trash) | Recoverable from Trash. Space is **not** freed until the user empties the Trash. Loadvian never empties it |
| Unavailable simulator device | `xcrun simctl delete <UDID>` (argv, canonical UUID only, 120 s timeout) | **Irreversible**: the device and all its app data are lost. A missing runtime does not mean the data is disposable; the sheet warns about this explicitly |

- **Permanent deletion of folders.** This is not offered (Q-028). There is no recursive deletion, no `rm`, no root and no shell.
- **Out of scope.** Runtime removal, archives, AI workspaces, caches, test results, logs, arbitrary paths and anything automatic or scheduled.

## 6. Execution safety

`CleanupExecutor` works through the items one at a time and stops at cancellation before the next item. For each item:

1. **Reserve** (`cleanup.reserve`, protocol v5, trusted app surface only). The service refuses the reservation:
   - for managed devices
   - for leased or busy devices
   - for DerivedData while any workload is admitted or running
   - when the same target is already reserved.

   While a reservation exists, `workload.submit`/`workload.start` return `cleanup_reserved` (retryable) and `device.power` refuses the device. Reservations live in memory, expire after at most 120 s by the monotonic clock, and are limited to 8. If the service cannot be reached, the item is refused.
2. **Observe again.** The executor checks the item again before acting:
   - *Path:* name validation; a DerivedData root that resolves canonically and is not a symlink; `lstat` shows a directory that is not a symlink, on the root's device; `realpath` equals the path; identity.
   - *Simulator:* state and availability.
   - *Coordination facts:* leases, managed devices and workloads from the service.
   - *Host activity:* Xcode, xcodebuild, XCTest and Simulator.app, which must be fresh.
   - *Memory pressure* and the pin.
3. **Preflight.** Any unknown or stale fact blocks the item.
4. **Consume the approval, operate, verify.** For Trash, the folder must now be missing. For delete, simctl must no longer list the device.
5. **Record and release.** Record the free space after the operation. Always release the reservation.

Known race limitations [A]:

- The checks and the operation are not atomic. A build started outside Loadvian (for example by Xcode) between the last check and the move is not prevented. Process checks narrow this window but do not eliminate it.
- The reservation holds back only participating clients.
- `simctl delete` has no compare-and-swap on device state.

## 7. Results and history

- **Per item.** Each item records its outcome (`moved_to_trash`, `deleted`, `refused`, `failed`, `cancelled`, `uncertain`), the preflight failures and an error code.
- **Size and free space.** The estimate and the free space before and after are kept apart. The observed difference is labelled as including unrelated disk activity.
- **History.** History is stored in `~/Library/Application Support/Loadvian/app/cleanup-history.json`, capped at 200 entries. It holds sanitized `~/…` locations and no file contents.

## 8. Protocol v5

`cleanup.reserve` and `cleanup.release` are additive. v2 to v4 clients are unchanged. See ipc-protocol.md §10.

## 9. Efficiency

- No continuous scans or polling.
- One scan at a time, at utility priority, bounded and cancellable.
- Results are cached.
- The review is pure and computed on demand.
- Execution runs one item at a time.
