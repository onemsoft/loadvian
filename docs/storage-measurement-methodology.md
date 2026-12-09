# Storage Measurement Methodology

Status: Phase 03. Applies to `FileTreeScanner`, `StorageInventoryBuilder` and `VolumeCapacityProbe`. Labels: [V] verified, [A] assumption, [P] proposal, [O] open.

## 1. Five measurement fields

Every scanned item carries five separate fields (`StorageMeasurement`). A value is either valid with its source, or missing with a validity and reason. **Missing is never 0.**

| Field | Definition | Source | Notes |
|---|---|---|---|
| `logicalBytes` | Sum of `st_size` of regular files and symlinks (link itself) | `fstatat(AT_SYMLINK_NOFOLLOW)` | Sparse files count their full length |
| `allocatedBytes` | Sum of `st_blocks × 512` | same | APFS clones count fully for every reference; hard links counted once |
| `privateBytes` | Bytes not shared with any other file | `getattrlistat(ATTR_CMNEXT_PRIVATESIZE, FSOPT_NOFOLLOW)` | Valid only if every file reported it and no hard links were found; confidence `medium`; skipped when not requested |
| `reclaimable` | An **upper bound only**: `upperBytes` = allocated bytes; `lowerBytes` is always absent (`lower_bound_not_established`, R-015 / D-048) | derived | Valid only for complete, non-overflowing measurements; otherwise `unavailable` with a basis code. Caveat codes: snapshots, shared clone blocks, hard links, open files, concurrent writes, purgeable space |
| `observedFreeDelta` | Volume free-space change around an operation | — | Always `unsupported` in Phase 03: no operation is executed |

[V: `MeasurementTests` — empty dir, nested grouping, small files, sparse file (logical > allocated), hard links counted once, APFS clones via `COPYFILE_CLONE_FORCE` (allocated double-counts, private ≈ 0), overflow saturation]

**Why private size is not a minimum (R-015).** `ATTR_CMNEXT_PRIVATESIZE` reports blocks not shared with another *file*. Deleting such blocks still frees nothing while a local APFS snapshot references them, while a process holds the file open, or when a hard link outside the scanned item keeps the inode alive; other writers change free space at the same time. These conditions cannot be enumerated without privileges, so no defensible lower bound exists before an executor can observe real free-space deltas. Private size and allocated size are reported as two separate observations.

APFS evidence (Phase 02 spike, reference Mac) [V]: a fresh clone reports private size 0; after a 4 KiB divergence each side reports 16 384; a non-cloned 1 MiB file reports 1 048 576. Allocated size does not distinguish clones.

## 2. Completeness

A scan of a root or group is `complete`, `partial` or `not_scanned`. Any of these makes it partial: `permission_denied`, `vanished`, `replaced`, `mount_boundary`, `depth_limit`, `group_limit`, `hardlink_table_full`, `read_error`, `stat_error`, `open_error`, `overflow`, `entry_budget`, `duration_budget`, `pressure_unsafe`, `cancelled`, `not_started`.

**Partial sums are not reported as totals.** The measured partial value appears only inside the `detail` text of an `unavailable` measurement, so consumers cannot mistake it for a size. [V: `testEntryBudgetStopsWithPartialResult`, `Phase03CLITests.testCategoryFilterAndPartialResults`]

## 3. Traversal

- Root must be absolute, canonical (`realpath == path`), free of `.`/`..`, a real directory (not a symlink) — `FileTreeScanner.rootProblem`.
- The root is opened with `O_NOFOLLOW_ANY | O_DIRECTORY` (no symlink in any component). Child directories are opened relative to their parent descriptor with `openat(O_NOFOLLOW | O_DIRECTORY)` (single component), then `fstat` is compared with the `(st_dev, st_ino)` seen by `fstatat`; a mismatch is `replaced` and the subtree is skipped. [V: `testDirectoryReplacedBySymlinkBeforeStatIsNotFollowed`]
- Symlinks are counted as links and never followed (also loops). [V: `testSymbolicLinksAreNeverFollowed`, `testSymlinkLoopTerminates`]
- A different `st_dev` than the root is a mount boundary: not entered, recorded. [V: `testMountBoundariesAreNotCrossed` over `/System/Volumes`]
- Hard links (`st_nlink > 1`) are de-duplicated by `(dev, ino)` in a bounded set (default 200 000); when full, the scan becomes partial.
- Explicit stack, bounded depth (default 48), bounded groups (default 10 000, then `<other>`), saturating 64-bit sums.
- Only directory metadata and sizes are read. File contents are never opened, except DerivedData `info.plist` (≤ 64 KiB, `O_NOFOLLOW_ANY`).

## 4. Budgets and pressure

`ScanBudget` defaults: 60 s, 500 000 entries, depth 48; stop checks (duration, cancellation, pressure) run every 1 024 entries **or** every 0.25 s of monotonic time, whichever comes first (R-017, D-049; `checkIntervalSeconds` clamped to 0.01–5 s). The clock is read on every loop iteration, including directory pops, so long runs of empty directories are covered too. **Limitation:** a check can only run between system calls. A single blocking `readdir`/`fstatat`/`getattrlistat` (slow disk, network or FUSE volume, spinning-up media) delays cancellation and pressure reaction until it returns; cancellation is therefore prompt but not instantaneous or guaranteed within a fixed bound. A clock that does not advance or runs backwards never triggers a time check and never traps. CLI bounds: `--max-duration` 1–600 s, `--max-entries` 1 000–5 000 000. Multiple roots share one entry budget; roots after a stop are `not_started`. Pressure is re-checked every interval; leaving `normal` stops the scan with `pressure_unsafe`. Only one scan runs at a time per `StorageScanner`. [V: `ScannerBehaviourTests`]

## 5. Volume capacity

`VolumeCapacityProbe` reads `volumeTotalCapacity`, `volumeAvailableCapacity`, `…ForImportantUsage`, `…ForOpportunisticUsage` and the filesystem type for the home volume. The volume name is shown; its identifier is reported only as a hash. "Important" capacity includes purgeable space and is labelled as such. [V: live run, see Phase 03 report]

## 6. Runtimes

Runtime sizes come from `simctl runtime list -j` `sizeBytes` (logical image size as reported by CoreSimulator) and are counted once per runtime. They are never added to device totals and never become reclaimable in Phase 03. [V: `testDevicesSharingARuntimeCountRuntimeStorageOnce`]

## 7. Platform note: `O_NOFOLLOW_ANY` [V]

On macOS 27.2 (Darwin 27.2) `open()` with **both** `O_NOFOLLOW` and `O_NOFOLLOW_ANY` fails with `EINVAL`. `O_NOFOLLOW_ANY` alone already rejects a symlink in the final component (`ELOOP`, verified with a probe). Absolute-path opens therefore use `O_NOFOLLOW_ANY` only; descriptor-relative single-component `openat` uses `O_NOFOLLOW`. Found by the Phase 03 test run (22 failures before the fix); behaviour on macOS 26 is unverified (Q-015).

## 8. Known limits [O]

- Private size for directories with hard links is unavailable by design.
- APFS snapshots (Time Machine local snapshots) may retain blocks; no snapshot enumeration in Phase 03 (needs privileges).
- Purgeable space is not attributed to items.
- Real-host detailed measurements require normal pressure and a PO-authorized window (Q-023 / Q-026).
