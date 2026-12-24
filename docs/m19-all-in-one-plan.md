# M19 All-in-One Developer Optimization Core: plan

Status: **plan accepted by the Product Owner on 2026-12-24, together with the isolated tool check (§4.1).** Implemented and conditionally accepted as a development version at `f330469` (D-409; production NO-GO): steps A, B, C, E and F (without the simulator part). Moved out: D, G and the simulator shutdown (D-405). Result: `docs/phases/m19-report.md`. New production rights and cleaning real user files stay separate decisions. Requested by the Product Owner on 2026-12-24 (M19 brief with "Intelligent Storage Discovery"). Written against `1c089d8`; the implementation starts from the final v1.4.0 source.
Labels: [V] verified in source, on this Mac or in vendor documentation, [A] assumption, [P] proposal, [O] open.
IDs of this milestone start at D-401, S-4001, TD-4001, V-4001 and Q-401, so that they cannot collide with v1.4.0.

## 1. Result

1. One engine stays. Every new cleanup is a new operation of the existing review, approval, hold, journal and recovery path. No second planner, daemon or dependency.
2. The largest step in value is **finding storage outside Xcode**: package caches, dependency folders of projects, large and old files. Loadvian sees none of it today.
3. **Six package caches can be cleaned by their own tool** (npm, Composer, pip, SwiftPM, uv, Yarn 1): in the isolated check each command changed only the folder it was given (§4.1). Homebrew, pnpm and Yarn 2 and later stay below that level, each for a stated reason (§4).
4. Personal files are never offered for deletion. Large, dormant and duplicate files end at "review it yourself", with "Show in Finder".
5. Every new deleting operation is built **behind a closed release gate**. Only build output (D-304) stays open. Opening more is a separate PO decision after the independent review.

## 2. Capability matrix, before

| Area | v1.4.0 source | Missing for the goal |
|---|---|---|
| 1 Developer ecosystem | Build output of an Xcode project: verified cleanup. Homebrew, npm, pnpm, Composer, SwiftPM: command to copy, no size (D-300). Python, uv, Yarn: nothing | Detection, size, own-tool cleanup |
| 2 AI workspaces | Inventory, growth, age review for Claude Code, Codex, Cursor. No removable item, no verified rule (D-169, D-185) | Vendor evidence where it exists |
| 3 Memory and processes | Pressure, swap rate, footprint per app, advice. No action on apps | Normal quit on request (allowed by D-289) with before and after |
| 4 Simulators | Session optimization (iOS 26.5 iPhone), "seems idle" advice | Shutdown of an idle simulator (allowed by D-289, unproven) |
| 5 Smart Optimize | Goal planner for build output only | More categories, one before and after view |
| 6 Experience | Storage, Smart Optimize, Recommendations, EN and TR | Discovery results, support level per tool |
| Storage discovery | Fixed roots below `~/Library`; unknown is never zero | Everything outside them |

## 3. Support levels

One level per tool, shown in the app, the CLI and the documents. A higher level needs its own evidence.

| Level | Meaning |
|---|---|
| `discovery` | Found, with folder and size |
| `analysis` | The tool itself says what it would remove; Loadvian only reads |
| `command` | The official command is shown; the user runs it |
| `native` | Loadvian runs the tool's own command after approval, bound to one folder and a checked version |
| `verified` | Loadvian deletes the approved entries itself and proves the result |

## 4. Providers

Checked on 2026-12-24 in vendor documentation, vendor source and the tools installed on this Mac.

| Tool | On this Mac | What the command does [V] | Target level | Reason |
|---|---|---|---|---|
| Xcode build output | 27.3 (27C47) | Loadvian's own remover | `verified` (exists) | D-244 |
| npm | 11.21.3 | `npm cache clean --force` removes exactly `<cache>/_cacache` (source read). npm documents it as a cache that repairs itself | `native` | Folder can be given with `--cache` |
| Composer | 2.11.3 | `clear-cache` empties the vcs, repo, files and main cache folders | `native` | Folder by `COMPOSER_CACHE_DIR`, without plugins and scripts. Refused when a sub-cache lies elsewhere |
| pip | 21.2.4 (Xcode) | `cache purge` removes the HTTP and wheel files it knows. Version 21 does not know the newer `http-v2` folder | `native` | Folder by `--cache-dir`. The rest stays and is reported |
| SwiftPM | Xcode 27.3 | "Purge the global repository cache" | `native` | Folder by `--cache-path`; blocked while a build runs |
| Homebrew | 7.0.15 | `cleanup` also removes old installed versions and decides again when it runs | `analysis` | `--dry-run` gives the list, but a real test would change the user's own packages |
| pnpm | not installed; 12.30.1 checked | `store prune` removes unreferenced packages and the metadata cache in a second folder | `command` | It has no preview, so an approval could not say what goes. A project that was moved counts as gone; its files stay, the packages are downloaded again |
| uv | not installed; 0.14.0 checked | `cache clean` empties the folder and refuses while another uv process holds its lock | `native` | Folder by `--cache-dir`, short lock timeout, never `--force` |
| Yarn 1 | not installed; 1.22.22 checked | `cache clean` empties the global cache | `native` | Folder by `--cache-folder` |
| Yarn 2 and later | not installed; 4.19.0 checked | Plug'n'Play projects read packages from the cache | Protected | Confirmed: after `cache clean` the test project no longer started |

Limits common to `native` [P]: absolute paths of tool and interpreter, no `PATH` lookup, no shell; tool identity, version, folder identity and size are part of the approval; a process with an open file in the folder refuses; the result is what was measured before and after, not what the tool prints. An installation that starts at the same moment can fail and has to be repeated; no project file is affected. The cache cannot be put back, only downloaded again. Offline work and packages that were withdrawn are the cost, and the approval says so.

This changes D-300: for the tools at `native` the approval **can** be bound, because the approved scope is the whole folder that the command empties.

### 4.1 Isolated check (2026-12-24) [V]

Approved by the Product Owner for pnpm, uv and Yarn. Official packages, unpacked into a temporary folder, nothing installed. npm packages: SHA-512 and the registry signature verified; uv: SHA-256 against the value GitHub publishes for the release file. Every tool ran with an empty environment and its own home, cache, configuration and temporary folder, against a synthetic project with one small package. Lists of all files before and after were compared.

| Tool | Cache emptied | Anything outside the given folder removed | Install afterwards |
|---|---|---|---|
| npm 11.21.3 | `_cacache` gone; its own logs and one marker stay | No | Works |
| Composer 2.11.3 | Yes | No | Works |
| pip 21.2.4 | Yes | No | Works |
| SwiftPM (Xcode 27.3) | Yes (planted files; no package was resolved) | No. Leaves `.build` in the folder it runs in, so it needs a private one | Not checked |
| uv 0.14.0 | Yes; lock and tag file stay | No | Works |
| uv, cache in use | Refused, nothing removed | No | - |
| Yarn 1.22.22 | Yes | No | Works |
| pnpm 12.30.1 | Only what no known project uses | Metadata in the second given folder, as documented | Works |
| Yarn 4.19.0, `--mirror` | Nothing, when the global cache is in use | No | Works |
| Yarn 4.19.0, `cache clean` | - | - | **Plug'n'Play project broken until the next install** |

Limits: one small package per tool, one version per tool, no install running at the same time except for uv. This checks the commands, not Loadvian; V-4001 to V-4004 repeat it through the engine.

## 5. AI tools

| Tool | Vendor evidence | Decision |
|---|---|---|
| Claude Code | The vendor lists what is lost for each folder. "Nothing" for the legacy folders `todos`, `statsig`, `logs`, `image-cache` and for `cache/changelog.md` | Removable after approval, only these. Everything else stays protected, also where the vendor allows deleting it, because it holds conversations or work |
| Claude Code, old versions | The installer removes them itself and keeps the two newest | Explain; no action |
| Codex | No vendor statement on what may be deleted found | Protected |
| Cursor / Grok Build | None (Q-053) | Protected |

The gain at Claude Code is expected to be small [A]. The large groups are conversations; there Loadvian explains the vendor's own setting `cleanupPeriodDays`.

## 6. Storage discovery

**Where:** only folders the user adds, plus known cache folders. Never the whole disk, never in the background, no Full Disk Access.

**How, in steps that can each be stopped:** (1) find projects by marker files, at most six levels deep, without entering dependency folders; (2) measure dependency folders and caches; (3) list large files; (4) duplicates only when asked. Names, sizes and dates are read, never contents, with the existing budgets and the memory pressure rule.

| Category | Evidence | Best possible class |
|---|---|---|
| Dependency folders (`node_modules`, `vendor`, `.build`, `.venv`, `Pods`) | Manifest **and** lock file next to it, not tracked by Git, project unused for 30 days, no open file | Verified candidate; without a lock file: review |
| Inactive projects | Newest source change, last Git activity, Xcode's date; at least two must agree | Information only; the project itself is protected |
| Orphaned developer files | DerivedData whose project path is gone; support files of an app that is not installed | Review |
| Large files and folders | Size | Review |
| Old packages (`.ipa`, `.dmg`, `.pkg`, `.xip`, archives) | Type and age | Review; `.xcarchive` protected because of its symbols |
| Dormant files | Change and use dates | Review; a date alone is never proof |
| Duplicates | Same size, then hard links and clones taken out, then a hash of the ends, then the full hash. Reading contents needs the user's consent for that run | Review |
| Growth | Saved totals per category, at most 60 measurements, no file names | Information |

| Shown as | Existing class |
|---|---|
| Verified cleanup candidate | `potentially_eligible` with an operation |
| Manual review required | `requires_review` |
| Protected | `protected`, `blocked_by_active_work` |
| Unknown | `insufficient_evidence` |

Always protected: documents, source code, backups, media libraries, credentials, AI sessions.

Deleting dependency folders uses the sealed staging and the approved list of the build output remover (M10). The database lock does not exist there; the open file check, the project's use and the Git check take its place. That is weaker, so it is its own operation with its own review.

## 7. Memory and simulators

- **Normal quit (D-289).** Only on the user's click in the app, only `terminate()`, only normal apps with a window. Refused: development tools, terminals, editors, AI tools, simulators, anything with a build or shell process below it, anything Loadvian cannot identify. The app may ask to save or refuse. Reported: memory of the app before, and host values after it is confirmed gone.
- **Idle simulator shutdown (D-289).** Spike first, on one disposable iOS 26.5 iPhone. `simctl shutdown` takes a device, not one start of it. Needs a hold, the same start read directly before, a read-back after. If the remaining moment cannot be made harmless, it stays advice. The iOS 27.2 devices are not used.

## 8. Order

| Step | Content | Done when |
|---|---|---|
| A | Tool detection, sizes, support levels; app and CLI | Tests with synthetic folders |
| B | `native` operation in executor, service (additive protocol version), journal, recovery; gate closed | Real tools on synthetic cache folders, failure paths |
| C | Discovery: folders, scan, classes, growth | Pure tests, bounded cost measured |
| D | Dependency folders as own operation; gate closed | Interruption and replacement tests |
| E | Smart Optimize and screens for all of it, EN and TR | Localization tests, screenshots |
| F | Normal quit, then the simulator spike | Test app; one disposable device |
| G | Claude Code folders, duplicates | As D |
| H | Full run, measurements, report, independent review | Exact SHA |

If time runs short, G, then F, then D move out. A category without proof is listed as not supported, not as a preview of support.

## 9. Competition

Read on 2026-12-24 from the projects' own pages. Ideas only; nothing is copied. Mole is GPL-3.0 and is neither linked nor ported.

| | Strength | Taken as an idea | Not taken |
|---|---|---|---|
| Mole | Whole Mac, project artifacts, installers | Tracked files and nested repositories protect a folder; installers as a category | Uninstaller, system maintenance, administrator rights, emptying the Trash |
| poo | Git worktrees, tiers by cost, low-disk trigger | Name what a cleanup costs; credential-like names send a folder to review | Schedules and agents that delete |
| SimCleaner | Simulators and Xcode folders | DerivedData whose project is gone | Deleting simulators (Q-051) |
| SimSlim | Simulator services | Nothing new | Changing stored settings (D-231) |

Loadvian will still be narrower than Mole and poo after M19. "All-in-One" is claimed only as far as the final matrix shows.

## 10. Open

| ID | Question |
|---|---|
| Q-401 | Closed: approved and done (§4.1) |
| Q-402 | Closed: none (D-409) |
| V-4001 to V-4004 | npm, Composer, pip, SwiftPM, uv and Yarn 1 through the engine on synthetic folders: only the given folder changes |
| V-4005 | Idle simulator shutdown on a disposable iOS 26.5 iPhone |

## 11. Sources

[npm cache](https://docs.npmjs.com/cli/v11/commands/npm-cache), [pnpm store](https://pnpm.io/cli/store), [pip caching](https://pip.pypa.io/en/stable/topics/caching/), [uv cache](https://docs.astral.sh/uv/concepts/cache/), [Composer CLI](https://getcomposer.org/doc/03-cli.md), [Homebrew manual](https://docs.brew.sh/Manpage), [Yarn cache clean, source](https://github.com/yarnpkg/berry/blob/master/packages/plugin-essentials/sources/commands/cache/clean.ts), [Claude Code directory](https://code.claude.com/docs/en/claude-directory), [Claude Code setup](https://code.claude.com/docs/en/setup), [Codex configuration](https://developers.openai.com/codex/config-advanced), [Mole](https://github.com/tw93/Mole), [poo](https://github.com/morajabi/poo), [SimCleaner](https://github.com/Stepanokdev/SimCleaner), [SimSlim](https://github.com/MobAI-App/simslim); local help and source of npm 11.21.3 and pip 21.2.4, source of Composer 2.11.3.

Not verified: any size on this Mac, and everything marked [A], [P] or [O].
