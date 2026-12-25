# M21 — Independent review

Date: 2026-12-25 · Reviewer: Claude Fable 5.2 (`claude-fable-5-2`, as reported by the session) in a separate session that wrote none of M21 · Reviewed: candidate `31bd4280e76e850e3462e9656ab06b3d6b4bd9a7`, baseline `d5216aefe6eec44833f3b0ddc564cf1218c3570c`, branch `claude/project-thread-94axk2` (local) · Brief: `docs/reviews/m21-audit-brief.md`

This page was written by the reviewing session. It is the only file that session wrote in the repository; it changed no source, committed nothing and fixed no finding. There was no audit by a model of another provider. Acceptance is the Product Owner's decision.

Every statement below is marked **verified** (run or read by the reviewer), **assumption** or **open**.

## 1. Decisions

| Decision | Result |
|---|---|
| Technical acceptance of M21 as a development version at `31bd428` | **CONDITIONAL GO** |
| Compatibility row iOS 27.2 (24B8117) iPhone | **GO** |
| Compatibility row iOS 27.2 (24B8117) iPad | **CONDITIONAL GO** |
| Gate `CleanupReleaseGate.simulatorReset` | **NO-GO** to open; stays closed |
| Gate `CleanupReleaseGate.runtimeRemoval` | **NO-GO** to open; stays closed |
| Gate `CleanupReleaseGate.developerArtifacts` | **NO-GO** to open for any provider; stays empty |
| Signing readiness of a 1.6.0 candidate | **CONDITIONAL GO**, with all three gates closed |

Findings: Critical 0 · High 0 · Medium 1 · Low 7.

Conditions:

- **Technical acceptance:** F-1 is fixed or recorded as a blocker of the gate it concerns; F-2 to F-8 are fixed or recorded in the backlog with an owner. None of them is reachable in a build with the gates as they are in this candidate.
- **iPad row:** the iPad trials H (approval lost when the simulator restarts) and I (three rounds in a row) were not run; the full flow of test I never passed as a whole on the iPhone either. Both are documented by the implementing session. The row may ship because every command of the method is bound to one start of the simulator and each step is read back, and the passed iPad trials A4, C3, E, F and G cover the measurement, the restore and the refusals. Record H and I as open checks for the iPad.
- **Signing readiness:** the three new gates are unchanged, `packageCaches` is still exactly Composer and SwiftPM, the checks by hand (V-4012, V-2901) and the long run (V-4011) are done or accepted as open by the PO, and the PO accepts an exact SHA. A public release was not in scope of this review.

## 2. Scope

- All of `git diff d5216ae..31bd428` in `Sources`, `Tests`, `Package.swift`, `scripts` and `benchmarks` (74 source files, +6609/−270), the decisions D-423 to D-433, `docs/phases/m21-report.md`, `docs/phases/m21-validation-plans.md`, `docs/simslim-integration.md` §11.7, `docs/storage-cleanup.md` §11, `docs/simulator-intelligence.md` §6–7, `docs/security-model.md` §7.8, `docs/benchmarks/m21-performance.md`, `docs/upgrade-and-rollback.md` §14, TD-4021 to TD-4027 and the 13 questions of the audit brief.
- **Verified:** the baseline is an ancestor of the candidate; `git diff 31bd428 HEAD` (`0e88d53`) is empty for `Sources`, `Tests`, `Package.swift`, `scripts` and `benchmarks`. The commits after the candidate change documents only.
- The evidence in `build/validation-m21/` was read, never written.

## 3. What was run

All builds and tests ran in a private copy made with `git archive 31bd428`, outside the repository, with `-j 2` and two test workers, at normal memory pressure. No daemon was started. No simulator, runtime, real cache, real project folder or foreign process was touched.

| Check | Result |
|---|---|
| `swift build -j 2 --build-tests` | exit 0 |
| `swift test -j 2 --parallel --num-workers 2`, one full run | **1029 tests, no failure**, exit 0. The number matches the report. The parallel runner prints no skip count; the 17 skips of the report are **not confirmed** |
| `swift build -c release -j 2 --product loadvian` | exit 0, version 1.6.0 |
| Release CLI: `maintenance reset <random UUID> --execute` and `maintenance remove-runtime … --execute`, against a socket that does not exist | `not_released`, exit 2. The same with `LOADVIAN_DEV_CLEANUP_EXECUTION=1` and `LOADVIAN_DEV_CLEANUP_HOME` set. Without `--execute` only the plan is shown |
| Debug CLI, same commands, no service | `not_released` |
| `loadvian artifacts <private copy>` (debug, read only) | 0.46 s; see F-4 |
| `benchmarks/tests/run_tests.sh` in the copy | passed=75 failed=0 |
| Own probe tests (`ReviewProbeTests`, in the copy only) | see F-1 and F-3 |
| Mutations, batch 1: 14 changes to the sources of the copy, full run | 10 found by the tests, **4 survived**; see F-8 |
| Mutations, batch 2: 16 changes, tests of maintenance, artifacts, runtime assessment and planner | all found (two of them possibly only through a neighbouring change in the same test) |
| The 4 survivors alone, `--filter SRMDaemonTests` | 154 tests, exit 0: confirmed as not covered |

The private copy was restored after each batch and compared byte by byte with the candidate.

**One mistake of the reviewer, for the record:** together with the release CLI checks the command `loadvian cleanup run composer --socket <missing>` was run by oversight. It refused with `not_eligible` (activity unknown) before any confirmation and changed nothing. It was outside the agreed checks and was not repeated.

### Gates (verified)

- `CleanupReleaseGate`: `packageCaches == ["composer", "swiftpm"]`, `simulatorReset == false`, `runtimeRemoval == false`, `developerArtifacts == []` (`Sources/IPCKit/CleanupMessages.swift`); tests assert all four.
- The daemon refuses the new operations in the default namespace (`Sources/SRMDaemon/RequestRouter.swift:363`); the trial prefix `Loadvian-M21-` exists only in a development build with a test namespace (`MaintenanceGate`), and `CleanupFeatureGate.developmentBuild` is a compile-time condition that a release build does not contain.
- No surface in the app and none in `loadvian mcp` can start a reset, a runtime removal or an artifact cleanup.
- No new dependency; IPC stays 8, the store schema stays 6.

### Physical evidence (read, not repeated)

**Verified against the logs:** the results in `docs/simslim-integration.md` §11.7 and `m21-validation-plans.md` match `build/validation-m21/`, including the failed attempts (iPhone A, C, E to E4; iPad A to A3, B, C, C2) and the passes (iPhone A2 1286 MB ±6, A5 973 MB ±1, C2, E5, F, G, H, H3; iPad A4 988 MB ±69, C3, E, F, G). Both resets passed on the third and first attempt; a second use of the approval gave `approval_invalid`. `devices-before.json` equals `devices-after.json`.

**Assumption:** the trials ran on the working copy with `swift test --skip-build`; the last log is from 15:32, the commit `31bd428` from 15:34 (+03). That the tested binaries equal the candidate cannot be shown from the evidence.

**Verified limits of the evidence:** "other names are refused" is asserted as `gate.permits == false`, not by a run; the trial replaced the build and test activity by "none" and confirmed the reset in code instead of the typed word. The interactive path of `maintenance reset` has never run against a real simulator.

## 4. Findings

| No. | Severity | Finding |
|---|---|---|
| F-1 | Medium | Tracked build output is taken as untracked when its path contains a letter that the filesystem stores decomposed |
| F-2 | Low | The 120 s limit of an approval starts after the confirmation is typed, not when the plan is shown |
| F-3 | Low | Documents say that keys and documents anywhere inside refuse; several kinds are accepted |
| F-4 | Low | `swiftpm_build` refuses an ordinary SwiftPM build folder |
| F-5 | Low | Group totals of the storage map are plain sums when an area is partial or was not reached |
| F-6 | Low | The document names "size and time of the review" as part of the reset approval; the digest contains neither |
| F-7 | Low | The two `recover` functions have no caller; an uncertain artifact cleanup leaves its folder staged |
| F-8 | Low | Four daemon checks of the new operations are not covered by any test |

### F-1 (Medium) — a tracked folder can pass as "not tracked"

- **Where:** `Sources/StorageKit/Discovery.swift:503` (`isTracked`), used by `ArtifactGuard` at `Sources/StorageKit/DeveloperArtifacts.swift:305`.
- **What:** `isTracked` searches the raw bytes of `.git/index` for the relative path as the filesystem returns it. Git stores composed bytes (NFC) on macOS by default (`core.precomposeUnicode`); a folder created by Finder or a Cocoa program is stored decomposed. For a path with `ü`, `ö`, `ş`, `ç`, `ğ`, `İ` the two byte sequences differ and the search answers `false`.
- **Reproduced:** a `.next` folder with tracked files below a parent stored as `Bu\u{0308}ro`, index holding the NFC bytes: `Discovery.isTracked` returned `false` and `ArtifactGuard.review` returned no blockers, so the folder counted as eligible. The control with an ASCII name returned `true`. A path given in another letter case behaves the same at the API; the CLI is not affected by case because it canonicalizes with `realpath`.
- **Failure scenario:** a project in `~/Projeler/Büro/site` keeps a committed `dist` or `.next`. With the provider released, the review offers it and the approved cleanup deletes files that are under version control. Committed content can be restored from Git, uncommitted changes inside it cannot.
- **Reach today:** none; `developerArtifacts` is empty and no surface runs the cleanup in a release build.
- **Suggested fix:** parse the index entries instead of searching bytes, and compare in one normal form; until then answer "unknown" (which refuses) whenever the path is not plain ASCII or the index cannot be parsed. Add the decomposed case as a test.

### F-2 (Low) — the approval is granted after the confirmation

- **Where:** `Sources/SRMCLI/MaintenanceCommands.swift:60-63`.
- **What:** the command shows the plan, waits in `confirm` for the typed word and only then calls `grant`. The 120 s of `SingleUseApprovals` therefore never cover the time the prompt is open. D-429, `docs/simulator-intelligence.md` §6 and V-4008 ("the code typed after 120 s is refused") describe the opposite.
- **Failure scenario:** the user leaves the prompt open for an hour and then types the word; the approval is accepted. Safety still holds, because the state is planned again under the hold and a changed digest stops the command; what is lost is the promised time limit.
- **Suggested fix:** grant before `confirm` and pass the approval on; test with a clock that passes 120 s between the two.

### F-3 (Low) — "keys and documents refuse" is wider in the documents than in the code

- **Where:** `Sources/StorageKit/BuildProducts.swift:36` (`isProtected`), `Sources/StorageKit/DeveloperArtifacts.swift:291` (`userContent`); `docs/storage-cleanup.md:379`.
- **Reproduced:** a SwiftPM output folder containing `my-thesis-notes.txt` and `keys/server.pem` is eligible with no blocker.
- **Failure scenario:** a user who keeps a certificate or a note inside a build folder loses it with an approved cleanup, although the document says such content refuses. `docs/security-model.md` §7.8 names the residual risk only in part.
- **Suggested fix:** either extend the list (`.pem`, `.key`, `.p8`, `.p12`, `.mobileprovision`, plain text and office files outside the known layout) or say in the document exactly which names refuse.

### F-4 (Low) — the SwiftPM provider refuses ordinary packages

- **Where:** `Sources/StorageKit/BuildProducts.swift:47` (`isDistributionSymbols`), as used for `swiftpm_build`.
- **Observed:** `loadvian artifacts` on a real SwiftPM tree built with the current toolchain answers `keep: distribution` because a debug build with executables contains `.dSYM` bundles. The rule was written for Xcode's layout.
- **Effect:** fail closed, no risk; but the provider would be of little use when released, and V-4010 would show this at once.
- **Suggested fix:** for this provider accept `.dSYM` bundles at the places SwiftPM writes them, and keep refusing them elsewhere.

### F-5 (Low) — partial areas inside a total

- **Where:** `Sources/SRMCLI/MapCommands.swift:106`, `Sources/SRMApp/StorageMapView.swift:96,114`.
- **What:** the group total and the "measured" total add the sizes of all areas, including areas marked partial or not reached. The architecture rule says a partial sum is never a total.
- **Mitigation present:** a banner and the exit code show that the map is incomplete, and each area carries its own mark.
- **Suggested fix:** mark a group total that contains a partial area ("at least"), or leave such areas out of it.

### F-6 (Low) — document and digest differ

- **Where:** `docs/simulator-intelligence.md:141`; `Sources/SRMCLI/SimulatorMaintenance.swift:53,76`.
- **What:** the document says the reset approval is bound to "size and time of the review". The digest contains the operation, the device and its state, not the size and not a time.
- **Suggested fix:** correct the sentence. Binding the size would make an approval fail for harmless changes.

### F-7 (Low) — no way to finish a reset or an artifact cleanup that ended uncertain

- **Where:** `Sources/SRMCLI/SimulatorMaintenance.swift:358` and `Sources/SRMCLI/ArtifactCleanup.swift:122` (`recover`), neither has a caller.
- **Failure scenario:** the CLI is killed between staging and deletion of an artifact folder. The hold stays; only `cleanup acknowledge` ends it, and the folder then remains in `.loadvian-cleanup` while `cleanup recover` shows its folder as "unknown". TD-4021 names the artifact case; the reset has no entry.
- **Suggested fix:** call both functions from `cleanup recover` (or its app counterpart) before the provider is released, and extend TD-4021 to the reset.

### F-8 (Low) — daemon wiring of the new checks is untested

Four changes to the daemon survive the whole test suite; with only these four applied, all 154 daemon tests pass:

| Change | Place |
|---|---|
| `requireQuiet` removed from `cleanup.reserve` | `Sources/SRMDaemon/RequestRouter.swift:375` |
| `requireQuiet` removed from `cleanup.begin` | `Sources/SRMDaemon/RequestRouter.swift:389-392` |
| Second count of workloads after the hold of a runtime removal switched off | `Sources/SRMDaemon/RequestRouter.swift:379` |
| A runtime removal checks the leases of its target only instead of all devices | `Sources/SRMDaemon/LeaseAuthority+Production.swift:107` |

The rules themselves are tested (`CleanupReservationTests.testMaintenanceNeedsQuietSimulators` and the book tests), and the client plans again under the hold, so this is a missing safety net, not a defect. **Suggested fix:** router-level tests with an isolated daemon for each of the four, in particular an active lease on another device while a runtime removal is reserved.

## 5. Confirmed without a finding

All **verified** by reading, and by the tests named in §3 where they exist:

- M10 behaviour of the remover is unchanged: lock, inspection, manifest, staging, second check, commit, delete; default name and layout check as before.
- D-424: a repeated pass of `OpenHandleScanner` never turns "unknown" into "none"; "in use" is final; unknown after the tool has run gives `uncertain("open_files_unknown")`.
- The change to `QuitPolicy` only names a refusal or tightens one; no app with an AI helper below it is offered for quitting.
- The closed window stops views, not monitoring or running operations.
- The reset and the runtime removal plan again under the hold; a single-use approval is bound to the digest and counts once; the result is read back; an unconfirmed result keeps the hold.
- Runtime removal refuses for a booted simulator, a device that uses the runtime, the last runtime of a platform, a build required by the optimization table, contradictory lists, a running build or Xcode, and a dry run that does not name exactly that image.
- The recovery planner counts a location once; protected and unknown locations carry no gain. The map leaves out nested places.
- The rollback note (`docs/upgrade-and-rollback.md` §14) is accurate: no store or protocol change.

Observations without a finding: the daemon's quiet check may use a simulator list up to 30 s old (the client reads a fresh one); the quiet check for a runtime removal counts any `simctl` process, which can only cause a refusal; an unsigned browser keeps the previous "may be asked" answer.

## 6. Not checked

- V-4009 (real runtime removal), V-4010 (artifact cleanup of a real project), V-4011 (long run), V-4012 (checks by hand): **open**, none was run. No real `simctl runtime delete --dry-run` output was seen; the parser is tested against assumed text only.
- No simulator was created, started or reset; the physical results rest on the logs of the implementing session.
- Performance was not measured again. The figures in `docs/benchmarks/m21-performance.md` are single runs on `6c3c687`; the CPU with an open window is given as 0.84 to 1.31 % against a target of at most 1 %.
- `loadvian map` on the real home (the 53 s and 1,521,753 entries of the report).
- The push guard self-test (19/19) and the number of skipped tests.
- VoiceOver, keyboard use and the English and Turkish texts by eye.
- A signed or notarized build; installation; upgrade on the real store.
- Killing `ArtifactCleanup.run` at each step: read and covered by the session's tests, not repeated by the reviewer.

## 7. Reasons for the gate decisions

- **`simulatorReset`:** the engine is sound and passed twice on disposable simulators. Before opening: F-2, one run through the interactive command with the typed word, the router tests of F-8 and a recovery surface (F-7).
- **`runtimeRemoval`:** no physical evidence at all (V-4009), the dry-run output of the real tool is unseen, and the all-device lease check is untested at the router (F-8).
- **`developerArtifacts`:** F-1 must be fixed first; then F-3, F-4, TD-4021, TD-4022 and V-4010 for each provider that is to be opened.
