# M14 — Independent final acceptance review (2026-12-23)

Reviewer: a Claude session that wrote none of the reviewed code, separate from the session that built M13. Accepted by the Product Owner as the final technical review (D-279). The full report in Turkish is a Claude Doc ("Loadvian M14 Bağımsız Nihai Kabul Raporu"); this file is the record in the repository.

- Reviewed code: `e1a286b195ded80f8a2db07512176552e5245eca`; branch tip with documentation `943a74e5dc11ec53bececba6e204f3d2373da566`.
- Verdict: **CONDITIONAL GO** for a signed release candidate with a narrowed scope; NO-GO for this source if cleanup execution had to ship.
- No finding of data loss, unauthorized change or a security hole.

## Checks that were run

| Check | Result |
|---|---|
| Full test run at `943a74e`, debug, once | 863 tests, 0 failures (memory pressure level 2 during the run) |
| `testOptimizationAndCoordinatedWorkExcludeEachOther`, unchanged, 15 runs | 14 passed, 1 failed after 5.5 s |
| The same test with a 15 s wait, 16 runs | 16 passed; one took 10.3 s |
| Release build | `loadvian 1.2.0`, `loadviand 1.2.0 protocol 8` |
| Symbols of the remover, the stager and the showcase in the three release binaries | None |
| Release CLI, `cleanup run` and `cleanup finish` in a marked scratch folder | Both `feature_disabled`; the file stayed |
| Difference `942b32f..e1a286b` and the service difference since the last audits | Read line by line |

Not done: use of the running app by hand, VoiceOver and keyboard, any simulator, real cleanup, signing and notarization. The accepted code of M9 and M10 was not audited again.

## Findings

| ID | Finding | Outcome |
|---|---|---|
| F-01 | Optimization ran in release builds, in the default namespace, without activation or any gate; D-240 ("approved test devices only") was not enforced by code | Gate added, closed (D-278) |
| F-02 | Cleanup execution cannot ship from this source: compiled in debug only, marked test home, isolated namespace, and the service refuses cleanup holds in the default namespace | Scope: plan and preview only (D-279) |
| F-03 | TD-M12-03: the test waits 5 s for evidence renewed at most every 10 s | Test corrected (D-281) |
| F-04 | The version identity was 1.2.0, the same as the installed rc2, with a different protocol; packaging replaced `build/release/notary.json` | 1.3.0, one folder per commit (D-279, D-280) |
| F-05 | Release notes, changelog, README and the CLI help described older states | Updated in M14 |
| F-06 | No statement that MCP results reach the client's model provider | `docs/mcp.md` §5, README, release notes |
| F-07 | Audit records of M9–M11 are not stored in `docs/reviews/`; M12 and M13 had no audit by another model | Narrow Codex audit (D-279); S-3005 |
| F-08 | Storage bar segments are mouse-only | S-3003 |
| F-09 | MCP identifiers may start with `-` | S-3004 |

## Physical checks

| Check | Class |
|---|---|
| V-2508 | Blocks a release that optimizes |
| V-2701, V-2801, V-2901, V-2902 | By hand on the signed candidate |
| V-2505, V-2507, V-2601, V-2602 (execution), V-2603, V-2802, V-2803 | Handled by the narrowed scope or the backlog |
