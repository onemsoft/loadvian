# M21: plans for the physical checks

Status: **V-2505 and V-4008 were run on 2026-12-25 with the PO's approval (results below). V-4013 was run on 2026-12-25 as well (result below). V-4009 and V-4010 were run on 2026-12-25 too (results below). V-4012 was done by hand on 2026-12-26, reported by the PO.** The order is in `docs/phases/m21-production-readiness.md`. Synthetic tests are no physical evidence. Each run needs the Product Owner's approval for the exact object named in it.

Common rules: development build, isolated service (`--test-namespace --state-dir --runtime-dir`), normal memory pressure, no other build, evidence written once into a new folder below `build/validation/`, stop at the first unexpected result, no repetition of a failed step without a new approval.

## V-2505: session optimization on iOS 27.2

- **Object:** two new simulators, `Loadvian-M21-iPhone` (iPhone 17 Pro) and `Loadvian-M21-iPad` (iPad Pro 11-inch M5), iOS 27.2 (24B8117). One booted at a time. Deleted afterwards.
- **Run, per device:** `PhysicalOptimizationTests` A (optimize, measure, use system apps, restart, verify), B and C (interruption and recovery), E (one start of the simulator).
- **Passed when:** outcome `verified`, stopped services stay stopped while apps are used, everything runs again after the restart, the settings of the simulator are unchanged, the saving is larger than its uncertainty.
- **Result of a pass:** one new row in `OptimizationCompatibility` for exactly that build and family, revision +1. A pass of the iPhone says nothing about the iPad.
- **Also to see:** services that exist only in 27.2. An unknown service is left alone; a missing one must not fail the run.
- **Result (2026-12-25): passed on both devices.** Details, numbers and every failed run: `docs/simslim-integration.md` §11.7. Decision D-433.

## V-4008: reset of one simulator

- **Object:** `Loadvian-M21-iPhone` after V-2505, before it is deleted.
- **Prepare:** boot, install a small test app of this repository or write one contact, shut down. Record the size and the list of all simulators.
- **Run:** `loadvian maintenance reset <UDID> --execute --socket <isolated>` with the typed code.
- **Refusals first:** booted; wrong UDID; code typed after 120 s; a second use of the same approval; a lease on the device.
- **Passed when:** the same UDID is Shutdown and empty, every other simulator is unchanged (list and size), the reported free space equals `df` before and after within the noise of other programs.
- **Result (2026-12-25): passed on both devices** with `PhysicalMaintenanceTests` (real `simctl erase`, isolated service). A value written before was gone afterwards, the same simulator was Shutdown, every other one was still there. Refused as they should be: booted, a running test, a second use of the approval, every simulator with another name. Free space 110.88 to 111.16 GB and 110.17 to 110.37 GB; Xcode had reported 5.7 and 4.8 GB as the size of the data. Most of that did not come back, so the reported size must not be shown as the gain.
- **Two runs before were refused** by the service, because its list of simulators was old; fixed (D-433).
- **Not covered:** the typed code in a terminal (the test confirmed instead); "nothing builds or tests" was given by the test after the real refusal had been seen, because the test is itself a test run; wrong UDID, expired approval and a lease only with synthetic data. The gate stays closed.

## V-4013: reset through the real command, and the open steps on iOS 27.2

- **Object:** two new simulators, iOS 27.2 (24B8117), deleted afterwards: `Loadvian-M21-iPhone` (iPhone 17 Pro) and `Loadvian-M21-iPad` (iPad Pro 11-inch M5). The three personal simulators (`D6C71C2A…`, `BBB91217…`, `96AF3309…`) are no objects; the gate of the development build allows only names that begin with `Loadvian-M21-`.
- **Optimization:** on the iPad recovery after a restart by hand (H); on both three rounds in a row (I).
- **Reset:** a value is written into each simulator, then `loadvian maintenance reset <UDID> --execute --socket <isolated>`. The Product Owner types the code.
- **Refusals first:** booted; wrong code; code after 120 s; wrong UDID; a lease on the device.
- **Interruption:** the command is ended while it waits for `simctl erase`; `loadvian cleanup recover` must leave the operation open, and only the user's own release ends the hold.
- **Passed when:** the same UDID is Shutdown and empty, every other simulator is there with its size, free space measured.

**Result, 2026-12-25 (development build of `f80125b`, isolated service, evidence in `build/validation-m21/v4013/`, not in git): CONDITIONAL PASS (Product Owner).** Two refusals were not tried physically; the evidence for them is automated only:

| Refusal | Automated evidence |
|---|---|
| Code typed after 120 s | `SimulatorMaintenanceTests` and `ArtifactCleanupTests`: an approval older than `SingleUseApprovals.seconds`, or used once, is refused and no command starts |
| Lease on the simulator | `SimulatorMaintenanceTests` (plan: `leased`, `managed`), `CleanupReservationTests` (the service refuses the hold: `cleanup_active_work`, `cleanup_target_managed`) |

**All results:**

| Check | Result |
|---|---|
| iPad: optimization ended in the middle, restart, `recover` (H) | standard state again |
| Three rounds of optimize and restore (I) | iPad 3 of 3; iPhone 3 of 3 in the second run. The first iPhone run failed: right after the very first start of the new simulator the result was `partial` (TD-4027), and the test stopped because nothing was left to do |
| Reset through the real command, code typed by the Product Owner | iPhone (five times, see below) and iPad: done; the value written before was gone, same UDID, Shutdown |
| Command ended with SIGKILL during `simctl erase` (iPad) | the operation stayed open (`simulator_operation_unknown`), also after a restart of the service; a new reset was refused (`cleanup_reservation_conflict`); the user released it with a code; the next reset worked |
| Refused | booted; unknown UDID; no terminal; wrong text instead of the code (typed by the agent in a pseudo terminal, which cancels and approves nothing) |
| **Not checked physically** | a code typed after 120 s (the right code was typed at once in both attempts, so two resets more were done instead); a real lease on the simulator (the test namespace does not enroll real devices). Both are covered by automated tests only |
| Other simulators and runtimes | the three personal simulators with the same size and state, both runtimes Ready; both disposable simulators deleted |

**Found:** the real service refused every hold for `loadvian maintenance` and `loadvian artifacts`, because its list of trusted commands named only `cleanup`; the tests had used a service that trusts every caller. Fixed in `f80125b` (D-437).

## V-4010: build output of real projects

**Objects are fresh local clones, not the working copies.** Each repository is cloned at its present commit into a marked test home, built there with the real tool, and only the build output of the clone is removed. So the evidence comes from real code and real tools, and no existing project folder is touched. The clones lie in `build/validation-m21/v4010/home/` and are deleted at the end with a separate approval.

| Order | Kind | Repository and commit | Folder to remove (below the test home) | Build |
|---|---|---|---|---|
| 1 | `swiftpm_build` | `hayirmatik` at `e59ff91` | `hayirmatik/research/prayer-times/poc-main/.build/out` | `swift build -j 2` |
| 2 | `xcode_build` | `butambenlik` at `18d5db0` | `butambenlik/ios/DerivedData/Build` | `xcodebuild build`, generic simulator destination, `-jobs 2`, no signing; no simulator is started |
| 3 | `next_build` | `giyimvemoda-react` at `ecbf0c1` (Next.js 16.4.6) | `giyimvemoda-react/.next` | `next build` with a copy of the installed `node_modules`; no `.env` file is copied. If the build needs one, stop and choose another project |

- **Before:** memory pressure normal; one hour without a change in the clone, because the guard asks for it; `loadvian artifacts <project>` says "can be rebuilt"; SHA-256 of every file outside the folder.
- **Refusals first:** while the build runs; Next.js also with `next dev` running; after one changed file; wrong code.
- **Interruption, once per kind:** the command is ended with SIGKILL during the deletion, then `cleanup recover`, `artifacts --leftovers` and `artifacts --finish` with a new code.
- **Command:** `loadvian artifacts --remove <folder> --test-home <home>`. The Product Owner types the code.
- **Passed when:** only the folder is gone, every other file is identical, free space measured, the next build works.

### Results, 2026-12-25

Development build of `f80125b` (binaries kept beside the evidence, so later builds did not change them), isolated service per kind, evidence in `build/validation-m21/v4010*/`, not in git. The Product Owner approved each kind with its own card and typed every code. For Xcode and Next.js the clone was copied twice, so that refusal (first copy), interruption (`b`) and full removal (`c`) needed one waiting hour together.

| Check | `swiftpm_build` | `xcode_build` | `next_build` |
|---|---|---|---|
| Removal while the tool runs | 10 attempts during `swift build`, none accepted: `tool_running`, `recent_activity`; one right after it: `recent_activity` | 31 attempts during `clean build`, none accepted: `tool_running`, `recent_activity`, `unreadable`, or the folder was not there | 121 attempts during `next build`, `next dev` and `next start`, none accepted |
| No terminal; wrong text (typed by the agent, approves nothing) | refused, folder unchanged | refused, folder unchanged | refused, folder unchanged |
| One file changed while the right code was typed | refused (`recent_activity`), folder at its place | refused (`recent_activity`), folder at its place | refused (`recent_activity`), folder at its place |
| SIGKILL during the deletion | the same as Xcode (71.2 of 74.7 MB left) | `recover` settled it and named what was left (42.7 of 50.5 MB); finished with a new code | the same (22.3 of 78.4 MB left) |
| Full removal: content | 1,510 files, 72.4 MB, 76.2 MB on disk | 780 files, 47.8 MB, 50.5 MB on disk | 781 files, 76.1 MB, 78.3 MB on disk |
| Full removal: free space of the volume | +76.1 MB | +50.7 MB | +78.3 MB |
| Everything outside the folder, before and after the deletions | 2,927 entries, identical | 3,277 entries, identical | 96,813 entries, identical |
| Next build | succeeded twice; it writes `.build/.lock` anew | both copies succeeded | both copies succeeded |
| Original repository | same commit, index unchanged | same commit, index unchanged | same commit, index unchanged |

**Not tried here:** a code typed after 120 s (automated tests only), a build that starts at the moment of the removal in these projects (for Next.js the 28 timed trials in `docs/phases/m21-production-readiness.md` §3, on a synthetic project), and the approval in the app's window instead of the CLI. The repository of the Xcode project tracks a `.env` file; it was removed from the copy unread before the build.

## V-4009: removal of one runtime

- **Object:** iOS 26.0 (23A343), arm64, 7.99 GB, offered by Apple on 2026-12-25; downloaded only for this check. No simulator is created for it. Its image id exists only after the download, so the removal is a second approval for exactly that id. **Never iOS 26.5 (23F73, `ABC3BBA2…`) or 27.2 (24B8117, `5E0A055B…`);** the trial option refuses both builds.
- **Download (first approval):** `xcodebuild -downloadPlatform iOS -buildVersion 23A343 -architectureVariant arm64`. Needs about 17 GB free while it is installed.
- **First step alone:** `simctl runtime delete <id> --dry-run`. If the parser refuses its output, stop and report.
- **Refusals first:** a booted disposable simulator (with V-4013); the id of iOS 26.5; another build for the same id; wrong code.
- **Command (second approval):** `loadvian maintenance remove-runtime <id> --trial-runtime <id>:23A343 --execute --socket <isolated>`. The installed Loadvian service must not run during it; stopping and starting it is part of that approval.
- **Passed when:** exactly this image is gone, both others are Ready, all simulators are there, free space measured.

**Result, 2026-12-25** (development build of `f80125b`, isolated service, installed Loadvian quit in the ordinary way and opened again afterwards, evidence in `build/validation-m21/v4009/`, not in git). Download and removal were approved separately; the Product Owner typed the code.

| Check | Result |
|---|---|
| Download | iOS 26.0 (23A343) as image `9640235C…`, 15 minutes. **Xcode also made 11 simulators for it by itself**, never booted; the plan had not expected that. They were deleted with the second approval |
| `--dry-run` alone | names exactly this image, deletes nothing |
| Refused | while simulators used the runtime (`device_reference`); the trial option for iOS 26.5 and for a wrong build of this image; wrong text (typed by the agent in a pseudo terminal, approves nothing) |
| First run, right code | refused with `device_not_observed`, nothing changed: the trial had started the service without `--observe-simulators`, so the service could not know the state of the simulators and refused. A mistake of the trial, not of the product |
| Second run, new code | done and checked in under 15 s; exactly this image is gone |
| Free space | +12.2 GB (94.1 to 106.0 million KB). Xcode had reported 8.0 GB, so its size is no upper bound either |
| Everything else | list of runtimes and list of simulators with sizes identical to before the download |
| **Not checked physically** | an interruption during the removal; a running simulator, build or lease at that moment; a code after 120 s; the refusal while the installed service runs. Automated tests only |

## V-4012: by hand

Close the window with ⌘W and the red button; open it from the menu bar panel, the Dock and the Window menu; the same page, no empty window, no second window. VoiceOver and keyboard only: the storage map, the plan, the runtime card, open apps with a reason. English and Turkish.
