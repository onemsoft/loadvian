# M20-R1 — Brief for the second independent audit

Candidate: `735a406c1951333048627e919ab30e499fd2daf4`, branch `claude/project-thread-wrh08v`. Compare `221e1fc..735a406`. Later commits change documents only; check with `git diff --stat 735a406 HEAD`. First audit: `m20-independent-review.md`. Report of the implementing session: `../phases/m20-r1-report.md`. Its statements are claims to be checked.

| Finding | Where | Question |
|---|---|---|
| F-1 | `Sources/StorageKit/OpenHandleScanner.swift`, `BuildProductsRemover.swift` (`finishRemoving`), `Tests/StorageKitTests/OpenHandleScannerTests.swift` | Is there any path on which an incomplete answer of the kernel becomes "not in use" before a deletion? Does a deletion ever depend on flavor 22? |
| F-1, exception | `ProcessPass.descriptors` | `EPERM` for one open file is accepted for programs on the sealed system volume. Is that bounded enough? |
| F-2 | `Sources/StorageKit/PackageCaches.swift` (`judge`, `isExpectedRest`, `observe`), `CleanupAuthorization.swift`, `CleanupRunSummary.swift`, `StorageView.swift`, `CleanupCommands.swift` | Can anything approved stay behind under "Deleted"? Are the files a tool keeps named correctly for the checked versions? |
| F-3 | `scripts/validation/cache_trial.py`, its tests, `docs/phases/m20-real-world-validation.md` | Can a run overwrite or silently truncate evidence? Is the lost scope described completely? |
| Limits | `Sources/IPCKit/CleanupMessages.swift` | Every package tool still closed; trial paths refused by the release build |

Known and not solved: TD-4005, TD-4011 (compatibility), TD-4012, TD-4013, TD-4015, V-4007. The discovery became slower on purpose (1.3 s, target 2 s).

Limits for the auditor: read-only. No cleanup of a real cache, no simulator, no change of `build/pilot-m20`, `/private/tmp/loadvian-m20` or `build/validation`, no push.
