# M21 — Storage Recovery & Resource Intelligence: draft scope

Status: **superseded on 2026-12-25:** the Product Owner approved a revised scope (D-423); result in `m21-report.md`. Kept as it was written: No decision, gate or limit changes through this file. IDs are given only when the scope is accepted.

Basis: use of the signed 1.5.0 on the reference Mac and a read-only measurement on 2026-12-25 (`v1.5.0-daily-use.md`).
Labels: [V] verified in source or measured, [A] assumption, [P] proposal, [O] open.

## 1. Problem

- [V] The user wanted 130 to 140 GB free and had 92 GB. Loadvian 1.5.0 could clean at most 4.4 GB of the 38 to 48 GB needed.
- [V] The large items were outside its operations: data of simulators, build output inside projects, leftovers in the temporary folder.
- [V] Two refusals looked like defects, because the reason is not shown: runtimes and browsers.

## 2. Proposed scope

Order is priority. Every deleting or ending operation is built behind a closed gate and needs its own proof, audit and PO decision.

| # | Item | Kind | Basis | Done when |
|---|---|---|---|---|
| 1 | Show why there is no action: a reason and the official way at each runtime; large apps stay in "Open apps" with their reason even without "Show all" | Usability | [V] `RuntimesCard` has no text; `OpenAppsView.swift:90` hides refused apps | Both cases of the daily use explain themselves, EN and TR |
| 2 | Replace the 90-day preview for runtimes by "no simulator uses it" | Usability | [V] `GuidedCleanup` id `runtimes`; a runtime without devices but used lately is probably missed [A] | The text matches the device list |
| 3 | TD-4018: bounded repeat of the whole process check, and "unknown" after a tool has ended is never read as "nothing runs" (`PackageCaches.swift:603`) | Technical debt, first | [V] TD-4018, audit L-3 | An incomplete answer is never accepted; refusals under load are measured before and after |
| 4 | TD-4020: find and remove the layout work of a closed window | Technical debt | [V] about 1 % of a core and 102 MiB after 15 minutes | Back to the values after a new start (0.26 to 0.39 %, 81 MiB) |
| 5 | Storage map: all measured areas and one explicit "could not be measured" amount | Capability | [V] at least 57 GB were unreadable | Partial sums never appear as totals; no Full Disk Access |
| 6 | Goal planner shows what Loadvian cannot clean as "by hand", with the owner's way | Capability | [V] D-295 plans only executable items | The goal says honestly what is missing |
| 7 | Quit a browser that has known helper programs of AI apps below it, after a warning | Capability, narrows a guard | [V] `QuitPolicy.swift:107`; helpers of Claude and Codex | Only helpers proven by path and signature; every other program still refuses; ordinary quit only |
| 8 | Reset a simulator after approval | Capability | [V] one device held 19.4 GB, 13.9 GB of it wallpaper data | Bound to one shut-down device; refuses with a lease, build or test; names the loss of apps and data |
| 9 | Remove a runtime after approval (S-414) | Capability | [V] Apple: Xcode Settings > Components, `simctl runtime delete` | §3 |
| 10 | Build output inside projects, Xcode first, `.next` later | Capability | [V] about 10 GB in eight projects | Only ignored, untracked folders with proof of the tool; test results, archives and symbols are never included |
| 11 | Loadvian's own development leftovers: temporary build copies and old worktrees | Process | [V] 11 copies and 5 worktrees, 14 GB | Clean-up step in the closing of a milestone; no product feature |

## 3. Conditions for removing a runtime

1. Refuse while a simulator uses the runtime, **any** simulator is booted (`simctl runtime delete` shuts booted ones down), a lease, hold, build or test is active, the list is partial or contradictory, or it is the last runtime of its platform.
2. Say what is lost: compatibility tests on that version, and Loadvian's session optimization, which is verified only on iOS 26.5 (23F73).
3. Bind the approval to the identifier of the image and its build number, once. The dry run must name exactly this image. Never `all`, `--outdated` or `--notUsedSinceDays`.
4. Read the list and the free space again afterwards. A runtime that is listed again is not a success.

## 4. Browsers

- Memory is the sum of the footprints of the processes in the app's bundle. For Safari it stays a lower bound, because macOS starts its page processes outside the bundle.
- Advice may use the number of processes and memory. Titles, addresses, profiles, history and cookies are never read.
- Not supported: forced quit, ending or pausing single helpers, opening a debugging port, changing browser settings. Discarding single tabs needs a browser extension and is not proposed.

## 5. Stays outside

AI histories and databases, virtual machines of AI apps, user files, automatic or scheduled cleanup, root rights, Full Disk Access, npm in the gate (TD-4017), force quit.

## 6. Open for the Product Owner

- [O] Is everything one milestone, or items 1 to 4 first as a small correction? Proposal: 1 to 4 first; they change no permission.
- [O] May item 7 narrow the `work_below` guard?
- [O] Disposable devices and runtime for the physical checks of items 8 and 9.
- [O] May session optimization be verified on iOS 27.2 (Q-058)? Without that, removing iOS 26.5 ends the feature on this Mac.
