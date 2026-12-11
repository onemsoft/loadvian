# M7-B independent security review: scope

Status: **open**. Requested by the Product Owner on 2026-12-11. Production cleanup execution stays disabled until this review is done and the PO accepts it (D-140).

Nothing in this document claims that a risk is resolved. Each item is labelled:

- **implemented**: there is code for it.
- **tested**: a named test covers it.
- **open**: not verified, or a known gap.

## 1. Baseline

| Item | Value |
|---|---|
| Repository / branch | local `v1.1/m7-b-storage-cleanup` (not pushed) |
| Code baseline | `be96da388dd63cab166ae5cc180c48f7d89e4ec1` (M7-B) |
| Branch head | `d86c8ad68fa994e0a29a526cc330599ccc62866f` (docs merge of `75745ab`; no Swift changes) |
| Diff to review | `git diff 49796ed..be96da3 -- Sources Package.swift Tests` (49796ed = M7-A closure) |
| Toolchain | Swift 6, macOS 26+ target, reference host macOS 27.2 (Darwin 27.2.0) |

Reviewer constraints:

- Do not run a real cleanup, `simctl delete`, `trashItem` or a real-host detailed scan.
- Use the mocks in `Tests/SRMAppCoreTests/CleanupExecutorTests.swift`, or a `--test-namespace` daemon with `synthetic-` fixtures.

## 2. Files in scope

| Area | Files |
|---|---|
| Review and authorization (pure) | `Sources/StorageKit/CleanupReview.swift`, `Sources/StorageKit/CleanupAuthorization.swift` (`CleanupApprovalBook`, `CleanupPreflight`, `DerivedDataPathGuard`) |
| Executor and gate | `Sources/SRMAppCore/CleanupExecution.swift` (`CleanupFeatureGate`, `SimctlDeleteCommand`, `CleanupExecutor`, `LiveCleanupSystem`, `DaemonCleanupCoordination`) |
| Demo isolation | `Sources/SRMAppCore/DemoStorage.swift`, `Sources/SRMApp/AppModel+Cleanup.swift` |
| UI approval surface | `Sources/SRMApp/StorageView.swift` (`ConfirmCleanupSheet`), `Sources/SRMApp/AppModel+Cleanup.swift` |
| Daemon reservations | `Sources/SRMDaemon/CleanupReservations.swift`, `Sources/SRMDaemon/RequestRouter.swift` (reservation gate before the session check, `device.power`, `cleanup.reserve/release`, `requireAppSurface`), `Sources/SRMDaemon/DaemonServer.swift` |
| Protocol | `Sources/IPCKit/CleanupMessages.swift`, `Sources/IPCKit/Protocol.swift` (v5) |
| Build gate | `Package.swift` (`LOADVIAN_CLEANUP_EXECUTION` only for `.debug`) |
| Exposure | `Tests/SRMMCPTests/CapabilitiesTests.swift` (`CleanupExposureTests`) |
| Docs | `docs/storage-cleanup.md`, `docs/ipc-protocol.md` §10, D-138–D-142 |

## 3. Review focus and open questions

### 3.1 Trusted approval scope and replay protection

- **Implemented and tested** (`CleanupReviewTests`):
  - Approvals are granted only from the app confirmation sheet after the explicit acknowledgement.
  - Each approval is bound to plan id, operation, target, identity, risk and estimate. It expires after 5 min by default (15 min at most).
  - Each approval is single use and is consumed right before the operation.
  - Replayed, stale and mismatched approvals are refused.
- **Open questions:**
  - Approvals are in-process only. Can any other in-process path (menu bar extra, notifications, URL handlers) reach `grant`?
  - Is the acknowledgement toggle plus the sheet button enough of a "trusted surface" against synthetic UI events (Accessibility or AppleScript automation of the app)? The daemon checks the peer executable for reservations, but the approval itself is UI-only.
  - Wall-clock expiry uses `now.wallClock`. Check the effect of clock changes during the window.

### 3.2 Cleanup reservation expiry and daemon restart

- **Implemented:**
  - Reservations are in memory: at most 8, with a TTL of 120 s or less on the monotonic clock.
  - A held reservation blocks `workload.submit`/`workload.start` (DerivedData) and `device.power` for the reserved device.
- **Tested** (`CleanupReservationTests`).
- **Open:**
  - A daemon restart drops all reservations. The executor does not re-verify that its reservation still exists (`reservationHeld: true` is asserted, not observed), and `release` failures are ignored.
  - `SimctlDeleteCommand` has a 120 s timeout, equal to the reservation TTL. The reservation also covers the lookup before the delete. A slow `simctl delete` can outlive its reservation.
  - Should the executor renew the reservation, use a shorter command timeout, or check that the reservation is still held right before the operation?

### 3.3 Filesystem identity and TOCTOU

- **Implemented:**
  - `DerivedDataPathGuard` accepts only a direct child of the canonical DerivedData root with an Xcode project-directory name.
  - It resolves the path with `lstat` + `realpath` and records `st_dev`/`st_ino`.
  - The path and identity are re-observed right before the operation and must match the approval.
- **Open:**
  - `FileManager.trashItem(at:)` is path-based. A rename or symlink swap between the last observation and `trashItem` is not excluded.
  - The guard does not open the directory with `O_NOFOLLOW_ANY` and operate on a descriptor.
  - Assess whether a same-user attacker or Xcode itself can exploit this window. Assess whether a descriptor-based check (or `renameatx_np` into a private staging folder first) is needed.

### 3.4 External Xcode and simulator races

- **Implemented:**
  - Before each item, these are checked: host activity (xcodebuild/XCTest), running Loadvian workloads, memory pressure, simulator state (shutdown) and availability (unavailable).
  - Any uncertainty blocks the item.
- **Known limitation:**
  - Tools outside Loadvian (Xcode GUI, a plain `xcodebuild`, another `simctl`) are not held back by a reservation.
  - The checks are not atomic with the operation. This is documented, not resolved.
- **Open:** Is the remaining window acceptable for DerivedData moves to the Trash (recoverable) but not for `simctl delete` (irreversible)?

### 3.5 Pinned and leased device protection

- **Implemented:**
  - Pinned UDIDs are local and checked in review and preflight.
  - Leased and managed devices are refused at reserve time and again in preflight.
- **Tested.**
- **Open:**
  - `lease.acquire` and pool enrollment are **not** blocked by a held simulator reservation. The design relies on reservations being refused for managed devices, and on the preflight re-check before `simctl delete`.
  - Check the window between `facts()` and `simctl delete`.
  - Pins live in app `UserDefaults`. Are they case-normalized everywhere? They are uppercased in the app.

### 3.6 Protocol v4/v5 compatibility and upgrade

- **Implemented:**
  - `cleanup.reserve`/`cleanup.release` require v5.
  - A v4 daemon answers `unknown_method` or `method_requires_newer_protocol`. The executor maps any failure to "no reservation" and refuses the item.
- **Tested:** method surface and version negotiation (`IPCKitTests`, `ConnectionLogicTests`).
- **Open:**
  - No end-to-end test runs a v5 app against a v4 production daemon (v1.0.0).
  - Confirm the mixed-version upgrade path, an old app with a new daemon, and that `cleanup_reserved` errors do not break v4 clients that call `workload.submit`.

### 3.7 Production feature-gate enforcement

- **Implemented:**
  - Compile-time `LOADVIAN_CLEANUP_EXECUTION` is defined only for `.debug` in `Package.swift`.
  - The runtime variable `LOADVIAN_DEV_CLEANUP_EXECUTION=1` is also required.
  - The gate is false in demo mode.
  - The executor checks `gateEnabled` per item before reserving.
- **Tested:** gate off means nothing is touched.
- **Open:**
  - Verify the release build (`scripts/release/package-release.sh`, `-c release`) contains no reachable execution path. For example, confirm `LiveCleanupSystem.moveToTrash` and `deleteSimulator` are still compiled but are unreachable with `compiledIn == false`.
  - Decide whether they should be compiled out.

### 3.8 Demo isolation (D-142)

- **Implemented and tested:**
  - Demo mode shows only `DemoStorageFixture`.
  - The gate is false in demo even with the development variable set.
  - The executor refuses `DE000000-` UDIDs and `Demo*` DerivedData folders with `demo_target` even when the gate is on.
- **Open:**
  - `isSynthetic` is name-based. A real DerivedData folder whose name starts with `Demo` would also be refused. That is fail-safe, but confirm it is acceptable.
  - Confirm no demo path can reach `DaemonCleanupCoordination` for the production socket.

### 3.9 Cancellation and partial failure

- **Implemented:**
  - Items run sequentially, and cancellation is checked between items.
  - Each item releases its reservation on every path.
  - Each item gets its own result (`refused`, `failed`, `uncertain`, `movedToTrash`, `deleted`) and is written to bounded local history.
- **Tested** (`CleanupExecutorTests`: partial failure and cancellation).
- **Open:**
  - Cancellation does not interrupt a running `simctl delete` or `trashItem`.
  - Check how `uncertain` outcomes are presented, and that no retry happens automatically.

## 4. Evidence available

Focused tests run on 2026-12-11 with `-j 2` at normal memory pressure:

- the six affected test targets: 322 passed, 5 opt-in performance tests skipped;
- after the closure: `StorageDashboardTests` 5/5, `CleanupExecutorTests` 9/9, `LocalizationCatalogTests` 4/4.

No real cleanup was ever executed on any host. `trashItem` and `simctl delete` have only been exercised through mocks.
