# M21: plans for the physical checks

Status: **V-2505 and V-4008 were run on 2026-12-25 with the PO's approval (results below). V-4009 to V-4012 are plans; none of them was run.** V-4013 is described with the order of all open checks in `docs/phases/m21-production-readiness.md`. Synthetic tests are no physical evidence. Each run needs the Product Owner's approval for the exact object named in it.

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

## V-4009: removal of one runtime

- **Object:** a runtime downloaded only for this check, no simulator uses it. **Never iOS 26.5 (23F73) or 27.2.** Needs a separate approval for the download (about 8 GB) and for the removal.
- **First step alone:** the dry run, to see its real output. If the parser refuses it, stop and report.
- **Refusals first:** any booted simulator; a simulator that uses the runtime; iOS 26.5 (`required_by_loadvian`).
- **Passed when:** exactly this image is gone, all others are there, free space measured.
- The development gate refuses runtimes today; the trial path must be added and reviewed before.

## V-4010: build output of real projects

- **Object:** one project per kind, chosen by the PO; a clean git state and a build that can be repeated.
- **Prepare:** `loadvian artifacts <project>` shows it as "can be rebuilt". Checksums of everything outside the folder.
- **Refusals first:** during a running build; with a dev server running; after a changed file.
- **Passed when:** only the folder is gone, checksums outside are equal, free space measured, the next build of the project works.
- Needs TD-4021 first.

## V-4012: by hand

Close the window with ⌘W and the red button; open it from the menu bar panel, the Dock and the Window menu; the same page, no empty window, no second window. VoiceOver and keyboard only: the storage map, the plan, the runtime card, open apps with a reason. English and Turkish.
