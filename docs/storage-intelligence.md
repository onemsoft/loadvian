# Storage Intelligence

Status: Phase 03 (GO 2026-12-09). Implemented in `Sources/StorageKit` and the `loadvian storage …` developer commands. Everything in this phase is **read-only**: no file, simulator, runtime or cache is changed, moved to Trash or deleted. Labels: [V] verified on the reference host or by tests, [A] assumption, [P] proposal, [O] open.

Related: `storage-measurement-methodology.md` (how sizes are measured), `storage-attribution.md` (who owns what), `cleanup-planning.md` (dry-run plans), `storage-safety.md` (rules and protected categories).

## 1. Goals and non-goals

Goals:
- Explain where Apple-developer storage goes (simulators, runtimes, DerivedData, caches, archives, device support, SwiftPM) with honest, labelled measurements.
- Attribute storage to devices, runtimes and projects with an explicit confidence level.
- Produce deterministic, **non-executable** cleanup plans that later phases can consume.

Non-goals in Phase 03: any cleanup or Trash move, emptying Trash, simulator erase/delete/clone/boot/shutdown, runtime deletion, SimSlim optimization, background daemon, LaunchAgent, SQLite, IPC, MCP, UI, scanning arbitrary user directories, user-provided scan roots, sudo or Full Disk Access.

## 2. Module layout

`StorageKit` depends only on `SRMCore` (no dependency on `SimulatorKit`, `ResourceKit` or `HostIntelKit`); the CLI composes it with simulator inventory and host probes. [V: `Package.swift`]

| File | Responsibility |
|---|---|
| `StorageModels.swift` | Categories, ownership, attribution levels, protection, measurement (5 fields), items |
| `StorageRoots.swift` | Fixed allow-list of home-relative roots and their validation (`StorageRootResolver`) |
| `FileTreeScanner.swift` | Bounded, descriptor-relative traversal; APFS private size; budgets |
| `StorageScanner.swift` | Pressure policy, serialised scans, shared budget, cancellation |
| `VolumeCapacityProbe.swift` | Volume capacity (`URLResourceValues`), volume identity hashed |
| `DerivedData.swift` | DerivedData layout categories and project attribution |
| `RuntimeStorage.swift` | Runtime images (`simctl runtime list -j`) and the runtime↔device dependency model |
| `Classification.swift` | Activity observation, protection rules, risk classification |
| `StorageInventory.swift` | Builds one `StorageInventory` snapshot from inputs |
| `CleanupPlanner.swift` | Deterministic dry-run `CleanupPlan` (`executable: false`) |

Everything except `StorageScanner` (an actor that serialises scans) and the probes is a pure function of its inputs and is unit-tested with fixtures.

## 3. Observation levels

| Memory pressure | Level | What is collected |
|---|---|---|
| `normal` | `detailed` (only when explicitly requested by `storage scan` / `storage plan`) | Bounded recursive scan of the allow-listed roots |
| `warning` | `lightweight` | Root existence, top-level entry counts, device/runtime inventory, `simctl` runtime sizes, volume capacity |
| `critical` or `unknown` | `minimal` | Root existence and volume capacity only |

Unknown pressure is never treated as normal (D-027). A detailed request under any other level is refused with `unsafe_conditions` (exit 75); there is no force option. [V: `ScannerBehaviourTests`, `Phase03CLITests`]

Real-host **detailed** scans additionally require an explicit Product Owner authorization for the measurement window (Phase 03 brief). Without it only lightweight live verification is performed.

## 4. Allow-listed roots

Only the roots below, relative to the canonical home directory, are ever opened. There is no option to add a root; a root that is missing, a symlink, not a directory, not canonical or unreadable is reported and skipped, never followed. [V: `StorageRoots.swift`, `MeasurementTests.testRootValidation`]

| Root id | Location | Category | Group depth |
|---|---|---|---|
| `devices` | `~/Library/Developer/CoreSimulator/Devices` | simulator-device-data | 1 (per UDID) |
| `simulator-caches` | `~/Library/Developer/CoreSimulator/Caches` | simulator-caches | 1 |
| `simulator-temp` | `~/Library/Developer/CoreSimulator/Temp` | simulator-temporary | 1 |
| `simulator-logs` | `~/Library/Logs/CoreSimulator` | simulator-logs | 1 |
| `xctest-devices` | `~/Library/Developer/XCTestDevices` | xctest-device-clones | 1 |
| `previews` | `~/Library/Developer/Xcode/UserData/Previews` | preview-devices | 1 |
| `derived-data` | `~/Library/Developer/Xcode/DerivedData` | derived-data-* | 3 |
| `archives` | `~/Library/Developer/Xcode/Archives` | xcode-archives | 1 |
| `*-device-support` | `~/Library/Developer/Xcode/{iOS,watchOS,tvOS,visionOS} DeviceSupport` | device-support | 1 |
| `xcode-caches` | `~/Library/Caches/com.apple.dt.Xcode` | xcode-caches | 1 |
| `xcode-products` | `~/Library/Developer/Xcode/Products` | unknown-developer-storage | 1 |
| `spm-cache` | `~/Library/Caches/org.swift.swiftpm` | spm-cache | 1 |
| `spm-config` | `~/Library/org.swift.swiftpm` | spm-configuration | 1 |

Runtimes are **not** scanned: their images live in system-owned locations; their sizes come from `simctl runtime list -j` (`sizeBytes`, logical) and are counted once per runtime, never per device.

## 5. Inventory snapshot

`loadvian storage summary|devices|runtimes|scan --json` all emit a `StorageInventory`:

- `snapshotID` (deterministic hash of inputs), `collectedAt`, `pressure`, `level`
- `volume` (name, hashed key, filesystem, total/available/important/opportunistic capacity)
- `roots` (existence/problem, entry counts), `items`, `devices`, `runtimes`, `derivedData`, `scans`, `categories`
- `activity` (Xcode / xcodebuild / xctest / Simulator running, booted device count, freshness)
- `issues`, `notes`, `isPartial`

No absolute path is emitted: locations are `~/…`; volume identifiers and workspace paths are hashed or omitted. DerivedData workspace paths are read from `info.plist` only to compute the Xcode hash and are never printed or stat'ed. [V: `Phase03CLITests`]

## 6. CLI

| Command | Purpose | Options |
|---|---|---|
| `loadvian storage summary` | Pressure, level, volume, per-category overview | `--json` |
| `loadvian storage scan` | Detailed bounded scan (normal pressure only) | `--json`, `--category`, `--max-duration` (1–600 s), `--max-entries` (1 000–5 000 000) |
| `loadvian storage devices` | Per-simulator storage and protection | `--json` |
| `loadvian storage runtimes` | Runtime images, dependent devices, protection | `--json` |
| `loadvian storage plan` | Dry-run cleanup plan (`executable: false`) | `--json`, `--category`, `--max-duration`, `--max-entries` |

Not provided, by design: `storage apply`, `storage delete`, `storage purge`, `storage force-clean`, arbitrary scan roots, a force-under-pressure flag. Unknown subcommands exit 64. Progress lines go to stderr at most once per second; stdout stays one JSON envelope (D-028).

## 7. Localization readiness

Per the localization decision (D-045): JSON keys, category identifiers, disposition values, reason codes and error codes are stable English identifiers and are never translated. Human-readable text is produced only in the CLI render layer (`Phase03Commands.swift`) and from `StorageCategory.label`, so Phase 07 can move it to String Catalogs without touching StorageKit logic. Byte values in text output use decimal units; locale-aware formatting is a Phase 07 item.

## 8. Interfaces for later phases [P]

- Phase 04 (daemon): `StorageInventory` and `CleanupPlan` are `Codable` value types suitable for persistence and IPC; `StorageScanner` already serialises scans and supports cancellation.
- Phase 05 (policy/admission): storage pressure inputs = volume available capacity + `isPartial` + plan totals; admission must not trigger scans under WARN/CRITICAL.
- Execution (later, separately approved): consumes a plan plus a single-use approval token (D-017), re-validates `(dev, ino)` per item, Trash-first; none of this exists in Phase 03.
