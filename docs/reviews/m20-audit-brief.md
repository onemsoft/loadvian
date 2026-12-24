# M20 — Audit package

Date: 2026-12-24 · Auditor: a separate session (Claude Fable 5.2, by the Product Owner's brief) · Branch `claude/project-thread-wrh08v`, local, not pushed · Audit the candidate named in `docs/phases/m20-real-world-validation.md`; it replaces the one in `m20-report.md`.

Results of the four real caches: `docs/phases/m20-real-world-validation.md` (Composer, SwiftPM and npm passed, **pip failed**, TD-4011).

The implementing session wrote this package. It is not an audit, and nothing in M20 has been reviewed independently.

Read-only audit. No daemon on the default state directory, no simulator, no real cache or project folder is deleted. The installed Loadvian 1.4.0 stays as it is.

## Scope

Base `ba067163addfdae4f231971f9b08ad850d423713` (closure of M19; its source equals the accepted `f330469`). `git diff ba06716..<candidate>` is the complete change. `main` and tag `v1.4.0` are at `df54aed`; `f330469` is not published either, so a release would contain M19 and M20.

| Area | Files |
|---|---|
| Release switch per package tool (D-410) | `IPCKit/CleanupMessages.swift`, `SRMDaemon/{RequestRouter,LeaseAuthority,Configuration,DaemonServer}.swift`, `SRMCLI/{CleanupCommands,CleanupExecution,CommandLine,Recommendations}.swift`, `StorageKit/{CleanupReview,GuidedCleanup}.swift`, `AdvisorKit/SpaceGoalPlanner.swift`, `SRMApp/{AppModel+Cleanup,StorageView}.swift` |
| Mapped files (D-411) | `StorageKit/BuildProducts.swift` (`OpenHandleScanner`) |
| Cost of the service (D-412) | `SRMDaemon/SnapshotCache.swift`, `StorageKit/FreeSpaceReader.swift`, `loadviand/main.swift` |
| App | `SRMAppCore/DaemonTransport.swift`, `SRMApp/{Shell,Localization,SimulatorsView,SimulatorOptimizationView,ResourcesView,OpenAppsView}.swift` |

No change of IPC version (8), store schema (6), approval or lease rules, simulator optimization, deletion code of build output, entitlements or packaging. No new dependency.

## Questions that matter most

1. **Isolation of the tools.** Can a released name, an approval, a record, an option, an environment variable or an MCP call clean the cache of another tool, or any tool in a release build? The set is empty in this source: is every route refused, in the client and on its own in the service?
2. **Build output.** Does the changed `CleanupReleaseGate.grants` give build output exactly what D-304 gave it?
3. **Flavor 22 (D-411).** The Product Owner asks for special attention: see the next section.
4. **Free space.** Blocks are read every time, the purgeable part for up to 60 s. Can the sum hide a full disk from admission?
5. **Device list.** Only `pool.list` may use a list up to 15 s old. Does any decision use that path?
6. **Broken pipe.** `EPIPE` counts as a closed connection and is tried once more. Can a request that changes something be sent twice?
7. **Texts.** Does a screen promise something that a closed switch refuses?
8. **Result of a tool.** `PackageCacheCleaner.judge` calls every success with at least one removed entry "cleaned" (TD-4011). How far may the wording differ from what is left?

## Special attention: the kernel call of D-411

`proc_pidinfo` with flavor 22 (`PROC_PIDREGIONPATHINFO2`), `StorageKit/BuildProducts.swift`, `OpenHandleScanner`. It decides whether a folder counts as in use, so a missed file could let a cleanup or a "not used" label through. Please answer each point.

| Point | What the implementing session knows | What to judge |
|---|---|---|
| Public API status | `proc_pidinfo` and `struct proc_regionwithpathinfo` are in the macOS SDK. The number 22 is **not**: the SDK of Xcode 27.3 defines flavor 8 only. The name comes from Apple's published kernel source | Is an undocumented flavor acceptable here at all, or should flavor 8 be the only way? |
| ABI | The same structure and size as for flavor 8 is passed. Nothing promises that the number or the layout stays | Can a later macOS answer 22 with something else that passes the self-check? |
| Notarization | Not submitted, nothing is known from Apple's service. No private symbol is linked: the number is an argument of a public function. Loadvian is not distributed through the App Store | Does the use put notarization or the hardened runtime at risk? |
| Missed files | On 2026-12-24 both flavors were compared for every readable process, twice: 456 and 457 processes, 9,112 and 9,127 files, **0 missing**. An earlier run had four differences in a process that changed in between | Which kinds of mapping could 22 leave out (deleted files, submaps, shared cache, other volumes)? |
| Self-check | Once per run, on Loadvian's own process: flavor 22 must name every file that flavor 8 names, otherwise flavor 8 is used | One process at one time is a small sample. Is it enough? |
| Errors | The end of the list and an error look the same: `mapped` returns "nothing found" as soon as the call returns 0 or less, without looking at `errno`. The normal end is `EINVAL` for both flavors. M19 did the same with flavor 8. Processes that cannot be read are caught earlier, by the working directory and descriptor calls, and refuse | Should an `errno` other than `EINVAL` or `ESRCH` count as unknown and refuse? |

The code was left as it is for the audit.

## Evidence and how to repeat it

| What | Command |
|---|---|
| Build | `swift build -j 2 --build-tests` |
| Everything | `swift test -j 2 --parallel --num-workers 2` (memory pressure 1 first: `sysctl kern.memorystatus_vm_pressure_level`) |
| Isolation of the tools | `swift test --filter 'testEachPackageToolIsReleasedOnItsOwn\|testAnApprovalDoesNotOpenAClosedTool\|testTheReleaseGateIsClosedForEveryPackageTool'` |
| Failures of a cleanup | `swift test --filter 'PackageCacheTests\|PackageCacheCommandTests\|CleanupReservationTests\|CleanupCommandTests'` |
| Discovery before and after | `benchmarks/scripts/discovery_bench.sh c312ba6 ba06716 <candidate>` (`ENTRIES`, `RUNS`) |
| CPU and memory | `docs/benchmarks/m20-performance.md` |
| Fence against an older service | `LOADVIAN_RC2_DAEMON=<loadviand of 1.2.0-rc2> swift test --filter OlderVersionTests` |
| Scripts | `benchmarks/tests/run_tests.sh`, `scripts/guardrails/selftest.sh` |

## Where the failures are tested

Each test runs on synthetic folders in a marked test home.

| Failure | Test |
|---|---|
| Symbolic link, other folder, change after the preview, changed tool file, time limit | `PackageCacheTests.testTimeoutsLinksAndLateChanges` and its neighbours |
| Memory pressure, a second run, cancellation | `PackageCacheCommandTests.testPressureASecondRunAndCancellation` |
| Tool running, open file, recent change, interrupted run, record that cannot be written | `PackageCacheCommandTests`, `CleanupCommandTests` |
| Service ends in the middle, foreign installation, single-use approval | `CleanupReservationTests` |
| Everything outside the cache unchanged, with the real tools | `PackageCacheCommandTests` (O-5) |

## Switches in this source

| Operation | Switch | Evidence on a real folder |
|---|---|---|
| Build output of one Xcode project | open (D-304) | V-2601 |
| npm | closed | V-4002 showed the log defect, fixed in D-408; V-4005 passed |
| Composer, SwiftPM | closed | V-4006 passed |
| pip | closed | V-4006 **failed**: most of the cache stayed (TD-4011) |
| uv, Yarn 1 | closed | not installed on the reference Mac; uv also TD-4009 |
| Homebrew, pnpm | no operation, measured only | — |
| Yarn 2 and later, AI tools | protected | — |
| Session optimization, iOS 26.5 (23F73) iPhone | open (D-285) | V-2504 to V-2508, V-3104; not repeated in M20 |

## Known limits

- npm has no lock on its cache (TD-4005): an install started during a cleanup can fail. Warning, no prevention.
- The time between the last check of a tool's file and its start remains (TD-4001).
- `PROC_PIDREGIONPATHINFO2` can disappear in a later macOS; then the old, slower way is used.
- One Mac, one macOS version, one version of each tool.
- iOS 27.x and iPad stay refused (V-2505); the Product Owner excluded the iOS 27.2 devices from tests.
- VoiceOver was not used by a person (V-2901).

Give GO, CONDITIONAL GO or NO-GO with findings by severity, file and line.
