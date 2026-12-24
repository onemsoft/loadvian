# M20 — Audit package

Date: 2026-12-24 · Auditor: a separate session (Claude Fable 5.2, by the Product Owner's brief) · Branch `claude/project-thread-wrh08v`, local, not pushed · Audit the candidate named in `docs/phases/m20-report.md`, section 14.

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
3. **Flavor 22.** It is not in the SDK. Is the self-check enough? Can the call miss a file that flavor 8 finds, so that a used folder counts as unused? In one comparison four files were missing; they belonged to a process that changed in between, and the second run had none.
4. **Free space.** Blocks are read every time, the purgeable part for up to 60 s. Can the sum hide a full disk from admission?
5. **Device list.** Only `pool.list` may use a list up to 15 s old. Does any decision use that path?
6. **Broken pipe.** `EPIPE` counts as a closed connection and is tried once more. Can a request that changes something be sent twice?
7. **Texts.** Does a screen promise something that a closed switch refuses?

## Evidence and how to repeat it

| What | Command |
|---|---|
| Build | `swift build -j 2 --build-tests` |
| Everything | `swift test -j 2 --parallel --num-workers 2` (memory pressure 1 first: `sysctl kern.memorystatus_vm_pressure_level`) |
| Isolation of the tools | `swift test --filter 'testEachPackageToolIsReleasedOnItsOwn\|testAnApprovalDoesNotOpenAClosedTool\|testTheReleaseGateIsClosedForEveryPackageTool'` |
| Failures of a cleanup | `swift test --filter 'PackageCacheTests\|PackageCacheCommandTests\|CleanupReservationTests\|CleanupCommandTests'` |
| Discovery before and after | `benchmarks/scripts/discovery_bench.sh c312ba6 ba06716 <candidate>` (`ENTRIES`, `RUNS`) |
| CPU and memory | `docs/benchmarks/m20-performance.md` |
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
| npm | closed | V-4002 showed the log defect, fixed in D-408; the repeat is V-4005 |
| Composer, SwiftPM, pip | closed | none unless the report says so (V-4006) |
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
