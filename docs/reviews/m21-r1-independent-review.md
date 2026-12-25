# M21-R1 — Independent review of the difference

Date: 2026-12-25 · Reviewer: Claude Fable 5.2 (`claude-fable-5-2`, as reported by the session), the session that wrote `docs/reviews/m21-independent-review.md` and none of the code · Reviewed before: `31bd4280e76e850e3462e9656ab06b3d6b4bd9a7` · New candidate: `4d922f92367b3f4c5e062c2775998a39e250186d` · Brief: `docs/reviews/m21-r1-audit-brief.md`

Only the difference was reviewed, as a continuation of the first review. This page is the only file the reviewing session wrote in the repository for this round; it changed no source, committed nothing and fixed nothing. There was no audit by a model of another provider. Acceptance is the Product Owner's decision.

Statements are marked **verified** (run or read by the reviewer), **assumption** or **open**.

## 1. Decisions

| Decision | Result at `4d922f9` | Before, at `31bd428` |
|---|---|---|
| Technical acceptance of M21 as a development version | **GO** | CONDITIONAL GO |
| Compatibility row iOS 27.2 (24B8117) iPhone | **GO** | GO |
| Compatibility row iOS 27.2 (24B8117) iPad | **GO**, with V-4013 open | CONDITIONAL GO |
| Gate `CleanupReleaseGate.simulatorReset` | **NO-GO** to open; stays closed | NO-GO |
| Gate `CleanupReleaseGate.runtimeRemoval` | **NO-GO** to open; stays closed | NO-GO |
| Gate `CleanupReleaseGate.developerArtifacts` | **NO-GO** to open for any provider; stays empty | NO-GO |
| Signing readiness of a 1.6.0 candidate | **CONDITIONAL GO**, with all three gates closed | CONDITIONAL GO |

Findings of the first review: 6 closed in source (F-1 to F-5, F-8), 1 closed in the document (F-6), 1 deferred and still open (F-7, Low).
New findings: Critical 0 · High 0 · Medium 0 · Low 1 (N-1).

- **Technical acceptance** is GO because the only Medium finding is closed and verified against real `git`, the fixes brought no defect that was found, and the two open Low items (F-7, N-1) cannot be reached with the gates as they are.
- **iPad row:** the condition of the first review was to record the steps that were not run; they are recorded as V-4013. The physical evidence itself is unchanged, and so is the limit named before: the trials ran on the working copy shortly before `31bd428` (**assumption** that the binaries were the same). The difference touches no optimization code (**verified**).
- **Gates:** nothing in the difference adds evidence for opening one. Still required: TD-4021 (F-7) for all three; V-4013 (interactive reset with the typed code) for the reset; V-4009 and the real output of `simctl runtime delete --dry-run` for the runtime removal; V-4010 and TD-4022 for each artifact provider.
- **Signing readiness:** conditions as before: the gates unchanged, the checks by hand (V-4012, V-2901) and the long run (V-4011) done or accepted as open by the PO, and the PO's acceptance of an exact SHA. A public release was not in scope.

## 2. Scope (verified)

- `31bd428` is an ancestor of `4d922f9`, and `4d922f9` of HEAD `98668b9`.
- `git diff 31bd428 4d922f9 -- Sources Tests Package.swift scripts benchmarks`: 16 files, +306/−24 (9 source files and one new, `Sources/StorageKit/GitIndex.swift`; 6 test files).
- `git diff 4d922f9 98668b9`: 8 files, documents only (`CLAUDE.md`, decision log, report, backlog, the brief, three technical documents); empty for sources, tests, package, scripts and benchmarks.
- The commit `c76853d` holds the first review as the reviewer wrote it; the file is unchanged since.
- Gates in the candidate: `packageCaches == ["composer", "swiftpm"]`, `simulatorReset == false`, `runtimeRemoval == false`, `developerArtifacts == []`. The difference does not touch `Sources/IPCKit`.

## 3. What was run

Everything ran in the private copy outside the repository, brought to `git archive 4d922f9` and compared with it, with `-j 2` and two test workers at normal memory pressure. No daemon was started; no simulator, runtime, real cache, real project or foreign process was touched. Git repositories for the probes were created in a temporary folder and removed, with the user's git configuration switched off.

| Check | Result |
|---|---|
| `swift build -j 2 --build-tests` | exit 0 |
| `swift test -j 2 --parallel --num-workers 2`, one full run | **1037 tests, no failure**, exit 0 |
| Skipped tests (serial run of the same build) | 1020 passed, **17 skipped**, 0 failed, exit 0. The report's figures are confirmed |
| The four changes that survived in the first review, each applied alone | **all four are found now**, see F-8 |
| Seven further changes to the new code, each alone | five found, two survive, see N-1 |
| Own probes of the index reader with real `git` (5 tests) | see F-1 |
| Own probes of the SwiftPM symbol rule and the new name list | see F-3, F-4 |

The private copy was restored after every change and compared byte by byte with the candidate.

## 4. The findings of the first review

| No. | Severity | State | Result |
|---|---|---|---|
| F-1 | Medium | **Closed** | Verified with real repositories |
| F-2 | Low | **Closed** | Verified by reading and by the new test |
| F-3 | Low | **Closed** | List and document agree |
| F-4 | Low | **Closed** as decided (debug only) | Verified |
| F-5 | Low | **Closed** | Verified |
| F-6 | Low | **Closed** (document) | Sentence matches the digest |
| F-7 | Low | **Open, deferred** to TD-4021 | Acceptable while the gates are closed |
| F-8 | Low | **Closed** | All four removals are found |

### F-1 — index reader (`Sources/StorageKit/GitIndex.swift`)

Read line by line against git's index format (40 bytes of metadata, 20 of hash, 2 of flags, 2 more with the extended flag in version 3, the name, one to eight zero bytes up to a multiple of eight from the start of the entry). Offsets, the length field, the padding and the handling of names of 4095 bytes and more are correct. Only the number of entries the header names is read, so the extensions behind them are not looked at.

Probed with indexes written by `git` itself:

| Case | Answer | Expected |
|---|---|---|
| Tracked folder below a name stored decomposed (`Bu\u{0308}ro`), asked in decomposed, composed and upper-case form | tracked | tracked |
| Turkish `İş`, decomposed and composed | tracked | tracked |
| Tracked, asked in another letter case | tracked | tracked |
| Untracked `dist` next to tracked `distx/`, `dis/`, `dist.txt`, `a/dist-old/` | not tracked | not tracked |
| Version 2 with tree cache and untracked cache | tracked / not tracked correct | — |
| Version 3: intent-to-add, skip-worktree | correct | — |
| Submodule entry (`160000`), folder inside it | tracked | tracked (refuses) |
| An entry with a name of 5000 bytes before the wanted one | correct | — |
| Sparse index: folder inside a folder entry (`away/`) | tracked | tracked |
| Version 4 | unknown | unknown |
| Split index | unknown | unknown |
| SHA-256 repository | unknown | unknown |
| Worktree (`.git` is a file) | unknown | unknown |
| The index cut at every length from 0 to its end (1064 cases), asked for a tracked folder | never "not tracked" | never |
| Every single byte of the entries inverted (1044 cases) | never "not tracked" | never |

"Unknown" refuses in `ArtifactGuard`. No case was found in which an index of git reads as "not tracked" although the folder is tracked.

Observations, no finding:

- The reader does not check the checksum at the end of the file. With one to four random bytes written into the entries, 117 of 20,000 damaged copies answered "not tracked" for a tracked folder; these are copies in which the bytes of that very name changed into another valid name. Git refuses such a file. Checking the SHA-1 at the end would close this; the scenario needs a damaged index on disk.
- The implementing session states that the reader was compared with `git` on 37 real repositories. This was **not repeated**: it would mean reading real projects.

### F-2 — approval before the question

`Sources/SRMCLI/MaintenanceCommands.swift:60-62`: the approval is granted, then the question is asked, and a declined answer returns before `service.run`. The approval lives only in this process and is bound to the digest; without the confirmation nothing uses it. `testACodeTypedTooLateStartsNothing` moves the clock inside the question: 121 s give `approval_invalid` with no command and no hold, 119 s run. The corrected document (`docs/simulator-intelligence.md`, "counted from the moment the plan is shown") matches. See N-1 for the declined answer.

### F-3 — names that refuse

The extension list in `ArtifactGuard.userContent` together with `BuildProductsLayout.isProtected` equals the list in `docs/storage-cleanup.md` §11, entry by entry. Probed: `.pem`, `.p8` and `.key` refuse with `protected_content`; `notes.txt` is accepted, as the document now says in bold. The residual risk in `docs/security-model.md` §7.8 names this case.

### F-4 — SwiftPM symbols

`debug/App.dSYM` no longer blocks; `release/App.dSYM`, a `.dSYM` deeper inside `debug/` and `App.dSYM.zip` still give `distribution`. The Xcode rule is unchanged: `BuildTreeInspector.entries` and `BuildProductsRemover` keep the old rule as the default, and only the SwiftPM provider passes the new one. The released M10 path (build output of an Xcode project) therefore behaves as before. A package built for release stays refused; this is the recorded choice of D-434.

### F-5 — lower bounds

`StorageMap.isLowerBound` marks a group that contains a partly read or unreached place, and every group when the scan stopped early; the app shows "at least" for the group and for the measured total, the CLI for the group (it prints no overall total). Places that were never meant to be read stay rows of their own and do not mark a sum.

### F-7 — deferred

TD-4021 now names the reset and the runtime removal and says "needed before any of the three gates is opened". Deferring is acceptable: an operation that would need recovery cannot start in a build with the gates of this candidate. It remains a blocker of each gate.

### F-8 — daemon checks

Each change applied alone, `--filter CleanupCoordinationTests`:

| Change | Found by |
|---|---|
| `requireQuiet` removed from `cleanup.reserve` | `testMaintenanceIsRefusedByTheServiceItselfWhenSomethingUsesASimulator` |
| `requireQuiet` removed from `cleanup.begin` | the same test |
| Second count of workloads after the hold switched off | `testARuntimeRemovalCountsWorkAgainAfterTheHold` |
| Lease check of a runtime removal narrowed to its target | `testARuntimeRemovalWaitsForALeaseOnAnyDevice` |

`RequestRouter.activeWork` is an internal variable whose default is the previous expression; no production code sets it.

## 5. New finding

### N-1 (Low) — two guards of the new code are not held by a test

| Change that no test finds | Place | Tests run |
|---|---|---|
| The answer to the confirmation is ignored (`_ = confirm(…)`) | `Sources/SRMCLI/MaintenanceCommands.swift:62` | all 210 of `SRMCLITests` |
| An entry whose name is not valid UTF-8 is skipped instead of answering "unknown" | `Sources/StorageKit/GitIndex.swift:33` | all 270 of `StorageKitTests` |

- **Why it matters:** the code is correct today. Since F-2 the approval exists before the question, so the `guard` on the answer is the only thing between a declined question and the command; a later edit that loses it would pass the suite. For the second: git can hold names in another encoding (for example Latin-1 from an old repository), and skipping such an entry would read a tracked folder as "not tracked".
- **Reach today:** none; both paths are behind closed gates.
- **Suggested fix:** one test that declines the question and expects no command and no hold; one index with a name that is not UTF-8 and the expectation "unknown".

## 6. Not checked

- Everything listed in §6 of the first review stays unchecked: V-4009 to V-4012, now also V-4013; no simulator was used; performance was not measured again; no signed build; no checks by hand.
- The comparison of the index reader with 37 real repositories (claim of the implementing session).
- `benchmarks/tests/run_tests.sh` and the push guard self-test were not run again; the difference does not touch them.
- The "at least" texts in the app in English and Turkish were not looked at on screen; the key `map.atLeast` exists in the string catalog.
- Whether the comparison of names equals the one of APFS for every script. Tested were Latin letters with marks and Turkish letters; a difference could only arise for a folder whose name changed its case after it was tracked.
