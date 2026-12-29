# Intelligent Resource Optimization (v1.4.0 plan)

Status: **plan accepted (D-289); M15-B conditionally accepted at `f2aae05` (D-293); M15-C implemented (D-294 to D-298), V-2601 open.** Written in M15-A, 2026-12-24: research and planning only: no production code, gate, store or host data was changed, and no host scan was run. Every item needs Product Owner approval of its milestone.
Naming: "M15" alone means the public release of v1.3.0 (closed, D-288). The milestones here are always written **v1.4.0 M15-A, M15-B, M15-C**, then M16–M18.
Labels: [V] verified in source, tests or official documentation, [C] community source, [A] assumption, [P] proposal, [O] open.

## 1. Result

1. **Real disk cleanup can ship in v1.4.0 for one category: the build output of Xcode projects.** The engine exists and passed physical tests in a test home (`storage-cleanup.md` §10). Opening it needs more than the gate: seven changes and three checks (§4).
2. **Smart Optimize can be built on the existing planner, advisor and executor** (§7). With one executable category a 10 or 20 GB goal is often out of reach; the plan then has to say so.
3. **Loadvian can free memory only by ending something that uses it.** Session optimization (released) and, after a PO decision, shutting down an idle simulator and asking an app to quit normally are workable. Nothing else is (§6).
4. **Most of the large AI tool data stays protected.** In the M8-A measurement the largest groups were histories, checkpoints and VM images (`ai-workspace-intelligence.md` §4), not caches.
5. **Found on the way:** `SimSlimTrust.releases` accepts only SimSlim 0.16.0, while upstream is at 0.19.0 [V]. Someone who installs it today cannot optimize with v1.3.0; only restoring works (TD-M9-01, raised to P0).

## 2. Baseline [V]

| Item | Value |
|---|---|
| `origin/main`, working branch | `1a723520284fc5d72526382d2193a4796f394fa2`, clean tree |
| Local `main` | `cfc0728`, behind; not touched |
| Tag `v1.3.0` | commit `3663bde`, same on the remote; binary from `0510304` (D-288) |
| Installed app | `/Applications/Loadvian.app` 1.3.0 |
| Host | macOS 27.3.1, Xcode 27.3 (27C47), the only build in `BuildToolchain.verified` |

Reused evidence, not repeated: M8 storage map, M9 session optimization (V-2501, V-2504, V-2506–V-2508), M10 physical runs (§10.7–§10.9), M11 engine tests, M14 review.

**Components to reuse**

| Need | Existing component | Change |
|---|---|---|
| Scan, sizes, classification | `StorageKit` scanner, `StorageInventoryBuilder`, `ProtectionRules` | None |
| Candidates and blockers | `CleanupReviewBuilder` | Activity window (§4, item 5) |
| Approval, execution, recovery | `CleanupApprovalBook`, `CleanupExecutor`, `BuildProductsRemover`, `CleanupReconciler` | Authorization of the namespace |
| Records | `FileCleanupJournal`, `BuildManifest` | Retention |
| Holds against builds and leases | `CleanupReservationBook` in `loadviand` | Namespace rule in `RequestRouter` |
| Disk result | `VolumeSpace` | None |
| Advice and goal plan | `AdvisorKit` | One pure function (§7) |
| Memory, CPU, swap, process identity | `ResourceKit`, `HostIntelKit` (`ProcessIdentity` = PID + start time) | None for measuring |
| Simulator power | `LeaseAuthority.power` (managed devices only), `OptimizationJournal` pattern | New hold operation (§6) |

No new daemon, second planner, AI API or dependency.

## 3. Competitive intelligence

Repositories read at the given commit on 2026-12-24. Ideas only: no code, text, rule list, image or interface is copied. **Mole is GPL-3.0**: it is neither linked, bundled nor ported.

| | SimSlim | SimCleaner | poo | Mole | Loadvian 1.3.0 |
|---|---|---|---|---|---|
| License | MIT | MIT | MIT | GPL-3.0 | MIT |
| Version read | v0.19.0 (2026-12-23), `8261bb5` | Pro v1.0 (2026-10-14), `3c64540` | v0.1.29 (2026-12-17), `e4e84d5` | V1.78.0 (2026-12-23), `96c16f3` | – |
| Maintenance | Very active | No commit since the release | Very active, young | Very active | – |
| Disk scope | Caches, logs, tmp inside one simulator | DerivedData, device support, tool simulators, agent workspaces, runtimes (Pro) | Broad: builds, worktrees, caches, AI tools, simulators | Whole Mac, many developer caches | Plan and preview only |
| Memory | Disables simulator services, also in the running session; on-demand mode | None | None | Read-only diagnosis | Session optimization (iOS 26.5 iPhone) |
| Active use | Simulator state | Simulator must be shut down; project by `LastAccessedDate`; no check for a running Xcode or build found in the source | Process list with working folder and arguments; running builds are never cleaned | Process names, checked again before deleting | Service hold, process check, build database lock, open files |
| Before deleting | Fixed categories inside `data` | Folder identity and date read again | Descriptor-relative delete, no symlinks, staging with recovery | Guarded paths, owner's command preferred | Approved list of every entry, sealed staging, durable recovery |
| Automation | – | – | Schedules, low-disk trigger, agents can clean through MCP | Command line, dry run | Never without a person; MCP only reads |

**Ideas taken**

- *poo:* group by "what does it cost me to lose this" and free up to a goal, cheapest first; then drop picks the goal does not need. Fits our `RecreationCost`.
- *SimCleaner:* an age window for projects, and shared DerivedData folders never preselected.
- *Mole:* the tool that owns a cache should clean it; a cache is defined by how it comes back, not by its name. Yarn Berry's global cache is read directly by Plug'n'Play projects and is therefore not disposable.
- *SimSlim:* never touch runtimes; treat required Siri assets as measured only, because iOS downloads them again.

**Ideas rejected:** scheduled or agent-triggered deletion, reading process arguments of other tools (Q-021), age alone as proof of inactivity, administrator rights.

**Where Loadvian differs:** it coordinates builds and simulators, so it can hold them off while it works, and it proves each result. Its disadvantage is breadth; v1.4.0 should not try to match poo or Mole there.

## 4. Production cleanup readiness

**Why opening the gate is not enough.** Four independent places refuse today, and a release build does not even contain the code [V]:

1. `Package.swift` defines `LOADVIAN_CLEANUP_EXECUTION` for debug builds only (five targets).
2. `LiveCleanupSystem.remover()` returns nothing without a marked test home.
3. `CleanupRunConditions.isolatedNamespace` must be true, in app and CLI.
4. `RequestRouter` refuses `cleanup.reserve` in the default namespace (D-158).

### 4.1 Minimum changes

| # | Change | Why | Acceptance |
|---|---|---|---|
| 1 | **One release gate** in `IPCKit`, like `OptimizationReleaseGate`, used by service, app and CLI. It allows only `delete_build_products` in the default namespace. Closed until M18 | Four separate conditions could drift apart | With a closed gate every entry point refuses; with an open one all other operations still refuse |
| 2 | **Separate the compiled code.** The build output remover may enter release builds; Trash staging and the test seams stay debug only | Release builds must not contain unreleased removal paths (D-155) | Test on the release configuration |
| 3 | **Namespace rule** replaced, not removed: a production hold needs a verified app or CLI peer from the same installation as the service | A development build must never hold or delete production work | Development client against a default-namespace service is refused |
| 4 | **Record retention, TD-M10-02** (§4.2) | Without it cleanup stops for good when 512 MB are used, and lists of file names stay forever | §4.2 |
| 5 | **Activity window for projects.** Today only the last hour counts as recent [V]. Preselect only projects unused for 14 days or more; younger ones can be chosen by hand | One hour does not protect a project in current use | Unit tests; `LastAccessedDate` missing means "unknown", never "old" |
| 6 | **Downgrade rule** (§4.3) | v1.3.0 can open the store but cannot finish a v1.4.0 cleanup | §4.3 |
| 7 | **Pilot path for V-2601:** a development option that names exactly one real project folder, uses an isolated service and nothing else | Today the first real folder could only be tried by opening the gate for all | Any other folder is refused |

Unchanged and sufficient [V]: single-use approval bound to plan, folder identities, digest of all contents and Xcode build, valid for 5 minutes; write lock on `build.db` against active builds; `recover`, `verify` and `finish`.

**Accepted limits that the PO has to confirm with the gate** (`storage-cleanup.md` §10.2): the first moments of a build before it opens its database; processes of other users; a hostile process of the same user. Cleaning needs Xcode closed, since any running Xcode refuses.

### 4.2 Retention (TD-M10-02) [P]

Records are small; lists are large and contain file names. They are treated separately.

- A **list** may be removed when all of this is positively known: the record is `finished` and has no leftover; the service answered and holds neither this operation nor one that continues it; no staging entry of its token exists; no other record refers to it.
- A **record** follows the same rule but is kept as history until the user deletes it.
- Unknown at any point means keep. An unreadable record keeps everything it could refer to.
- One exclusive lock on the journal folder covers retention and the start of an operation, so that two processes cannot pass each other. The conditions are read again under the lock.
- Only the user starts it: Storage page and `loadvian cleanup prune`, with number and size shown first. No automatic removal (keeps D-257).

Acceptance: tests with two processes, a crash between every two steps, an unreachable service, an unreadable record and a pending `finish`.

### 4.3 Recovery and downgrade

| Going back to | While a cleanup is unresolved | Otherwise |
|---|---|---|
| v1.2.0 rc2 or older | Refuses the store (fence, D-224) [V] | As documented today |
| v1.3.0 | Opens the store. Its release build has no code to put back or finish; the hold stays and coordinated builds wait. Nothing is lost [V from source] | No schema change planned, so no migration |

Rule: resolve open cleanups in v1.4.0 before going back. The app says so while one is open, and `docs/upgrade-and-rollback.md` gets the step. A new fence value is not proposed: v1.3.0 fails safely.

### 4.4 Measuring real gain

Three values stay apart: estimate (upper bound), allocated size of what was deleted, observed change of free space on the same volume. Only the last two are results. Snapshots, clones and other activity can make the observed value smaller or larger; the text says so. Open: no test with a local Time Machine snapshot present (V-3102).

### 4.5 Open checks

| ID | What | When |
|---|---|---|
| V-2602 | Cleanup screens by hand in a test home, EN and TR: selection, approval, result, interrupted deletion, prune | M15-B |
| V-2601 | First real project folder, chosen and approved by the PO, then rebuild | M15-C |
| V-2603 | Lock and rebuild check for each new Xcode build. 27C47 is done. Until a new build is verified, cleaning stops with a clear message | Each Xcode; before M18 |

## 5. Cleanup capability matrix

Decision: **Execute** = Loadvian deletes after approval. **Spike** = may become executable after the named proof. **Guide** = Loadvian shows size and the official command; the user runs it. **Protected** = shown at most, never offered.

Common to all rows: only fixed roots of the current user, no symlinks, one volume, size as allocated upper bound, result as observed free space.

### 5.1 Xcode and simulators

| Category | Known root | Source and version | Comes back | Evidence of active use | Method | Side effects | Accepted when | Decision |
|---|---|---|---|---|---|---|---|---|
| Build output of a project | `DerivedData/<Name>-<hash>/Build` | Xcode 27.3 (27C47) | Yes, rebuilt [V] | Service hold, processes, `build.db` lock, open files | Existing remover | Next build is a full one; dSYMs of distributed builds are lost | §4 complete | **Execute** |
| Index of a project | `…/Index.noindex` | Xcode | Yes, reindexed [A] | No lock known | – | Slow editor until reindexed | Lock or closed-Xcode proof plus reindex check | Spike, P2 |
| Logs, test results, coverage | `…/Logs`, `ProfileData` | Xcode | **No** | – | – | Evidence lost | – | Protected |
| Package checkouts | `…/SourcePackages` | Xcode, SwiftPM | Download; private packages need access | No lock known | – | Offline builds fail | – | Protected |
| Module, SDK stat and symbol caches | `DerivedData/ModuleCache.noindex`, `SDKStatCaches.noindex`, `SymbolCache.noindex` | Xcode | Yes [A] | **Shared by all projects**; no per-project proof | – | Slower next build everywhere | All Xcode and Swift processes closed, repeated proof that a build recreates it | Spike, P2 |
| Compilation cache | `DerivedData/CompilationCache.noindex` | Xcode | Yes [A] | As above | – | As above | As above | Spike, P2 |
| Unavailable simulators | `CoreSimulator/Devices/<UDID>` | `simctl` | **No**, app data is lost | `isAvailable` false, shut down, no lease, not pinned | `simctl delete <UDID>`, exact UDID; never `unavailable` or `all` | Test data gone | Q-051 answered; race measured on disposable devices | Spike, M16 |
| Unused, available simulators | Same | `simctl` | No | Last use is no proof of being unwanted | – | As above | – | Protected (review only) |
| Unused runtimes | System-managed images | `simctl runtime` | Download of several GB | Device list complete, no device uses it | `simctl runtime delete <id> --dry-run`, then the user | The command **shuts down booted simulators of that runtime** [V: `simctl help`]; older versions may no longer be offered [A]; reports of runtimes coming back [C] | – | Guide |
| Preview simulators | `Xcode/UserData/Previews` | Xcode | Yes, by Xcode [A] | Xcode closed, device shut down | `simctl --set` with exact UDID | Previews start slowly once | Shut-down state readable per device set; recreation shown | Spike, M16 |
| XCTest clones | `Developer/XCTestDevices` | Xcode | Yes, by parallel tests [A] | No `xcodebuild` or `xctest`, shut down | As above | None known | As above | Spike, M16 |
| CoreSimulator caches (dyld) | `CoreSimulator/Caches` | CoreSimulator | Yes, slowly | Shared by all simulators | – | Removing it multiplies simulator memory (`storage-safety.md` §5) | – | Protected |
| Device support | `Xcode/*DeviceSupport` | Xcode | Only when that device is connected again | Not provable | – | Crash logs of old versions cannot be symbolicated | – | Protected (review only) |
| Simulator and Xcode logs | `Library/Logs/CoreSimulator` | CoreSimulator | No | Open files | – | Diagnostics lost; small gain [A] | – | Protected |
| Temporary files | `CoreSimulator/Temp`, `$TMPDIR` | Several | Unknown | Owner unknown | – | Can break running tools | – | Protected; macOS cleans `$TMPDIR` itself [A] |
| Archives | `Xcode/Archives` | User | No | – | – | dSYMs and releases lost | – | Protected |

### 5.2 AI tools

Rule D-169 stands: no candidate without per-version evidence that it can be regenerated. Contents, databases and credentials are never read.

| Tool | Known roots | Status of evidence | Decision |
|---|---|---|---|
| Claude Code | `~/.claude`, `~/.local/share/claude/versions` | Layout documented by the vendor. The tool removes old transcripts itself (`cleanupPeriodDays`, default 30) | Protected; explain the vendor setting |
| Claude Desktop | `Application Support/Claude`, `Logs/Claude` | `vm_bundles` undocumented (Q-056) | Protected |
| Cursor / Grok Build | `~/.cursor`, `Application Support/Cursor` | Renamed on 2026-11-30. The vendor's forum says `~/.cursor` is still read unchanged [C]; other projects report transcripts moving to `~/.grok` [C]; macOS keeps the bundle identifier and folders, new installs are named `Grok Build.app` (Homebrew cask, D-301) | Protected. Both names are recognized |
| Codex CLI and Desktop | `~/.codex`, `Application Support/Codex`, `Caches/Codex`, `Logs/com.openai.codex` | Databases and sessions protected; caches without vendor evidence | Protected |
| Old tool versions | Claude Code version folders | Already found by M8-D. A session can still run an old version; CLI and Desktop use different builds | Spike, P2: executable not running **and** not the target of the launcher **and** the vendor's updater still works afterwards |

### 5.3 Package managers

Loadvian has no root for these except SwiftPM, and does not measure them today. Paths can be changed by configuration, so the tool has to name its own folder.

| Tool | Default root | Official command | Exact scope known before approval? | Side effects | Decision |
|---|---|---|---|---|---|
| Homebrew | `~/Library/Caches/Homebrew` | `brew cleanup --dry-run`, `brew cleanup` | **No.** It also removes old installed versions, and the real run decides again | Old versions gone | Guide |
| SwiftPM | `~/Library/Caches/org.swift.swiftpm` | `swift package purge-cache` ("Purge the global repository cache") | Whole cache, no preview | Download on next resolve | Guide |
| npm | `~/.npm/_cacache` | `npm cache verify`, `npm cache clean --force` | Whole cache, no preview. npm calls cleaning unnecessary except for disk space | Download | Guide |
| pnpm | `pnpm store path` | `pnpm store prune` | No preview. Removes only unreferenced packages; documented as harmless | Download when switching branches | Guide |
| Yarn Classic | `yarn cache dir` | `yarn cache clean` | Whole global cache | Download | Guide |
| Yarn Berry | Project and global cache | `yarn cache clean`, `--mirror`, `--all` | Depends on version | **Plug'n'Play projects read archives from the cache** | Protected |
| Composer | `composer config cache-dir` | `composer clear-cache`, `--gc` | Whole cache, no preview; `--gc` only old entries | Download | Guide, `--gc` first |

Why these are guided and not run: none lets Loadvian bind an approval to exactly what will be removed, and an active `node` or `php` process cannot be assigned to a tool without reading its arguments (Q-021). A command whose scope is wider than the approval is not run.

## 6. Memory and processes

### 6.1 Signals

| Signal | Use | Limit |
|---|---|---|
| Kernel memory pressure | The trigger for advice; the only reliable statement that memory is short | Three levels only |
| Swap-out rate | Shows paging now; already lasting-value based in `AdvisorEngine` | Swap in use says little: it stays high afterwards |
| `phys_footprint` | Memory charged to a process; ranking and before/after | Not readable for other users. The sum over processes is not host usage |
| CPU time per process | Lasting high load | Needs two readings of the same `ProcessIdentity` |

### 6.2 What can be done

| Action | Assessment | Decision needed |
|---|---|---|
| **Session optimization** (released) | Real gain: 2.80 GB → 1.45 GB for one simulator (V-2508). Next: trust a current SimSlim (TD-M9-01), offer it again after a restart (S-2224), say what blocks it (S-2225) | iOS 27.x stays excluded (V-2505) |
| **Detect idle simulators** | Possible as advice: booted, no lease or workload, no host process refers to it, low CPU over several readings, not pinned. The result is "seems idle" with its evidence, never "unused" | None |
| **Shut down an idle simulator** | Largest single gain, returns with the next boot; unsaved state of the running app is lost. **Problem:** `simctl shutdown` takes a UDID and cannot be bound to one start; D-238 forbids it for that reason. It would need a new hold, a check of the boot session right before, a read-back afterwards | **Decided in D-457 (2026-12-29).** Before: **PO-2:** accept the remaining moment, or first try to bind it to the start as in D-284 (spike, disposable iOS 26.5 device) |
| **Ask an app to quit** | `NSRunningApplication.terminate()`, from the app, for normal apps with a window only. The app may ask to save or refuse; both are respected. Never `forceTerminate`, never a signal. Identity: PID, start time and bundle checked right before | **PO-3:** changes D-022 and D-035 ("never terminates other processes") |
| **Orphaned processes** | Parent PID 1 is normal for many healthy processes. "Orphan" can only be said for processes Loadvian started and recorded itself | Show only; no action |
| Terminals, AI agents, builds, background helpers | Quitting loses work or sessions | Show only |

**Excluded:** filling memory to force release, `sudo purge`, deleting swap files, ending system services, automatic or forced killing.

### 6.3 Before and after

Read pressure, swap-out rate and the target's footprint before; repeat after the target is confirmed gone, over at least three readings in 30 s [P]. Report the footprint that ended and the observed host values separately. "Freed memory" is not claimed from the difference in free memory, because macOS uses it at once for caches. Unknown stays unknown.

## 7. Smart Optimize

**Flow:** choose a goal (10 GB, 20 GB or own value) → current scan → plan → select → approve → run one by one → result.

**Planner:** one pure function in `AdvisorKit`, `SpaceGoalPlanner.plan(candidates, goal, now)`. It ranks what `CleanupReviewBuilder` already allows. It has no access to files and gives no authority.

1. Take only `potentiallyEligible` candidates with an executor. Everything else is listed apart with its reason.
2. Order by recreation cost: regenerated on demand, cold build, reindex, download. Anything with data or diagnostics loss is never chosen automatically. (Changed in D-295: a possible loss of symbols does not exclude build output, because all of it carries this mark; the confirmation names it.)
3. Inside a cost class: longest unused first, then larger first.
4. Add until the sum of upper bounds reaches the goal, then drop picks that are not needed.
5. Not reachable: "Up to 6 GB of 20 GB can be cleaned safely", followed by guided steps. The goal never widens the rules.

**Protection:** projects used in the last 14 days, pinned items, running work and shared caches are not preselected; shared caches cannot be selected at all.

**Display per item:** priority, upper bound, evidence (measured, estimate, unknown), last use, what it costs to get it back, why it is safe or blocked.

**Selection and approval:** single and "select all in this plan". The confirmation lists every item. Each item still gets its own single-use approval; five minutes can be short for many large folders, so items that expire are returned for a new approval, never extended.

**Running:** one at a time. After each item the free space is read again; the run stops when the goal is observed. A failure ends that item only. Cancel works between items and, before the point of no return, inside one.

**Result:** per item deleted, kept or failed; in total the deleted size, the observed change and the goal. Memory actions are a separate section with their own approval and are never mixed into a disk goal.

**Surfaces:** Storage page and `loadvian cleanup goal <size>` (plan; running needs the interactive confirmation). MCP may read the plan, never run it.

## 8. Release blockers (P0)

| # | Blocker | Closed in |
|---|---|---|
| 1 | Items 1–7 of §4.1, including TD-M10-02 | M15-B |
| 2 | V-2602 by hand | M15-B |
| 3 | V-2601 on a real folder | M15-C |
| 4 | Independent audit of the opened path and PO acceptance of the limits in `storage-cleanup.md` §10.2. Gate opened by the PO (D-304) | M18 |
| 5 | **Upgrade never tried on real installations:** 1.0.0 → current, and `brew upgrade` (`distribution.md`). Before 1.4.0 this only risked availability; now the new version can delete files (V-3101) | M18 |
| 6 | SimSlim trust list outdated (TD-M9-01). Blocks the memory feature, not the cleanup. Could also ship earlier as 1.3.1 | M17 or earlier |
| 7 | `CLAUDE.md` forbids cleanup execution in release builds; the PO has to change that rule. Done with D-304 | Before M18 |

## 9. Milestones

| Milestone | Scope | Done when | Risk |
|---|---|---|---|
| **v1.4.0 M15-B** Production readiness | §4.1–§4.3, gate stays closed; V-2602 | Failure-path tests pass, release configuration still refuses, audit without open High findings | High |
| **v1.4.0 M15-C** Smart Optimize | First TD-3103 with a regression test, then TD-3104; §7 for build output; V-2601 with the pilot path | Planner tests, screens EN and TR, one real folder cleaned and rebuilt | High |
| **M16** More categories | Guided commands (§5.3, runtimes); spikes for unavailable simulators, preview devices and test clones | Each category has its own proof or stays as it is | Medium to high |
| **M17** Memory | TD-M9-01, idle detection, before/after measurement; shutdown and normal quit only after PO-2 and PO-3 | Physical checks on disposable iOS 26.5 devices and a test app made for this | High |
| **M18** Acceptance and release | Independent Codex audit (D-293), V-2603 for the current Xcode, V-3101, signed candidate, opening the gate, publication | PO accepts an exact SHA | High |

**Must be in v1.4.0:** M15-B, M15-C, M18, and TD-M9-01 from M17. **May be in it:** everything else in M16 and M17; an item without proof is left out and does not delay the release.

## 10. Decisions for the Product Owner

| ID | Question | Recommendation |
|---|---|---|
| PO-1 | Scope of v1.4.0 as in §9, and start of M15-B? | Yes |
| PO-2 | Shut down idle simulators although the command cannot be bound to one start? | Spike first, on one disposable iOS 26.5 iPhone; decide on its result |
| PO-3 | Allow asking a normal app to quit, always by the user's own click? | Yes, without force and without lists of "suggested" apps to close |
| PO-4 | A read-only scan of this Mac, sizes and dates only, to learn which goals are realistic? | Yes, before M15-C. Not done in M15-A |
| PO-5 | Publish the SimSlim trust update early as 1.3.1? | Decide after the check of the new version; needs a disposable iOS 26.5 iPhone |

## 11. Sources

Read on 2026-12-24: [SimSlim](https://github.com/MobAI-App/simslim), [SimCleaner site](https://simcleaner.com/) and [source](https://github.com/Stepanokdev/SimCleaner), [poo](https://github.com/morajabi/poo), [Mole](https://github.com/tw93/Mole), [npm cache](https://docs.npmjs.com/cli/v11/commands/npm-cache), [pnpm store](https://pnpm.io/cli/store), [Yarn Classic cache](https://classic.yarnpkg.com/en/docs/cli/cache), [Yarn cache clean (6 preview)](https://yarnpkg.com/cli/cache/clean), [Composer CLI](https://getcomposer.org/doc/03-cli.md), [Homebrew manual](https://docs.brew.sh/Manpage), [Grok Build announcement](https://grok.com/news/cursor-is-now-grok-build) (confirmed in an earlier thread, not re-read), [forum on `.cursor`](https://forum.cursor.com/t/grok-build-cursor-folder/179689), local `simctl help runtime`, `simctl help delete` and `swift package purge-cache --help` of Xcode 27.3.

Not verified: the stable Yarn 4 documentation, npm and Composer behaviour on this Mac, any size on this Mac, and the claims marked [A], [C] or [O].
