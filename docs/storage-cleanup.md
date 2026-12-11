# Storage Intelligence & Safe Cleanup (M7-B)

Status: v1.1 / M7-B, implemented on `v1.1/m7-b-storage-cleanup` and awaiting Product Owner acceptance.
Decisions: D-138 to D-141; security remediation M7-B.1: D-150 to D-155 (`docs/phases/m7-b1-remediation-report.md`); targeted closure M7-B.2: D-156 to D-159 (`docs/phases/m7-b2-closure-report.md`). **Cleanup execution is disabled in every production build** (D-140, D-155).

Labels: [V] verified by a test, [A] assumption, [P] proposal, [O] open.

**v1.1.0 (M7-D, D-160, D-164):** analysis and planning only: Storage Intelligence and Cleanup Planning never move or delete developer files automatically, and the release build has no execution path for them. Production cleanup execution stays disabled and compiled out of release builds; irreversible simulator deletion is unavailable; the default namespace refuses cleanup holds. Execution is deferred until TD-M7B-01/02 (`docs/product-backlog.md`) are fixed and separately accepted.

## 1. Developer storage dashboard

- **Scan.** The Storage page runs one detailed scan when the user presses *Scan Storage*. The scan uses `scanDeveloperStorage` in `SRMCLI`, which wraps the Phase 03 `collectStorage(detailed: true)`. It uses the fixed root allow-list only. The 180 s / 2,000,000-entry budget covers the recursive tree walk only (M7-B.1 correction): the inventory pass, root counting and the bounded metadata reads (at most 2,000 `device.plist` files) run before it and are bounded by their own limits, not by that budget. It runs at utility priority on a detached task and can be cancelled.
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

## 4. Trusted approvals (resolves Q-016 for this scope; hardened in M7-B.1, D-153)

- **Where an approval comes from.** An approval (`CleanupApproval`) is granted only on the app confirmation surface (`appConfirmation`), after an explicit acknowledgement in the confirmation sheet. The `agent` and `cli` surfaces are refused (`untrusted_surface`). No MCP tool or CLI command can review, approve, reserve or run a cleanup. [V `CleanupExposureTests`, `CleanupReviewTests`]
- **Bound before display.** When the sheet opens, the app observes each selected target once and keeps that identity as the *reviewed* identity; the approve button stays disabled until this finished. `grant` refuses (`changed_since_review`) when the identity observed at grant time differs from the reviewed one, so a substitution while the sheet is open requires a new review. [V]
- **What it binds.** The plan id, operation, target, identity (directory: canonical path, `st_dev`/`st_ino` and the pinned DerivedData root identity; simulator: UDID, name, runtime), risk, reversibility and estimated size. Validation at consumption compares **all** of them (`scope_mismatch` for risk/reversibility/size, `identity_mismatch` for identity). [V]
- **Expiry.** The deadline is a monotonic-clock value (`CLOCK_MONOTONIC_RAW`), checked at consumption. Moving the wall clock backwards or forwards cannot extend or shorten it. Default 5 min, maximum 15 min. [V `testApprovalExpiryUsesTheMonotonicClock`]
- **Single use.** Consumed exactly once, immediately before the operation; a refused preflight does not consume it; replays are refused. Approvals live only in the app process (at most 64) and are never persisted.
- **Threat model (limit).** This binds the approval to a deliberate user action in Loadvian's own window. It is **not** a boundary against malicious code running as the same user, UI automation (Accessibility/AppleScript) or a modified app bundle: such code can already act as the user. The daemon relies on the existing peer verification (`TrustedSurfacePolicy`).

## 5. Limited execution behind a development gate

- **The gate.** The gate is the compile-time flag `LOADVIAN_CLEANUP_EXECUTION` (set **only** in debug builds of `StorageKit` and `SRMAppCore`, `Package.swift`) **and** the runtime variable `LOADVIAN_DEV_CLEANUP_EXECUTION=1`. It is also off in demo mode, whatever the development variable says, and the executor refuses synthetic demo targets (`DE000000-` UDIDs and the three exact fixture folder names in `DemoStorageFixture.directoryNames`; there is no generic `Demo*` rule, corrected in M7-B.1) with `demo_target` even when the gate is on (D-142).
- **Release builds (D-155).** The staging engine (`DerivedDataStager`, `renameatx_np`, `trashItem`) is compiled out of Release; `LiveCleanupSystem.stageToTrash` is a stub that returns `feature_disabled`, and `CleanupFeatureGate.compiledIn`/`isEnabled` are constant `false`. No caller flag or environment variable can re-enable them. Verified by binary inspection of an isolated Release `SRMApp` (M7-B.1 report §8). [V]

| Operation | How | Reversibility |
|---|---|---|
| DerivedData project folder | Descriptor-based staging, then `FileManager.trashItem` on the staged object (§6) | Recoverable from Trash. Space is **not** freed until the user empties the Trash. Loadvian never empties it |
| Unavailable simulator device | **Deferred** (D-154). Planning shows the candidate; execution refuses it with `simulator_deletion_deferred`. The `simctl delete` adapter was removed | n/a |

- **Permanent deletion.** Not offered for folders (Q-028) nor, since M7-B.1, for simulators. There is no recursive deletion, no `rm`, no root and no shell.
- **Out of scope.** Runtime removal, archives, AI workspaces, caches, test results, logs, arbitrary paths and anything automatic or scheduled.

## 6. Execution safety (M7-B.1, D-150–D-152; M7-B.2, D-156–D-159)

`CleanupExecutor` works through the items one at a time and stops at cancellation before the next item. Mode, gate and pins are re-read for every item and again immediately before `begin`; entering demo mode cancels the running task (`mode_changed`). For each item:

1. **Reserve** (`cleanup.reserve`, protocol v5, trusted app peer only). The reservation is bound to the owner (app instance id + peer pid + process start time), the operation, the target and the daemon generation (daemon instance id). It is created **inside** the authoritative boundary: for DerivedData under the `WorkloadCoordinator` lock (refused while any workload is admitted or running), for simulators under the `LeaseAuthority` lock (refused for managed, leased or busy devices). While a reservation is *reserved*, *executing* or *uncertain*:
   - `workload.submit`, `workload.start` and every FIFO evaluation (tick, completion, cancellation) admit nothing (`cleanup_reserved`, retryable); queued work keeps waiting and ends by its own deadline;
   - `lease.acquire` (explicit device) and `lease.renew` refuse the device; automatic pool selection and queued grants skip it; `pool.enroll`/`unenroll`, quarantine resolution and `device.power` authorization refuse it.
2. **Observe and preflight.** Coordination facts, host activity (Xcode, xcodebuild, XCTest, Simulator.app; fresh), memory pressure, pin and identity; any unknown or stale fact blocks the item. Build/test activity and admitted workloads block every operation kind.
3. **Consume the approval, then `cleanup.begin`.** `begin` validates owner, generation, operation and target and moves the record to *executing*. The executing record is **persisted** (SQLite `cleanup_operations`, schema v4) before `begin` returns; it has **no TTL**. A refused `begin` (not found, owner or generation mismatch) stops the item before any filesystem access.
4. **Stage (H4).** Open the DerivedData root with `O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY` and compare its `st_dev`/`st_ino` to the approved root identity; open/verify a private staging directory `<root>/.loadvian-cleanup` (0700, owner, same device); `renameatx_np(rootfd, name, stagingfd, token, RENAME_EXCL)` moves the exact directory entry; the staged object's identity must equal the approved one, otherwise it is put back exclusively (`restored`) or, if the original name is taken, left in staging (`preserved`). Only a verified staged object goes to `trashItem`, and the resulting Trash item's identity is verified. Nothing is ever overwritten or deleted.
5. **Finish.** `cleanup.finish` with `completed` or `not_started` deletes the record; `uncertain` (Trash identity unverifiable, preserved object, cancellation/timeout after launch, unreachable service) keeps it and keeps the hold. Destructive steps are never retried automatically.
6. **Recovery and reconciliation (hardened in M7-B.2).**
   - *Restart.* On daemon start every stored record becomes *uncertain* (`daemon_restart`) and keeps its owner (app instance, pid, process start time) and identity. The tick turns an *executing* record into *uncertain* (`owner_exited`) only when the owner process verifiably ended (no such pid, or the pid belongs to a process started at another time); an owner whose state cannot be established stays *executing*.
   - *Who may release.* While the owner is alive or its state is unknown, only that owner (same app instance and process) can release the record: by `finish` (after a restart it may still report the outcome it observed) or by reconciliation when it is not executing. Anyone else gets `cleanup_owner_active` and the hold stays (D-156).
   - *Idempotency.* A repeated `begin` for the exact same started operation (owner, instance, generation, scope, identity) returns it again (`replayed`) and starts nothing new; the app asks once more when `begin` gets no answer and, if it stays ambiguous, ends the operation with `finish(not_started)`, which also gives back a reservation that never began (never `release`). A repeated `finish` with the same outcome returns `replayed`; the daemon keeps the last 32 finished ids in memory to tell retries from new operations; after a restart a retry gets `not_found`, which means nothing is held. Retried reports never block reconciliation: only an unanswered report stays pending. Filesystem mutations are never retried.
   - *Identity-bound recovery (D-157).* `begin` persists the pinned root and approved object identity (schema v5). Reconciliation uses only that record: a replaced root (`root_replaced`), an unexpected staged object (`unexpected_staged_object`), a record without identity (`identity_missing`, v4 rows) or an object found neither in place nor in the Trash (`object_not_found`, `trash_unreadable`) changes nothing and keeps the hold with guidance in the app. Only the verified staged object is put back (`restored`, verified again afterwards); `completed` requires the same object (`st_dev`/`st_ino`) in the Trash; absence alone is never completion.
   - *Ledger.* A ledger that cannot be read is an explicit recovery state (`cleanup.list` → `ledger: unavailable`, workloads refused with `cleanup_reserved` / `cause: ledger_unavailable`). Nothing is cleared; the daemon retries the read on `cleanup.list`.
   - The Storage page lists unresolved operations and the reason; *Check* reconciles; *Acknowledge* is an explicit user release, subject to the same owner rule.
7. **Final boundary (M7-B.2).** Between a successful `begin` and the first filesystem mutation the executor checks cancellation, mode, gate and namespace once more; if execution is no longer authorized it reports `not_started` and nothing moves.
8. **Namespace isolation (D-158).** Cleanup holds exist only in isolated `test` namespaces: the default (production) namespace refuses `cleanup.reserve` with `cleanup_namespace_refused` in every build, and the executor refuses to run unless the connected daemon reports a test namespace. A development build therefore cannot hold production builds; the existing coordination (leases, workloads, approvals) is unchanged.

Known race limitations [A]:

- Holds apply only to participating clients. A build started outside Loadvian (Xcode, a terminal) between preflight and the rename is not prevented; process checks narrow the window but do not close it. Staging closes the *substitution* race (the exact object moves or nothing moves), not the *in-use* race.
- `trashItem` is a Foundation API without a descriptor form; the staged object is identity-checked before and after, but its Trash destination path is chosen by the system.
- There is no claim about coordination with Xcode or `simctl` themselves.
- Descriptor-based staging and identity checks do not show that an external build has stopped using the directory (Q-052). Same-user malicious code can interfere between the last check and `trashItem`; the result identity check detects it afterwards, it does not prevent it.
- The Trash lookup reads only the top level of the user's Trash (at most 10,000 entries) and can be refused by macOS privacy controls; the result is then `trash_unreadable` and the hold stays until the user acknowledges.

## 7. Results and history

- **Per item.** Outcome (`moved_to_trash`, `refused`, `failed`, `cancelled`, `uncertain`, `preserved`), preflight failures and an error code. `uncertain` is never reported as `failed`.
- **Size and free space.** The estimate and the free space before and after are kept apart. The observed difference is labelled as including unrelated disk activity.
- **History.** `~/Library/Application Support/Loadvian/app/cleanup-history.json`, capped at 200 entries. It holds sanitized `~/…` locations and no file contents. The scan cache (`developer-storage.json`, Caches) has the same handling. M7-B.2 (D-159): both are read through one `O_NOFOLLOW` descriptor that stops after the limit (1 MiB history, 8 MiB cache; larger files are ignored) and written as a new file created with mode 0600 (`O_CREAT|O_EXCL`), verified, then renamed into place; a failure leaves no file behind and is reported. Retained metadata is unchanged. Demo results are never shown on the live page.

## 8. Protocol v5

`cleanup.reserve`, `cleanup.release`, `cleanup.begin`, `cleanup.finish`, `cleanup.reconcile` and `cleanup.list` are additive v5 methods, trusted app peer only. M7-B.2 adds optional fields (`identity`, `ownerState`, `replayed`, `ledger`, `ledgerReason`) and the codes `cleanup_owner_active` and `cleanup_namespace_refused`. Errors introduced by v5 (`cleanup_reserved`, `cleanup_*`) are sent to a v2–v4 request as the retryable, decodable `server_busy` with `args.cause` (D-155). See ipc-protocol.md §10.

## 9. Efficiency

- No continuous scans or polling; the reservation check is an in-memory lookup on existing transitions and the existing 1 s tick.
- One scan at a time, at utility priority, bounded and cancellable.
- At most 8 reservations and 64 stored records; SQLite writes only on `begin`, `finish`, restart recovery and reconciliation.
- Execution runs one item at a time.
