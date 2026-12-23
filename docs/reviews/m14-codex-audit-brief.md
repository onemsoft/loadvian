# M14 — Brief for the narrow Codex audit

Date: 2026-12-23 · Branch: `claude/project-thread-ytrfog` (local, not pushed) · Audit the commit named in the request; it must contain this file.

The Product Owner accepted `docs/reviews/m14-independent-review.md` as the full technical review (D-279). This audit is deliberately narrow. Do not repeat the full review, do not run the full test suite more than once, and do not start a daemon on the default state directory, touch the installed app, or boot, create or change a simulator.

## Scope

1. **The M12 to M13 difference** (`942b32f..e1a286b`): presentation only was the claim. Confirm that no engine, gate, approval condition, IPC method or store schema changed, and that the review mode (`LOADVIAN_SHOWCASE`) cannot be reached in a release build.
2. **F-01 and its fix** (`943a74e..24c1e7c`, D-278): `OptimizationReleaseGate.defaultNamespaceExecution` is `false`.
   - Can any path stop services of a simulator in the default namespace while the constant is `false`? Check `reserveOptimization` (`Sources/SRMDaemon/LeaseAuthority+Production.swift`), `begin`, `finish`, `reconcile`, the CLI (`loadvian optimize run|restore|recover`) and the app.
   - Restore, recovery and reading must stay available with the gate closed. Is that true, and can "restore" be abused to stop anything?
   - Can a client, an environment variable, a file or `loadvian mcp` change `optimizeAvailable` or `optimizeInDefaultNamespace`?
   - An older service (IPC 8 without `optimizeAvailable`) with a newer client, and the reverse: fail closed?
3. **Development-only paths added in M14** (`8dffb21..HEAD`, D-282): the app's use of the test home for optimization (`AppModel+Cleanup.swift`, `optimizationService()`), and `loadviand --observe-simulators`. Can either be reached in a release build or in the default namespace?
4. **Remaining security risks named by the review** (F-02 to F-09 in the review document): is each one either fixed, or recorded with a reason in `docs/product-backlog.md` (S-3001 to S-3007)? Name any that is neither.
5. **Release gates:** cleanup execution compiled out of release builds (`cleanup run`, `cleanup finish` answer `feature_disabled`); no remover or review-mode symbols in the release binaries; `scripts/release/package-release.sh` refuses a dirty tree and an existing output folder and records the source commit (D-280).
6. **TD-M12-03** (D-281): the change is in the test only. Does the longer wait hide a product defect, or is the refusal during the interval the safe direction as claimed?

## Evidence available

- Full run at `8dffb21`: 865 tests, 0 failures. Later commits change the app's wiring for development builds, one development-only daemon option and documents.
- Physical check V-2508: `docs/simslim-integration.md` §11.4. One item there is stated as not isolated; say whether the remaining evidence (V-2506, unit tests) is enough for it.

## Addition of 2026-12-23: the final change (priority)

The Product Owner instructed to bind stop commands to one start, to open the gate if that is verified, and to have the final change audited in a targeted way. Compare `40325aa` with the commit named in the request. This part comes first; points 1 to 6 above stay as they are, except that the gate is now open.

A. **Binding (D-284)**, `Sources/ProviderKit/SessionOptimizer.swift`, `runBound`, `SessionProcesses.live`:
   - Can a stop command be resumed that is not a direct child of the approved `launchd_sim`, or after that process stopped being the simulator's start? Consider pid reuse, two `launchd_sim` for one UDID, an unreadable process list, a leftover suspended command from an earlier run, and four commands at once.
   - Can `signal` reach a process Loadvian did not create? It accepts `SIGCONT` and `SIGKILL` only and re-reads start time, parent and arguments. Is the remaining window (identity check to `kill`) acceptable?
   - The clean-up of a command created under a new start (same arguments, stopped, started since): can it end a foreign process?
   - Every path that is not "resumed": does it report something the service treats as uncertain or as nothing started, never as success?
   - Cancellation, the 10 s wait and the 60 s command timeout: can a command stay running unobserved?
B. **Gate (D-285):** `defaultNamespaceExecution = true`. Is `OptimizationCompatibility` still the only way in, with one row (iOS 26.5 23F73, iPhone)? Anything that widens it?
C. **S-3007:** `OptimizationJournaling.unfinished()`, `SimulatorFacts.make(unfinished:)`, `CLIDependencies.unfinishedOptimizations`, the app's `OptimizationModel.unfinished`. Read-only? Any path where an unfinished operation is still offered for optimizing?
D. **Evidence:** `docs/simslim-integration.md` §11.5 and `testFStopCommandsAreBoundToOneStart`. Is the claim "nothing reached the new start" supported by what the test asserts?
E. The cleanup execution gate must be untouched by this change.

## Expected output

For each of the six points: verified, not verified, or defect, with file and line. Then one verdict for the question "may 1.3.0 ship with `defaultNamespaceExecution = true` for the verified runtime (iOS 26.5 23F73, iPhone)": yes, yes with conditions, or no, with the reason. Findings are checked against evidence before they are closed.
