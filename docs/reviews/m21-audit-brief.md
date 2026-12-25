# Brief for the independent review of M21

For a reviewer that did not write the code: Claude Fable 5.2 in a separate session, or Codex. One review of the whole difference. The reviewer changes no source, opens no gate, deletes nothing real, starts no simulator and does not touch the installed service.

- **Baseline:** `d5216aefe6eec44833f3b0ddc564cf1218c3570c`
- **Candidate:** the source commit named in `docs/phases/m21-report.md` §1. Later commits may change documents only: check with `git diff --stat <candidate> HEAD -- Sources Tests Package.swift scripts benchmarks`.
- **Read first:** `CLAUDE.md`, D-423 to D-433 in `docs/decision-log.md`, `docs/storage-cleanup.md` §11, `docs/simulator-intelligence.md` §6 and §7, `docs/security-model.md` §7.8, `docs/phases/m21-validation-plans.md`.

## Questions, most important first

1. **Gates.** Are `simulatorReset`, `runtimeRemoval` and `developerArtifacts` closed in a release build on every path: CLI, daemon, app, MCP, environment variables? Does `CleanupReleaseGate.packageCaches` still name exactly Composer and SwiftPM?
2. **M10 regression.** `BuildProductsRemover` was generalized (name, layout check, interlock, holder folder). Is its behaviour for DerivedData unchanged, including the order of lock, seal, second check, commit and deletion, and recovery of an interrupted run of 1.5.0?
3. **Repeated process check (D-424).** Can a repeat turn an unsafe or incomplete state into "none"? Can it hide a use seen in an earlier pass? What does an unknown state after a package tool's exit lead to?
4. **Authorization.** Is the single-use approval bound to all that matters? Replay, expiry, a changed plan, concurrent runs.
5. **Runtime removal.** Every condition of the brief; contradictory or partial `simctl` output; the dry run; the last runtime of a platform; iOS 26.5.
6. **Daemon exclusion.** Reset against leases, holds, optimization, builds; runtime removal against everything; the count after the hold; restart of the daemon in the middle.
7. **Recognition of build output.** Find a folder of a person that would be accepted. Links, `..`, case, Unicode, other volumes, nested repositories, `git` index versions, files that are ignored but unique.
8. **Interruption.** End the process after each step of `ArtifactCleanup.run`: is the folder complete at its place, or in `.loadvian-cleanup` with a record, never lost silently?
9. **Planner and map.** Double counting, partial shown as complete, an estimate shown as a gain, anything unsafe recommended.
10. **Browsers.** Does any path end an app that has an agent helper below it?
11. **Closed window.** Does releasing the views stop any safety monitoring or lose an open approval?
12. **iOS 27.2 (D-433).** Does the evidence in `docs/simslim-integration.md` §11.7 carry the two new rows, including the steps not run on the iPad? Can the added waiting (`leaveReadings`, `whileListRefreshes`) turn a wrong state into success or outlive an approval?
13. **Claims.** Do report and performance document say only what was run?

## Allowed checks

Full test run on a quiet Mac, own tests in a private folder, read-only commands (`map`, `artifacts`, `maintenance` without `--execute`), an isolated service. Result as in `docs/reviews/m20-independent-review.md`: findings with severity, file and line, scenario; then GO, CONDITIONAL GO or NO-GO separately for technical acceptance, each new gate, and signing readiness.
