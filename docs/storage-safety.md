# Storage Safety

Status: Phase 00-A revision (review findings R-008, R-010), updated in Phase 03. **No cleanup is performed in Phases 00–03.** Phase 03 implements the read-only parts (measurement, attribution, protection, non-executable plans): see `storage-intelligence.md`, `storage-measurement-methodology.md`, `storage-attribution.md`, `cleanup-planning.md`. Locations are listed in `technical-feasibility.md` §2.

## 1. Measurement fields (R-008)

Each item and category carries five separate fields. Unknown values stay `unknown`; they are never shown as 0.

| Field | Meaning | Source |
|---|---|---|
| `logicalBytes` | Sum of file lengths | `URLResourceKey.totalFileSizeKey` / `fileSizeKey` |
| `allocatedBytes` | Blocks allocated, counting APFS clones fully for each reference; sparse files by allocated blocks | `totalFileAllocatedSizeKey`; `du -skx` reports this (not logical size) |
| `privateBytes` | Bytes not shared with any other file (APFS), where the volume supports it | `getattrlist(ATTR_CMNEXT_PRIVATESIZE)`; otherwise `unknown` |
| `estimatedReclaimable` | An **upper bound** (allocated bytes) with caveat codes; no lower bound is claimed (R-015, D-048): private size is a separate observation, not a guaranteed minimum | Derived; labelled "estimate"; `unavailable` when no defensible bound exists |
| `observedFreeDelta` | Change in volume free space measured before/after an operation | `volumeAvailableCapacity`; always `unsupported` in Phase 03 (no operation runs) |

Rules:
- APFS private size alone is not "exact reclaimable space": snapshots, hard links, open file handles, purgeable caches and concurrent writes all change the outcome.
- `observedFreeDelta` is an observation, not proof of what one operation freed; other processes write at the same time. It is reported with timestamps and labelled "observed".

## 2. Reversible vs permanent operations (R-010)

| Operation | Reversible? | Disk space |
|---|---|---|
| Move to Trash (`FileManager.trashItem`) | Yes, until the user empties Trash | **Usually none**: Trash is on the same volume, blocks remain allocated. Never reported as reclaimed |
| Permanent delete (`unlinkat`) | No | Freed when no clone, hard link, snapshot or open handle still references the blocks |
| `simctl delete <udid>` | No | As permanent delete |
| `simctl erase <udid>` | No (data lost; device remains) | Device data freed; device skeleton remains |
| `simctl runtime delete` | No (re-download needed) | Runtime image freed |
| Emptying the user's Trash | — | **Never done by the tool** |

UI and reports must use different wording: "Moved to Trash (no space reclaimed yet)" vs "Permanently deleted (observed free-space change: X)".

## 3. Core rules

1. Preview first: every cleanup is a `CleanupPlan` (items, all five fields, reasons, risks, reversibility, recovery path).
2. Execution requires a single-use approval token from the trusted approval surface (`security-model.md` §2). Until that exists, cleanup execution is disabled.
3. Re-validate each item immediately before acting (exists, same device + inode, not a symlink, not in use, still eligible). Drift → skip and report.
4. Prefer Apple tools for simulator artefacts (`simctl delete/erase/runtime delete`); they are irreversible and are labelled as such.
5. File-based items: Trash first in early phases; permanent deletion is a separate, later, explicitly approved capability.
6. Fail safe: unreadable or uncertain items are excluded and reported as `unknown`.

## 4. Path traversal and TOCTOU protections (reviewed)

| Risk | Protection |
|---|---|
| Path outside allowlisted root | Canonicalize the root once; walk with directory file descriptors (`openat`/`fdopendir`) from the root, never by re-resolving string paths |
| Symlink substitution | Absolute paths opened with `O_NOFOLLOW_ANY` (never together with `O_NOFOLLOW`: EINVAL on macOS 27.2); descriptor-relative `openat` with `O_NOFOLLOW` [V: macOS 27, Phase 03 tests; macOS 26 still unverified, Q-015]; `AT_SYMLINK_NOFOLLOW` for stat/unlink |
| Swap between scan and execution | Record `(st_dev, st_ino)` at scan; at execution re-open via parent dir fd and compare; mismatch → skip |
| Cross-volume (DeviceFS, runtime volumes, network mounts) | Same `st_dev` as root required |
| Hard links | `st_nlink > 1` → counted once per `(dev, ino)`; private size of the group becomes `unavailable`; never counted as reclaimable lower bound |
| Concurrent use (active build, running device) | Check process table and lease/build state at execution time |
| Residual race windows | Documented per operation; operations are idempotent and re-checkable |

UDIDs for `simctl` calls are validated (`^[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}$`) and resolved via `simctl list -j`; aliases (`all`, `booted`) are rejected for mutations.

## 5. Protected categories (never in automatic plans)

| Category | Reason |
|---|---|
| Xcode Archives | dSYMs for crash symbolication |
| App data of `user`-owned simulators | User/test data |
| Installed runtimes | Shared; 15.7 GB re-download on host [V] |
| CoreSimulator dyld shared cache | Removing it multiplies simulator memory (SimSlim issue #46) |
| DerivedData of a project with an active build | Corrupts builds |
| `~/Library/org.swift.swiftpm` | Configuration |
| The user's Trash | Never emptied |
| Anything outside allowlisted roots | Out of scope |

## 6. Candidate categories (preview only until approved)

DerivedData of inactive identities, `ModuleCache.noindex` / `SDKStatCaches.noindex` / `CompilationCache.noindex` (no Xcode/xcodebuild running), XCTestDevices clones (no xcodebuild/xctest running), SwiftUI Preview devices (Xcode not running), unused iOS DeviceSupport versions, unavailable simulators, old CoreSimulator logs, per-device caches/logs/tmp of managed devices, SwiftPM caches.

**M10 (D-241, D-242):** the only category with an executor is one project's build output. The current table of executable, read-only and protected categories is `storage-cleanup.md` §10.6; processes of other users are not covered by the active-use check (§10.2).

## 7. Audit

Plans, approvals and executed items are appended to the audit log with all five measurement fields and the observed free delta.

## 8. Snapshot caveat

Local Time Machine / APFS snapshots can retain deleted blocks; observed free space may change later than the deletion. Reports must say so.

## 9. Phase 03 implementation status

| Rule | Status |
|---|---|
| Five measurement fields, unknown ≠ 0, partial ≠ total | Implemented [V: `MeasurementTests`] |
| Descriptor-relative traversal, `(dev, ino)` re-check, no symlink following, no mount crossing | Implemented for scanning [V]; execution-time re-validation: M7-B and M10 (`storage-cleanup.md` §6, §10) |
| Protected categories (§5) | Implemented as `protected` dispositions [V: `PlanningTests`] |
| Candidate categories (§6) | At most `potential_candidate` in a non-executable plan |
| Approval, execution, record (§3, §7) | Implemented for build output, development builds in a test home only (`storage-cleanup.md` §10) |
| Pressure gate for scans | Implemented (D-038) |
