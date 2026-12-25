# M21: brief for the review of the difference after the independent review

For the reviewer of `docs/reviews/m21-independent-review.md` or another session that did not write the code. **Only the difference**, not M21 again. Same limits as in `docs/reviews/m21-audit-brief.md`.

- **Reviewed before:** `31bd4280e76e850e3462e9656ab06b3d6b4bd9a7` (CONDITIONAL GO)
- **New candidate:** `4d922f92367b3f4c5e062c2775998a39e250186d`
- `git diff 31bd428 4d922f9 -- Sources Tests` (16 files). Later commits change documents only. Decision: D-434.

| Finding | Answer | Check |
|---|---|---|
| F-1 Medium | Fixed. `GitIndex` reads versions 2 and 3 entry by entry and compares names in one form, without regard to case. Anything not understood is "unknown" and refuses | Can an index of git be read as "not tracked" although it tracks the folder? Extensions, sparse index, submodules, long names, SHA-256 |
| F-2 Low | Fixed. The approval is granted before the question | Is there a way to run without the typed code now that the approval exists earlier? |
| F-3 Low | Fixed. More keys and office documents refuse; the document names the exact list. Plain text (`.txt`, `.md`) stays accepted, because build tools write it | Does list and document agree? |
| F-4 Low | Fixed for debug builds only. Symbols of a release build still refuse, following D-298 | Is the Xcode rule and DerivedData unchanged? `BuildProductsRemover` got a parameter with the old rule as default |
| F-5 Low | Fixed. "at least" in the app and in the CLI | – |
| F-6 Low | Document corrected, code unchanged | – |
| F-7 Low | Deferred: TD-4021 now covers the reset and runtime removal too. It must be closed before any of the three gates opens | Is deferring acceptable with closed gates? |
| F-8 Low | Fixed: three router tests. Each of the four removals named in the review was repeated and is now found | `RequestRouter.activeWork` is a new internal variable for the test of the second count |

Open checks from the review are recorded as V-4013. No gate was opened.

## Outcome (added 2026-12-25 by the implementing session; the reviewer's own pages are unchanged)

- Review: `docs/reviews/m21-r1-independent-review.md`, technical GO at `4d922f9`, all three gates NO-GO, one new Low finding (N-1, TD-4028).
- The reviewer was another model of the same provider in a separate session. No audit across providers was done.
- The Product Owner accepted `4d922f92367b3f4c5e062c2775998a39e250186d` as a development version (D-435), F-7 and N-1 stay open.
