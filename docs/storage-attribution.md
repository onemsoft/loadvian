# Storage Attribution

Status: Phase 03. Implemented in `StorageInventoryBuilder`, `DerivedDataAttributor` and `RuntimeDependencyResolver`. Labels: [V] verified, [A] assumption, [P] proposal, [O] open.

## 1. Confidence levels

| Level | Meaning |
|---|---|
| `confirmed` | Identity supported by two independent facts (e.g. UDID directory matches `simctl` inventory; DerivedData hash recomputed from `WorkspacePath` matches the directory suffix — for DerivedData this is a **heuristic**, see §4) |
| `probable` | One consistent fact (e.g. DerivedData basename matches the workspace name but the hash was not confirmed) |
| `ambiguous` | Conflicting facts (hash mismatch, two directories claim the same workspace, several worktrees/checkouts) |
| `unknown` | No usable fact (no `info.plist`, unparseable, unmatched directory) |

Only `confirmed` and `probable` items can become `potential_candidate` in a plan; `ambiguous` and `unknown` always need manual review.

## 2. Simulator devices

- Group key under `Devices/` is the directory name. A UUID-shaped name that matches a UDID from `simctl list devices -j` is `confirmed`; device name, runtime, state and availability come from the inventory.
- A UUID-shaped directory with no inventory match is an **orphan** (`unmatched_device`, requires review, high risk). Non-UUID entries (`device_set.plist`, `.DS_Store`) are not devices.
- All device data is protected (`user_simulator_data`). Booted or otherwise non-shutdown devices add `active_simulator`. Unavailable + shutdown devices are flagged `unavailable_device` but stay protected in Phase 03.
- Device names prefixed like product benchmarks (e.g. `Loadvian-Bench-`) are **not** treated as product-owned: ownership requires a journal entry, not a name (D-029). [V: `testDeviceNamePrefixNeverMakesADeviceProductOwned`]
- Device data is not opened beyond directory metadata; application databases, preferences and containers are never read.

## 3. Runtimes

`RuntimeDependencyResolver` joins `simctl list runtimes -j`, devices and `simctl runtime list -j` images by identifier/build:

| State | Meaning |
|---|---|
| `actively_referenced` | At least one device of the runtime is booted |
| `referenced` | Devices exist, none booted |
| `no_discovered_reference` | No device found — still **not** removable: other device sets (XCTest, Previews, other tools) may use it |
| `unavailable` / `unknown` | Runtime unavailable or data missing |

Runtimes are always protected with `runtime_removal_disabled` (+ `shared_runtime`, `active_simulator`). Device references to runtimes not in the list are reported as `unknownRuntimeReferences`; images without a runtime as `unmatchedImages`. No image path is retained or printed. [V: `AttributionTests`]

## 4. DerivedData

Directory shape: `<Name>-<28 lowercase letters>`; shared top-level entries (`ModuleCache.noindex`, `CompilationCache.noindex`, `SDKStatCaches.noindex`, `SDKExplicitPrecompiledModules`, …) are `derived-data-shared-caches`.

Attribution per project directory:
1. Read `info.plist` (≤ 64 KiB, `O_NOFOLLOW_ANY`: no symlink in any path component) for `WorkspacePath` and `LastAccessedDate`.
2. Recompute the Xcode hash: MD5 of the workspace path, two big-endian 64-bit halves, each rendered as 14 base-26 letters `a…z`. Match → `confirmed`; basename-only match → `probable`; mismatch → `ambiguous`; missing plist → `unknown`.
3. Two directories with the same workspace key → both `ambiguous`; several checkouts of the same repository name → note `multiple_worktrees_or_checkouts`.

The workspace path is used only in memory for hashing: never stat'ed, never printed; outputs carry an FNV-derived `workspaceKey`.

**Heuristic status (R-018, D-050).** Apple does not document the DerivedData directory naming. The hash is a version-dependent attribution heuristic, observed to match Xcode 27.2 on 4 of 4 projects of the reference Mac [V], and may change with any Xcode release. A hash match: (1) keeps the `confirmed` label as a recorded observation, but every affected plan entry carries the reason `attribution_heuristic` with `method: xcode_derived_data_hash`; (2) never authorizes cleanup — plans are non-executable and execution needs the future approval surface (Q-016); (3) must be re-validated per Xcode version before any policy relies on it (Q-027 stays open).

Inner group (depth 3) → category: `Build/Products` → build products, `Build/Intermediates.noindex` → intermediates, `Index.noindex` → index, `Logs/Test` → XCTest results, `Logs/*` → logs, `SourcePackages` → package checkouts, else other.

## 5. Activity and protection

`ActivitySampler` matches **process names only** for the current user (`Xcode`, `xcodebuild`, `xctest`, `Simulator`) and the booted device count; process arguments are not read (Q-021 deferred). If any same-user process is unreadable the flags become `unknown`. Observations older than 120 s are stale.

Because a running build cannot be tied to one project without arguments, **any** Xcode/xcodebuild/xctest activity protects every project's DerivedData (`possible_active_build`). Unknown or stale activity makes activity-dependent items require review. Items modified within the last hour get `recent_activity`.
