# Storage Intelligence & Safe Cleanup (M7-B, M10)

Status: §1–§9 describe the common base (M7-B), §10 the permanent removal of build output (M10, D-241–D-247; M10-R1, D-248–D-254; M10-R2, D-255–D-256; D-257), which awaits Codex verification and Product Owner acceptance. Where they differ, §10 is current.
Decisions: D-138 to D-141; security remediation M7-B.1: D-150 to D-155 (`docs/phases/m7-b1-remediation-report.md`); targeted closure M7-B.2: D-156 to D-159 (`docs/phases/m7-b2-closure-report.md`). Cleanup execution was disabled in every production build up to 1.3.0 (D-140, D-155); since D-304 (1.4.0) it is open for the build output of one project (§10.5).

Labels: [V] verified by a test, [A] assumption, [P] proposal, [O] open.

**v1.1.0 (M7-D, D-160, D-164):** analysis and planning only: Storage Intelligence and Cleanup Planning never move or delete developer files automatically, and the release build has no execution path for them. Production cleanup execution stays disabled and compiled out of release builds; irreversible simulator deletion is unavailable; the default namespace refuses cleanup holds. TD-M7B-01/02/03 are fixed in M10; the release gate stays closed until M14 (D-243).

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

- **Where an approval comes from.** An approval (`CleanupApproval`) is granted only on the app confirmation surface (`appConfirmation`), after an explicit acknowledgement in the confirmation sheet. M10 adds a typed code on an interactive terminal (`terminalConfirmation`, D-246). The `agent` and `cli` surfaces are refused (`untrusted_surface`). No MCP tool can approve, reserve or run a cleanup. [V `CleanupExposureTests`, `CleanupReviewTests`]
- **Bound before display.** When the sheet opens, the app observes each selected target once and keeps that identity as the *reviewed* identity; the approve button stays disabled until this finished. `grant` refuses (`changed_since_review`) when the identity observed at grant time differs from the reviewed one, so a substitution while the sheet is open requires a new review. [V]
- **What it binds.** The plan id, operation, target, identity (directory: canonical path, `st_dev`/`st_ino` and the pinned DerivedData root identity; simulator: UDID, name, runtime), risk, reversibility and estimated size. Validation at consumption compares **all** of them (`scope_mismatch` for risk/reversibility/size, `identity_mismatch` for identity). [V]
- **Expiry.** The deadline is a monotonic-clock value (`CLOCK_MONOTONIC_RAW`), checked at consumption. Moving the wall clock backwards or forwards cannot extend or shorten it. Default 5 min, maximum 15 min. [V `testApprovalExpiryUsesTheMonotonicClock`]
- **Single use.** Consumed exactly once, immediately before the operation; a refused preflight does not consume it; replays are refused. Approvals live only in the app process (at most 64) and are never persisted.
- **Threat model (limit).** This binds the approval to a deliberate user action in Loadvian's own window. It is **not** a boundary against malicious code running as the same user, UI automation (Accessibility/AppleScript) or a modified app bundle: such code can already act as the user. The daemon relies on the existing peer verification (`TrustedSurfacePolicy`).

## 5. Limited execution behind a development gate

- **The gate (D-290).** `CleanupFeatureGate.mayExecute` decides for the app, the CLI and the live adapter: in a development build only inside a marked test home (§10.5, D-243); for the user's own files only when `CleanupReleaseGate.defaultNamespaceExecution` is true. It is **false**. The gate is also off in demo mode, whatever the development variable says, and the executor refuses synthetic demo targets (`DE000000-` UDIDs and the three exact fixture folder names in `DemoStorageFixture.directoryNames`) with `demo_target` even when the gate is on (D-142).
- **Release builds (D-155, changed by D-290).** The Trash mover (`DerivedDataStager`, `trashItem`), test homes and the interleaving points for tests are compiled out (`LOADVIAN_CLEANUP_DEVELOPMENT`, debug builds only). The build output remover is compiled in and unreachable while the gate is closed. No argument or environment variable opens it.

| Operation | How | Reversibility |
|---|---|---|
| Build output of one project | Permanent removal, §10 | None after the point of no return |
| DerivedData project folder (**not offered**, D-242: recommendation only) | Descriptor-based staging, then `FileManager.trashItem` on the staged object (§6) | Recoverable from Trash. Space is **not** freed until the user empties the Trash. Loadvian never empties it |
| Unavailable simulator device | **Deferred** (D-154). Planning shows the candidate; execution refuses it with `simulator_deletion_deferred`. The `simctl delete` adapter was removed | n/a |

- **Permanent deletion.** Only for build output (§10). Not offered for other folders (Q-028) nor, since M7-B.1, for simulators. There is no recursive deletion, no `rm`, no root and no shell.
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
8. **Namespace isolation (D-158).** Cleanup holds exist only in isolated `test` namespaces: the default (production) namespace refuses `cleanup.reserve` with `cleanup_namespace_refused` in every build, and the executor refuses to run unless the connected daemon reports a test namespace. A development build therefore cannot hold production builds; the existing coordination (leases, workloads, approvals) is unchanged. Since D-290 the default namespace follows the release gate, which is closed (§10.5).

Known race limitations [A]:

- Holds apply only to participating clients. A build started outside Loadvian (Xcode, a terminal) between preflight and the rename is not prevented; process checks narrow the window but do not close it. Staging closes the *substitution* race (the exact object moves or nothing moves), not the *in-use* race.
- `trashItem` is a Foundation API without a descriptor form; the staged object is identity-checked before and after, but its Trash destination path is chosen by the system.
- There is no claim about coordination with Xcode or `simctl` themselves.
- Descriptor-based staging and identity checks do not show that an external build has stopped using the directory (Q-052). Same-user malicious code can interfere between the last check and `trashItem`; the result identity check detects it afterwards, it does not prevent it.
- The Trash lookup reads only the top level of the user's Trash (at most 10,000 entries) and can be refused by macOS privacy controls; the result is then `trash_unreadable` and the hold stays until the user acknowledges.

## 7. Results and history

- **Per item.** Outcome (`moved_to_trash`, `refused`, `failed`, `cancelled`, `uncertain`, `preserved`), preflight failures and an error code. `uncertain` is never reported as `failed`.
- **Size and free space.** The estimate and the free space before and after are kept apart. The observed difference is labelled as including unrelated disk activity.
- **History.** One record per operation (§10.4). The scan cache (`developer-storage.json`, Caches) is a private file as well; a failed write is shown on the Storage page (TD-M7B-03). M7-B.2 (D-159): both are read through one `O_NOFOLLOW` descriptor that stops after the limit (1 MiB history, 8 MiB cache; larger files are ignored) and written as a new file created with mode 0600 (`O_CREAT|O_EXCL`), verified, then renamed into place; a failure leaves no file behind and is reported. Retained metadata is unchanged. Demo results are never shown on the live page.

## 8. Protocol v5

`cleanup.reserve`, `cleanup.release`, `cleanup.begin`, `cleanup.finish`, `cleanup.reconcile` and `cleanup.list` are additive v5 methods, trusted app peer only. M7-B.2 adds optional fields (`identity`, `ownerState`, `replayed`, `ledger`, `ledgerReason`) and the codes `cleanup_owner_active` and `cleanup_namespace_refused`. Errors introduced by v5 (`cleanup_reserved`, `cleanup_*`) are sent to a v2–v4 request as the retryable, decodable `server_busy` with `args.cause` (D-155). See ipc-protocol.md §10.

## 9. Efficiency

- No continuous scans or polling; the reservation check is an in-memory lookup on existing transitions and the existing 1 s tick.
- One scan at a time, at utility priority, bounded and cancellable.
- At most 8 reservations and 64 stored records; SQLite writes only on `begin`, `finish`, restart recovery and reconciliation.
- Execution runs one item at a time.

## 10. Permanent removal of build output (M10)

### 10.1 What it removes

Exactly `DerivedData/<Name>-<28 letters>/Build` of one project. `Build` may contain only `Products` and `Intermediates.noindex` (and `.DS_Store`). Anything else in it, such as `ProfileData`, a source repository, a project file, an archive, a test result, a key file, a socket or a device, refuses the whole folder. Index, logs, package checkouts, test results and `info.plist` of the project stay.

**Regenerable** means: the selected Xcode builds it again from the sources. This was verified by removing and rebuilding (§10.7). What does not come back is stated before every approval: the products in this folder and the symbols (dSYM) of its simulator builds. Symbols of a device, Mac or archive build, or in an unknown place, refuse the whole folder: they may be the only ones of a shipped version (D-298).

### 10.2 Why active use can be excluded

| Protection | What it covers |
|---|---|
| Hold of the Loadvian service | Builds and tests coordinated by Loadvian |
| Process check, twice | Xcode, `xcodebuild` and `xctest` of this user; unknown blocks |
| **Write lock of `XCBuildData/build.db`**, held from before the move until the end | Any build of this folder. The build system takes the same lock: a running build makes Loadvian refuse, and a build that starts while Loadvian holds it stops with "database is locked" |
| Atomic move out of `Build` before anything is deleted | A build that starts afterwards creates its own new `Build` |
| **Seal:** the staging folder around `Build` loses its search permission before the scan | Nothing in it can be opened by path any more; Loadvian works through descriptors it already has |
| Scan of open files, working folders and mapped files of this user's processes after the move | Debuggers, running products, editors, terminals. Any use, or a process that cannot be read to the end, puts the folder back. Calls of the macOS SDK only; what counts as complete: D-413 |

A folder without a build database in the verified format is not offered (`interlock_unavailable`).

**What is deleted.** Only entries of the approved list. After the point of no return no folder is listed again. Each file is renamed into a private folder first; the rename is atomic, so the object that is compared is the object that is unlinked. A new, replaced or changed entry stays or goes back, the removal stops, and the result is partial (`changed_during_removal`).

**Limits of these steps.** macOS cannot unlink an object by descriptor, so the last comparison and the unlink are two steps. They are safe against everything that does not work inside Loadvian's sealed folder on purpose. Not covered is a process of the same user that lifts the seal, or that kept a descriptor the scan could not see, and then:

- exchanges the object in the private folder, or writes into it, between the last comparison and the unlink;
- rewrites a file in place between the first comparison and the rename **and** restores its size and modification time (the rename sets the change time);
- exchanges an emptied folder right before `rmdir`. Only an empty folder can be lost.

A file with a second name outside keeps its contents there.

**The rest of an interrupted removal.** The approved list is stored before anything changes and is checked against the approved digest. `finish` deletes only what is still an unchanged entry of it, at its approved path. Added, moved, renamed, replaced or changed entries stay, whatever their dates say. This is deliberately strict: an approved file whose change time moved (unlocked, permissions changed, another hard link removed) also stays and has to be looked at by the user. Without a valid list nothing more is deleted. The list protects against mistakes and other programs, not against a process of the same user that rewrites both the record and the list on purpose. For the one entry that was in Loadvian's private folder when it was interrupted, the change time can only be compared with that folder's modification time, which such a process could set as well.

**Limits of the lock.** (1) The first moments of a build, before it opens the database, are not covered by the lock. If the move falls into them, that build can fail and has to be started again; no source or result outside `Build` is affected. (2) Processes of other users are not visible without elevated rights. (3) A process of the same user that works against Loadvian on purpose is outside the threat model (§4).

### 10.3 Sequence

1. Scan, plan, preview. Nothing is selected.
2. Approval, bound to plan, folder identities (root, project, `Build`), the digest of all contents and the Xcode build; single use, 5 minutes.
3. Hold in the service, everything observed again, approval consumed, record written, operation started.
4. Lock, process check, contents compared, approved list stored (`manifest_failed` refuses). Then the first change: move to `.loadvian-cleanup/<id>/Build` on the same volume, seal, scan of open files, contents compared again. **Any difference or doubt puts the folder back.** If a new `Build` exists by then, the old one is kept in staging and reported (`preserved`); nothing is overwritten.
5. Record "deletion starts" durably, rename to `<id>.removing`, delete the approved entries one by one, relative to descriptors, without following links or leaving the volume.
6. Record the result, end the hold.

### 10.4 Results, record and recovery

- Every result separates deleted, failed and skipped entries, the logical size, the allocated size and the observed change of free space on the volume that holds the DerivedData root. Folder and volume identity are read with the value; if they differ, or one reading is missing, the change is unknown. The last one includes everything else that happened on the disk; a clone, a snapshot or a second hard link can make it smaller. Hard-linked files are never counted as gain.
- `~/Library/Application Support/Loadvian/cleanup/<id>.json` (in the test home while the gate is closed): 0600, no file names from inside the folder, but the path of the project folder. **No record and no list is ever removed automatically (D-257); see §10.10.** When the folder reaches its budget of 512 MB, or its size cannot be read, a new cleanup is refused (`journal_budget_exceeded`) before anything changes. `recover`, `verify` and `finish` of earlier operations still work. Nothing is sent anywhere.
- `<id>.manifest` next to it: the approved list, 0600. It does contain relative file names, and stays after the operation is resolved until the user removes it (§10.10). A folder whose list would exceed 256 MB is refused.
- `cleanup verify <id>` compares the record with the disk.

| Interrupted | Afterwards |
|---|---|
| Before the move | Nothing changed |
| After the move, before the point of no return | Recovery puts the folder back, if its name is free and the project folder is the approved one. Another project folder with the name gets nothing; the hold stays (`project_changed`) |
| During the deletion | `partially_deleted`; counts are unknown, not 0. The rest stays in staging, out of the way of builds, until the user approves its deletion (`cleanup finish`). Only the recorded folder and only approved entries are accepted; anything else is left alone |
| Approved list missing or damaged | `finish` refuses; `recover` and `verify` still work; the rest stays for the user |
| During `finish`, at any point | Recovery brings both records to the same state; running it again changes nothing |
| Another Loadvian process still works on it | `operation_running`; nothing is touched |
| Service restarted | The hold stays until the outcome is established. The owner has to say that it ended before anything is released (TD-M7B-01) |
| Service cannot write | The report is kept and sent again (TD-M7B-02) |

There is no rollback after the point of no return, and none is claimed.

### 10.5 Gate

One constant, `CleanupReleaseGate.defaultNamespaceExecution` in `IPCKit`, is the release gate for service, app and CLI (D-290). It was opened by the Product Owner for 1.4.0 (D-304). Package caches have a list of their own, `CleanupReleaseGate.packageCaches`: Composer and SwiftPM are in it since D-417 (1.5.0), npm, pip, uv and Yarn 1 are not. Open means:

- the service grants `delete_build_products` in the default namespace, and `clean_package_cache` for the tools in the list, and refuses every other cleanup operation there;
- it does so only for the app and the CLI of its own installation (verified executable path and process), so a development build can never hold or delete production work;
- the client uses the service that belongs to the files: the default service, which says that it grants cleanup (`executionAvailable` in `cleanup.list`), for the user's own files, and the isolated one for a test home. Never crosswise.

Tests do not use it. They need a development build and a **marked test home**: a folder of the same user with the file `.loadvian-cleanup-test-home`, which is no user's home and contains none, and an isolated test-namespace service. CLI: `--test-home <dir> --socket <path>`. App: `LOADVIAN_DEV_CLEANUP_EXECUTION=1` and `LOADVIAN_DEV_CLEANUP_HOME=<dir>`; it then scans that folder and uses `<dir>/run/loadviand.sock`.

**One real folder (D-296).** `--pilot-folder <DerivedData folder>` together with `--test-home <dir>`, in a development build only, runs `preview`, `run`, `history`, `verify`, `recover` and `finish` on exactly this folder of the user's own DerivedData. Service, socket (`<dir>/run/loadviand.sock`) and records belong to the test home. Every other folder and every other command is refused, by the command and again by the adapter that deletes. It does not use the release gate. Each real folder needs the PO's approval of that folder (V-2601) and the typed code on an interactive terminal. The isolated service does not know what the installed service holds, so `run`, `recover` and `finish` work only while the installed service does not run, and keep it from starting until they end, by holding its instance lock (D-297). `preview` takes that lock for a moment as well and shows the state.

### 10.6 Categories

| Category | State | Reason |
|---|---|---|
| Build output of one project | **Executable** (gate §10.5) | Regeneration and lock verified, Xcode 27.3 (27C47) |
| Whole DerivedData project folder | Recommendation | Index and package checkouts have no lock |
| Index, module, compilation and SDK caches | Read-only | Shared between projects or used by running tools; no proof of inactivity |
| Simulator caches | Protected | Removing the shared system cache multiplies the memory of simulators (`storage-safety.md` §5) |
| SwiftUI preview devices, XCTest clones | Read-only | They are simulators; deletion is deferred (D-154) |
| Package caches of Composer and SwiftPM | **Executable** (own switch each, D-410, open since D-417) | Emptied by the tool's own command on one approved folder; passed on real caches with kept evidence (V-4007) |
| Package caches of npm, Yarn 1, pip, uv | **Implemented, not released**: switches closed | npm: V-4007 blocked, no lock (TD-4005, TD-4017). pip: TD-4011. uv: TD-4009, never run on a real cache. Yarn 1: never run on a real cache. Released only with evidence, a review and the PO's approval for that tool |
| Caches of Homebrew and pnpm | Measured, command to copy | No exact preview (D-402) |
| Cache of Yarn 2 and later | Protected | Projects can read packages from it |
| Xcode and CoreSimulator logs, device support, test results | Read-only | Not regenerable, or a download, or evidence |
| Claude Code, Cursor and Codex caches | Protected | No verified rule for any provider version (D-185); a new version never inherits one |
| Archives, runtimes, simulators, repositories, SDKs, dependencies | Never | Out of scope |

### 10.7 Physical evidence (2026-12-23)

M10 (`e523c77`); the repetition with the M10-R1 source is in §10.8.

Synthetic Xcode project in a marked test home, isolated service, development build, Xcode 27.3 (27C47), macOS 27.3. No file of the user was involved.

| Check | Result |
|---|---|
| Lock: running build → Loadvian refuses; Loadvian holds → `xcodebuild` ends with "database is locked"; moved away → new build succeeds | Passed |
| Without a terminal, and with a wrong code | Refused, nothing changed |
| Removal of a real build output | 57 entries, 168.9 MB logical, 169 MB allocated; `df` before/after: 168,939,520 bytes more free |
| Everything else in the project folder | Identical checksums |
| Rebuild afterwards | Succeeded, 165,012 KiB (before: 165,068 KiB), product runs |
| 60,000 more files; CLI killed during the deletion, then the service killed | Hold survived as `uncertain`, store closed to older versions (`user_version` 7); `recover` settled it as partly deleted with 53,267 files left, store open again (6) |
| `finish` after a new approval | 53,338 entries, 303.1 MB allocated; 320.8 MB observed on the disk |

The last line shows why the observed value is reported separately: other activity on the disk is part of it.

### 10.8 Repetition with M10-R1 (2026-12-23)

Source `16560eb`, same setting as §10.7.

| Check | Result |
|---|---|
| Removal | 57 entries, 169 MB allocated, 168.9 MB observed; `df` 169,177,088 bytes; everything else in the project folder identical |
| Rebuild | Succeeded (165,012 KiB), product runs |
| CLI killed during the deletion (60,035 files), then the service | Staging folder still sealed (`r--------`); `recover` settled it, 55,438 files left; a second `recover` settled nothing and left the same 55,438 |
| Another `Build` folder under the same name | `finish` refused with `identity_changed`, the foreign file is unchanged |
| CLI killed during `finish`, then the service | `recover` settled it, 50,692 files left; a second `recover` changed nothing |
| `finish` after a new approval | 50,761 entries, 292.5 MB allocated, 311.7 MB observed; a further `finish` has nothing to do; `verify` agrees; no hold left, store open (`user_version` 6) |
| Rebuild | Succeeded, product runs |

Not checked physically: a DerivedData root on a separately mounted disk. The measurement was compared between two real volumes of the Mac in a test (`testFreeSpaceIsOnlyComparedOnTheSameVolume`).

### 10.9 Repetition with M10-R2 (2026-12-23)

Same setting as §10.7; only the changed behavior.

| Check | Result |
|---|---|
| CLI killed during the deletion (30,035 files), then the service | Stored list (3.2 MB) matches the approved digest; `recover` settled it, 25,518 files left; a second one changed nothing |
| List taken away | `finish` refused with `manifest_missing`, 25,518 files left |
| File born 2020 moved into the rest, 200 newer records, CLI killed during `finish`, then the service | First record and list kept; `recover` twice: 21,378 files left, unchanged |
| `finish` after a new approval | 21,416 approved entries removed; only the foreign file is left, unchanged; a further `finish` refused with `unexpected_content` |
| Foreign file taken out, `finish` | Rest removed; the resolved old records and the list were dropped, 200 records left; no hold, store open (`user_version` 6) |
| Rebuild | Succeeded (165,012 KiB), product runs |

Afterwards only two messages of the CLI were changed.

### 10.10 Removing records (D-292)

Only the user starts it: `loadvian cleanup prune` (lists of file names), `cleanup prune --all` (history as well), or "Remove old records" under the cleanup history in the app. Number and size are shown first. It removes Loadvian's own files only.

- **May go:** an operation that is finished with a known result, left nothing, has no entry in staging, and whose project folder has no held and no unfinished operation. The list goes before the record, so an interruption never leaves a list that nothing refers to.
- **Stays:** everything else, and anything unknown. One unreadable record, an unreadable service ledger or no answer from the service stops the whole removal. Operations with the result `uncertain` or `preserved` keep their records.
- **Never next to a cleanup.** Every cleanup and every recovery holds a shared lock on the records folder (`.lock`) from before the first record until after the last; removal needs it exclusively and asks the service again under it. The lock ends with the process.
- What the user approved is an upper limit: something that became needed meanwhile is taken out, nothing is added.

### 10.11 Projects in use (D-291)

The latest of Xcode's `LastAccessedDate` and the newest change in the project folder counts. Within 14 days the project is `recent`; without Xcode's date, or without a complete measurement, it is `unknown`. Both can be chosen by hand and carry a warning. Only `unused` projects may ever be proposed (`CleanupCandidate.isSuggested`, §10.13). The one-hour protection stays a hard block.

**Read again before anything changes (D-294, closes TD-3103).** The scan only decides what is shown. The use is read again when the confirmation opens, at approval, in the preflight and, under the lock of the build database, right before the first change:

| State at that moment | Result |
|---|---|
| Used within the last hour | Refused (`project_active`) |
| Used after the moment the user saw in the confirmation | Refused (`project_used_since_review`), review again |
| Unreadable or not completely measured | Refused (`project_use_unknown`) |
| Unchanged | Continues |

### 10.12 Physical evidence of M15-B (2026-12-24)

Synthetic Xcode project in a marked test home, isolated service, development build, Xcode 27.3 (27C47), macOS 27.3.1. No file of the user was involved.

| Check | Result |
|---|---|
| Real build output removed by the CLI after the typed code | 83 entries, 909 KB on disk; all other files of the project identical (checksums); rebuild succeeded, product runs |
| Another build running on the Mac (`swift test`) | Refused (`possible active build`), nothing changed |
| CLI of another folder against this service | Refused; retention answers `holds_unknown` |
| App, EN and TR: selection, details, approval, cancel, result, history | Passed. The 14-day warning appears for a project used 5 days ago, not for one used 20 days ago |
| App killed during a deletion of 40,058 files; CLI killed in the same way | Next start of the app: "Unfinished deletion" with the size of the rest; after a new approval the rest was deleted and the hold released |
| Remove old records while a leftover was open | Four settled records removed; record and list of the open one stayed, and it could be finished |

Found and fixed: the result was not shown on the page where the approval was given, and the deleted item was still offered there; a known leftover was also listed as "not deleted, kept"; result and history were hidden until a scan.

### 10.13 Smart Optimize (D-295)

`SpaceGoalPlanner.plan(review, goal:, now:)` is pure: no files, no clock, no service, no authority. The same review, goal and time always give the same plan. App (Storage, "Smart Optimize") and `loadvian cleanup goal <size>|recommended` use it.

| Rule | Value |
|---|---|
| Candidates | Potentially eligible, with an executor, unused for 14 days, size known, scan not older than 6 hours |
| Recommended | All of them that free at least 100 MB |
| Goal | Lowest recreation cost first, then longest unused, then larger; a single smaller sufficient item is preferred over overshooting; picks that are not needed are dropped |
| Goal out of reach | Everything suitable is proposed and the plan says `below_goal`; no rule is relaxed |
| By hand only, with a reason | Recently used, use unknown, old measurement, little to gain, not needed |
| Never | Protected, active, insufficient evidence, needs review, no executor, loses data, size unknown |

A project appears once: its folder is left out when its build output is listed. The confirmation lists every selected item and each one gets its own approval. The run stops when the volume shows the goal; the remaining approvals end as `goal_reached`.

**Result.** Four numbers are never put in place of each other: estimate before, removed size on disk, observed change of the free space, goal. The change is compared with the removed size with a tolerance of 10 %: consistent, less (snapshots or clones still hold the data, or something wrote meanwhile), more (something else freed space), or unavailable.

### 10.14 Physical evidence of M15-C (2026-12-24)

Development build, isolated service, macOS 27.3.1, Xcode 27.3 (27C47). The "user home" of the first three rows was a synthetic folder.

| Check | Result |
|---|---|
| Trial path: `run` for the named folder after the typed code | 302 files, 230.7 MB on disk removed; the other 308 files, including a second project, identical (SHA-256); free space +234.6 MB observed; record in the test home |
| Trial path: other folder, no test home, no terminal, no trial option | Refused (`pilot_folder_only`, `usage`, `confirmation_required`, `production_execution_locked`), nothing changed |
| `cleanup goal` while the gate is closed | Plan only, says that nothing can be removed |
| Metadata scan of the real host, one time, approved by the PO | 7.9 s, peak 13 MB; every listed root complete; nothing changed; the installed service was not contacted |
| Trial `preview` of two real folders | Contents could be read completely; nothing changed |
| V-2601, removal on a real folder | **Passed 2026-12-24**, §10.16 |

The screens were checked with synthetic data in EN and TR, light and dark, also in a small window. A run started from the Smart Optimize page of the app was not executed by hand (V-3103); its approval and execution code is the one of V-2602 and of the tests.

### 10.15 Smart Optimize by hand (V-3103, 2026-12-24)

App and service of one development bundle, marked test home, three synthetic projects, Xcode 27.3 (27C47). No file of the user was involved.

| Check | Result |
|---|---|
| Projects without Xcode's own use date | Not suggested ("last use unknown") |
| Goal 5 GB | Only the 5.53 GB project suggested; the 423 MB one "not needed for the goal"; the one used 5 days ago with a warning |
| App and service of different installations | Both items refused, nothing deleted |
| Run with a second project added by hand | First project removed: 15,008 entries, 5.53 GB; free space +5.54 GB; goal reached; the second one left untouched |
| Everything outside `Build` | 13 of 13 files identical (checksums) |
| Memory warning before the scan | Scan refused until the service's cooldown ended |

### 10.16 First cleanup of a real project folder (V-2601, 2026-12-24)

One project folder of the reference Mac, approved by the Product Owner for exactly this folder ("Project A"; its name is not recorded here). Trial path `--pilot-folder` (D-296): development build of `f8ea83c`, isolated service in the test namespace, cleanup gate closed. The Product Owner typed the confirmation code himself in his own terminal. Xcode 27.3 (27C47), not running; the installed Loadvian service not running.

| Check | Result |
|---|---|
| Preview | 892 files, 137 folders, 0 links; 347.9 MB logical, 350.3 MB on disk; symbols of simulator builds only; "used in the last 14 days" shown (last use 13 days and 10 hours before) |
| Memory pressure at warning | Two attempts refused with `unsafe_conditions`, nothing deleted; the run started only after the pressure was normal again |
| Run | 1,030 entries removed, 0 failed, 0 skipped; 347.9 MB logical, 350.3 MB on disk, equal to the preview; free space of the disk +349.8 MB observed |
| `cleanup verify` | Record `deleted`, phase `finished`, folder absent, no leftover: the disk agrees with the record |
| `cleanup recover` | Nothing open |
| Everything else in the project folder (index, logs, package checkouts, test results, `info.plist`) | 2,389 of 2,389 files identical (SHA-256); size, time and mode of every entry unchanged except the time of the project folder itself |
| The other 13 entries of `DerivedData` | Unchanged |
| Source repository of the project | `git status` and `HEAD` unchanged |
| Rebuild | `xcodebuild build`, Debug, generic simulator destination, `-jobs 2`, no signing: succeeded in 27 s; `Build` exists again with 720 files, 256 MB (the deleted folder also held a Release build) |

Observations:
- Loadvian's empty staging folder `DerivedData/.loadvian-cleanup` (mode 0700) stays after the run.
- `cleanup verify <id>` without `--pilot-folder` looks in the test home and answers "the folder could not be read"; with the option it answers as above. This concerns the trial path only.
- One run on one project and one Xcode build; it is not evidence for other Xcode versions (V-2603).
- No simulator was used.

### 10.17 One history of every operation (D-441)

`loadvian cleanup history` and "Cleanup history" in the app read the same list (`OperationHistory`), made from three folders of records in `~/Library/Application Support/Loadvian/`:

| Records | Operations | Written by |
|---|---|---|
| `cleanup` | DerivedData, unavailable simulators, package caches | unchanged since 1.4.0 |
| `artifact-operations` | build output inside projects | since rc.2 with one run per attempt: start, end, result, deleted size, free space before and after |
| `maintenance-operations` | reset, runtime removal | new in rc.2 |

- **Before anything irreversible** the record is on the disk; if it cannot be written, nothing starts (`journal_failed`). **After it** the result is written first and the service is told second. If the result cannot be written, the service is told `uncertain`: the hold stays and `cleanup recover` settles it.
- **Results** are kept apart: `deleted`, `reset`, `removed`, `refused`, `failed`, `partially_deleted`, `preserved`, `uncertain`, `no_result` (still running, or interrupted), `result_not_recorded` (a record of rc.1, which had no result, time or size; only the date of its file is shown, named as such). A result that recovery finds later carries `settledAt` and no end time.
- **Sizes** are four separate facts: approved, deleted, reported by Xcode, change of the free space. Nothing is filled in: a reset and a runtime removal never show a deleted size.
- **"No cleanup is recorded."** appears only when all three folders could be read and are empty. Unreadable records, lists without a record and unreadable folders are counted, and the history says that it is not complete.
- `cleanup verify <id>` knows every kind. It never confirms a reset, because nobody can tell from outside.
- The records are evidence, not authority: no approval, hold or gate reads the history.

Limits: resets and runtime removals made with rc.1 or older left no record and are not shown. A reset whose end is unknown keeps `uncertain` or `no_result` after the user releases it. `cleanup prune` removes records of the first folder only (TD-4034).

## 11. Build output inside projects (M21-F, D-430)

**Open for the candidate of 1.6.0 (D-438).** `CleanupReleaseGate.developerArtifacts` names `swiftpm_build` and `xcode_build`, each on its own evidence from one real project (V-4010, `docs/phases/m21-validation-plans.md`). A kind that is not named is only listed: `--remove` and `--finish` answer `not_released`, and the app shows no button.

| Kind | Recognized by (all of it) | Removed folder | Keeps the tool out |
|---|---|---|---|
| `xcode_build` | an Xcode project or package; a folder in it with an `info.plist` whose `WorkspacePath` lies in the project, and `Build/Intermediates.noindex/XCBuildData/build.db` | its `Build` | the lock of the build database, as in §10.2 |
| `swiftpm_build` | `Package.swift`, `.build/workspace-state.json` of SwiftPM | `.build/out` or `.build/<triple>`, never `.build` | `flock` on the lock file SwiftPM keeps for this `.build` in the user's temporary folder (never created by Loadvian, except behind the closed gate of D-455), and a process number in `.build/.lock` must be of no living process. Proved on 2026-12-25: a real `swift build` waited while the lock was held |
| `next_build` | `package.json` that depends on `next`; `.next` with `server`, `static` and a `build-manifest.json` of Next.js | `.next` | the atomic move, see "Next.js" below. A version of Next.js without its own lock file is refused (`interlock_unavailable`) |
| `build_copy` | the marker of `docs/milestone-closing.md` §5 | shown only | – |

A name, or a line in `.gitignore`, proves nothing.

**What refuses:** a file or folder on the first level that the tool does not write; anywhere inside: repositories, Xcode projects, archives and test results, `.env` files, SSH keys, and files ending in `.p12 .p8 .pem .key .pfx .p7b .jks .keystore .keychain-db .mobileprovision .provisionprofile .ppk .gpg .asc .kdbx` (keys), `.sqlite .sqlite3 .sql .dump .bak .backup .patch .diff` (data), `.pages .numbers .key .doc .docx .xls .xlsx .ppt .pptx .rtf .rtfd .odt .ods .psd .sketch .fig` (documents). **Other names do not refuse, also not `.txt`, `.md` or `.pdf`:** build tools write or copy them. Installers, `standalone` output and debug symbols refuse; replaceable are only symbols of a simulator build (Xcode) and of a debug build (SwiftPM); tracked by git, or git not provably read (missing, locked or split index, wrong or absent SHA-1, unknown extension, a name that is no text); a git index that changed after the approval; a change within the last hour; a program with a file open in the project or working in it; an unknown process state; another volume, a link, another owner; more entries than the limit.

**Sequence:** review → single-use approval bound to the digest of path, identities, project file and complete contents → hold of the daemon (`delete_developer_artifact`; excludes builds) → record → the whole review again → sealed move into `.loadvian-cleanup` beside the folder → second check of contents and use → deletion from the approved list → read back → free space before and after. An interruption is settled from Loadvian's own record; without it nothing is touched. Memory pressure must be normal.

**Next.js (D-436).** Next.js 16 locks `.next/lock` or `.next/dev/lock` with `flock` while it builds or serves for development, and deletes the file afterwards. Loadvian reads whether the installed version does so (`next.config.*` must not mention `lockDistDir`), and never creates such a file. The folder is moved away in one atomic step and sealed. Then Next's locks, running programs of this project and open files are checked there. A build that began before the move is found and the folder goes back; one that begins after it makes its own `.next`, which Loadvian never touches (`preserved` when the old one cannot go back). Not seen: a custom server that shows the project neither in its arguments nor in its working folder nor in open files; it loses output that can be built again.

**Interruption (D-436).** `loadvian cleanup recover` and the app settle these operations in the same pass as every other cleanup (`CleanupReconciler`):

| Ended | Result |
|---|---|
| before the move | nothing happened, the hold ends |
| after the move, before the point of no return | the complete folder goes back; if a build made a new one meanwhile, it stays in `.loadvian-cleanup` and is shown |
| during the deletion | the rest is shown (`artifacts --leftovers`, Storage page); it is deleted only with a new approval, and only entries of the first one |
| after the last file | deleted, the hold ends |
| no record, another folder, or not readable | stays open; the user looks and releases it |

After the deletion has begun there is no way back.

**`next_build` is closed (D-439):** the independent review of 1.6.0 (F-1) removed `.next` under a server written by hand that was started from another folder with a relative path, or through a symbolic link. The real trial V-4010 did not show this. The kind is shown only, until the arguments are compared as real paths and that change is reviewed (TD-4029).

## 12. Additions of the Product Completion Sprint (not accepted)

- **Parts of a Swift build** (D-447): when `.build/out` holds release symbols, `Intermediates.noindex`, `ModuleCache.noindex` and `Products/Debug` are separate targets with the same checks, approval, staging and record.
- **`node_modules`** (D-446, closed): recognized and judged; reasons `not_reproducible`, `modified_files`, `project_active`. `artifacts --deep` (D-455, closed) replaces only `project_active` by a check of use at this moment.
- **Stored look** (D-445): shown with its age; no approval can be made from it.
- **Git worktrees** (D-449) and **temporary work of AI tools** (D-450): Loadvian deletes neither.
