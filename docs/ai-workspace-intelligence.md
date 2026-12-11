# AI Workspace Intelligence (v1.2, M8)

Status: **M8-A accepted with CONDITIONAL GO (D-171); M8-B AI Storage Intelligence Engine implemented with restricted scope (D-172–D-175), pending PO acceptance.** Sections 1–11 are the M8-A discovery record; where they say "proposed" or "M8-B will", §12 describes what was actually built and wins. Labels: [V] verified on the reference Mac, [D] official documentation, [S] vendor source code, [C] community report, [A] assumption, [P] proposal, [O] open.

This document combines the AI Provider Storage Map, the Artifact Classification & Protection Matrix, Provider Compatibility Evidence and the Architecture Proposal. The Turkish milestone report is `docs/phases/m8-a-report.md`. Host measurements here are sanitized aggregates; no transcript, prompt, credential, database content or private project name was read or recorded.

## 1. Scope and non-goals

In scope: read-only, metadata-only understanding of how Claude Code, Cursor and Codex use local storage on macOS; protection boundaries; a future architecture on top of the existing `StorageKit`.

Not in scope (M8-A and, unless stated, M8-B): cleanup execution of any AI provider data; reading provider file contents or databases; a general home-directory scanner; continuous background scanning; new daemons; schema or protocol changes.

## 2. Sources and evidence quality

Accessed 2026-12-11.

| Source | Type | Result |
|---|---|---|
| https://code.claude.com/docs/en/claude-directory | Official doc [D] | Read. Documents `~/.claude` layout, `CLAUDE_CONFIG_DIR`, `cleanupPeriodDays` (default 30 days), checkpoints in `file-history/` |
| https://code.claude.com/docs/en/settings | Official doc [D] | Read. Desktop and CLI read the same settings files |
| https://code.claude.com/docs/en/how-claude-code-works | Official doc [D] | Read. Checkpoints are local, separate from git; symlinked and hard-linked files are skipped |
| https://code.claude.com/docs/en/desktop | Official doc [D] | Partly read (long page). Worktrees default to `<project>/.claude/worktrees/`; no Desktop data-root documentation found |
| https://cursor.com/docs, https://forum.cursor.com/ | Official doc / community | **Inaccessible as Cursor sources**: `cursor.com/docs` answered with a cross-host permanent redirect to an unrelated product's documentation; the forum served unrelated content. No Cursor statement could be verified (Q-053) |
| https://developers.openai.com/codex/config-basic | Official doc [D] | Redirected to `learn.chatgpt.com/docs/config-file/…`; read. `~/.codex/config.toml`, `sqlite_home`, `history.persistence`, `history.max_bytes`, `cli_auth_credentials_store` (file, keyring, auto, ephemeral) |
| https://github.com/openai/codex (`codex-rs/state/src`) | Vendor source [S], `main` only | Several SQLite databases (state, logs, goals, memories, memories_v2, queue, thread history); logs DB has per-partition size caps and periodic maintenance. File-name versioning not confirmed from source |
| https://github.com/openai/codex/tags | Vendor source [S] | `rust-v0.177.0` and `rust-v0.177.0-alpha.5…7` exist; the installed `0.177.0-alpha.2.1` was not matched to a tag (Q-054) |
| Apple `URLResourceValues.totalFileAllocatedSize`, `mayShareFileContent`, APFS guide | Official doc [D] | Not re-fetched in M8-A; the existing `storage-measurement-methodology.md` (Phase 02/03 spikes) is the verified basis |

Community reports are discovery hints only and authorize nothing.

## 3. Host and providers (reference Mac, 2026-12-11) [V]

macOS 27.2.1 (26B131), Apple silicon (`Mac16,1`, arm64), 16 GiB RAM, APFS Data volume (~460 GiB, ~88 GiB free at measurement), memory pressure normal, swap in use ~6.4 GiB.

| Provider | Variant | Installed version | Identity | Process present |
|---|---|---|---|---|
| Claude Code | CLI | 2.1.337 (`claude --version`) | `~/.local/bin/claude` → `~/.local/share/claude/versions/<v>` | yes |
| Claude Code | Desktop (Claude app, Code tab) | app 19.9903.1; bundles its own Claude Code builds (2.1.341, 2.1.345) | `com.anthropic.claudefordesktop` | yes |
| Cursor | IDE | 3.34.8 | `com.todesktop.230313mzl4w4u92`, CLI shim `/usr/local/bin/cursor` | yes |
| Cursor | Agent CLI | not installed | — | — |
| Codex | Desktop (inside the ChatGPT app) | app 26.1209.21633 (build 38623) | `com.openai.codex` (bundle name "ChatGPT") | yes |
| Codex | CLI | 0.177.0-alpha.2.1, bundled in the app (`Contents/Resources/codex-cli`); not on `PATH` | — | via app |

Versions came from `--version` of already-installed CLIs and `Info.plist`; no application was launched, installed or updated. `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `CLAUDE_CODE_TMPDIR` are unset in the discovery shell; this does not prove other processes use defaults [A]. Process environments and command lines were not read.

**Version observation [V]:** the Claude CLI and the Claude Desktop app run different Claude Code builds that share `~/.claude`. Any rule keyed on "Claude Code version" must consider every active writer, not only `claude --version`.

## 4. Provider storage map

Sizes: allocated GiB (logical in parentheses), metadata-only, 2026-12-11. All listed roots completed without budget stop, permission error or mount boundary. Group names are product-defined; project-derived names are aggregated.

### 4.1 Claude Code (CLI and shared state) — 5.55 GiB (5.53), 8 988 files

| Root / group | Size | Purpose | Evidence |
|---|---|---|---|
| `~/.claude/projects/` | 5.0 GiB, 2 747 files, 33 project dirs | Session transcripts (`<session>.jsonl`), per-project memory | [D] + [V] |
| `~/.claude/file-history/` | 101 MiB, 3 841 files | Checkpoint pre-edit snapshots (restore) | [D] + [V] |
| `~/.claude/plugins/` | 25 MiB | Marketplace clones, install records | [D] |
| `~/.claude/{sessions,tasks,plans,debug,shell-snapshots,backups,cache,…}` | small | Running-session markers, task lists, plans, debug logs, shell snapshots, `.claude.json` backups | [D] |
| `~/.claude/{statsig,todos,logs}` | — | Legacy, no longer written | [D] |
| `~/.claude/{daemon,child-logs,bridge-spawn,spares,state,ide,chrome,uploads,…}` | small | Undocumented or partly documented | [V] presence only → PX |
| `~/.claude.json`, `~/.claude/settings.json`, `.credentials.json` (if present) | < 1 MiB | Account, trust, MCP servers; settings; credentials | [D] → P0/P3 |
| `~/.local/share/claude/versions/` | 393 MiB | Installed CLI binaries | [V] |
| `~/Library/Caches/claude-cli-nodejs/` | 8.8 MiB, 1 128 files | Per-working-directory cache, keyed by encoded path | [V] |

Retention [D]: `cleanupPeriodDays` (default 30) prunes transcripts, file-history, debug, plans and orphaned worktrees; `history.jsonl` and some caches are kept until deleted. Observed: 60 of 2 747 project files are 30–90 days old, none older — consistent with the default [V]. Hard links: 183 hard-linked files under `~/.claude` [V], so `(dev, ino)` de-duplication is required.

### 4.2 Claude Desktop — 13.39 GiB (13.56), 8 824 files

| Root / group | Size | Purpose | Evidence |
|---|---|---|---|
| `…/Application Support/Claude/vm_bundles/` | 11.5 GiB, 15 files | Local VM images used by the app's sandboxed agent mode | [V] presence; purpose [A] |
| `…/Claude/claude-code`, `claude-code-fixed`, `claude-code-vm`, `claude-code-spare` | ~1.6 GiB | Bundled Claude Code builds per channel | [V] |
| `…/Claude/Cache.noindex`, `Code Cache`, `GPUCache`, `Shared Dictionary`, … | ~0.25 GiB | Chromium/Electron caches | [V]; regenerable [A] |
| `…/Claude/{Cookies,Local Storage,IndexedDB,Session Storage,Partitions,…}` | small | Web state, sign-in | P0/P3 |
| `…/Claude/{claude-code-sessions,local-agent-mode-sessions,git-worktrees.json,…}` | small | Desktop session state | P1/P3 |
| `~/Library/Logs/Claude/` | 40 MiB, 17 files | App logs | [V] |

### 4.3 Cursor — 38.99 GiB (38.63), 138 297 files

| Root / group | Size | Purpose | Evidence |
|---|---|---|---|
| `…/Application Support/Cursor/snapshots/` | 18.4 GiB, 3 441 files | Content-addressed object store (`stores/` 15.2 GiB), per-workspace `roots/` (24, named by project basename + hash), `codebases/` (153), `state/` | [V] layout; purpose (agent checkpoints / shadow repositories) [A] |
| `…/Cursor/User/globalStorage/state.vscdb` (+ `-wal`, `-shm`) | **12.5 GB single SQLite file** | Global application state; chat/composer history suspected [A] | [V] size only |
| `…/globalStorage/anysphere.cursor-commits/checkpoints/` | < 1 MiB | Checkpoint diffs, files, metadata | [V] layout |
| `…/globalStorage/anysphere.cursor-agent-worker` | 598 MiB | Agent worker state | [V] |
| `…/Cursor/User/workspaceStorage/` | 2.2 GiB, 80 workspaces | Per-workspace state; 12 100 of 12 515 files ≥ 90 days old | [V] |
| `…/Cursor/User/History/` | 48 MiB | Local file edit history | [V] |
| `…/Cursor/Partitions/` | 2.2 GiB | Electron web partitions | [V] |
| `…/Cursor/logs/` | 434 MiB, 1 690 files | Logs (Cursor has no `~/Library/Logs` root) | [V] |
| `…/Cursor/{Cache,CachedData,Code Cache,GPUCache,…}` | ~0.15 GiB | Electron caches | [V] |
| `~/.cursor/extensions/` | 2.3 GiB, 45 825 files | Installed extensions | [V] |
| `~/.cursor/plugins/`, `~/.cursor/projects/` (450 dirs), `ai-tracking/` | 408 / 342 / 55 MiB | Plugins; per-project agent data (encoded path names); tracking DB | [V] |
| `~/.cursor/{mcp.json,cli-config.json,hooks.json,…}` | small | Configuration, may hold secrets | P0/P3 |

No official Cursor documentation could be read (Q-053), so every Cursor purpose is [A] or [V] layout only.

### 4.4 Codex — CLI home 1.92 GiB (1.89), Desktop 1.22 GiB (1.18)

| Root / group | Size | Purpose | Evidence |
|---|---|---|---|
| `~/.codex/sessions/` (`YYYY/…` rollouts) | 795 MiB, 404 files; 194 files ≥ 90 days | Session rollouts; no retention observed | [V] |
| `~/.codex/archived_sessions/` | small | Archived rollouts (`.jsonl.zst`) | [V] |
| `~/.codex/thread_history_1.sqlite`, `state_5.sqlite`, `logs_2.sqlite`(+wal/shm), `queue_1`, `goals_1`, `memories_1`, `memories_v2_1`, `turn_metadata_1`, `sqlite/` | ~0.75 GiB | Versioned SQLite stores (suffix is a schema generation [A]) | [S] + [V] |
| `~/.codex/auth.json`, `config.toml`, `installation_id`, `mcp-oauth-locks/` | small | Credentials, configuration | [D] → P0/P3 |
| `~/.codex/.tmp/` | 214 MiB, 6 489 files (6 187 ≥ 90 days) | Temporary runtime data | [V]; regenerability unknown |
| `~/.codex/..codex-global-state.json.tmp-*` | 11 files | Leftover atomic-write temporaries | [V]; orphan status unverified |
| `~/.codex/{worktrees (empty),plugins,skills,memories,rules,visualizations,generated_images,computer-use,cache,…}` | < 0.3 GiB | Mixed | [V] |
| `…/Application Support/Codex/` | 629 MiB | Embedded browser profile and app state (`artifact-sessions` 220 MiB) | [V] |
| `~/Library/Caches/Codex/` | 596 MiB, 10 122 files | Cache | [V] |
| `~/Library/Logs/com.openai.codex/` | 13 MiB | Logs | [V] |

CLI/Desktop sharing [V]: the installed CLI is the one bundled in the desktop app, and only one `~/.codex` exists. Whether a standalone CLI would share it is [D]-implied (`CODEX_HOME` default) but not verified.

### 4.5 Totals

All 28 roots: 61.1 GiB allocated (60.8 GiB logical), 183 080 files, 17 699 directories, 201 027 entries, 12.9 s wall time (2.4 s user, 6.6 s system, 17 MiB peak RSS, background QoS). This is a **disposable research probe**, not a production performance claim.

## 5. Measurement model

Reuse the existing five-field model (`storage-measurement-methodology.md`) and add, per provider root:

| Field | Rule |
|---|---|
| `logicalBytes`, `allocatedBytes`, `privateBytes` | As today; missing ≠ 0; partial sums never shown as totals |
| `fileCount`, `directoryCount`, `symlinkCount` | Counted, symlinks never followed |
| `protectedBytes` | Allocated bytes of every category whose final **disposition** is protected. In M8-B every disposition is protected, so this includes P5, P6 and PX and equals the allocated total (corrected in M8-B, D-174; the M8-A draft "P0–P3 and PX" was wrong) |
| `candidateBytes` | **Unavailable**, never 0: `validity: unsupported`, "not evaluated: AI cleanup planning is unsupported" (corrected in M8-B, D-174) |
| `unknownBytes` | Allocated bytes classified PX |
| `inaccessiblePaths`, `unclassifiedPaths` | Counts with reason codes, never names in public output |
| `completeness` | `complete` / `partial(reasons)` / `not_scanned` (existing codes) |
| `sharedStorageUncertainty` | Flag when clones, hard links or overlapping roots are possible |

Validated facts [V]:

- **Cross-check:** `~/.codex` probe vs `du -skx`/`du -sAkx`/`find -x -type f`: allocated 2 012 576 KiB = 2 012 576 KiB (exact), files 10 017 = 10 017, logical 1 984 502 KiB vs 1 989 356 KiB. The 0.24 % logical difference is `du -A` rounding each entry up to 1 KiB and including directory sizes.
- **APFS clone:** a 1 MiB file and its `cp -c` clone report 2 MiB allocated in both the probe and `du`; physical usage is 1 MiB. Allocated bytes over-count clones; only `ATTR_CMNEXT_PRIVATESIZE` (already in `FileTreeScanner`) distinguishes them.
- **Sparse:** a 64 MiB sparse file reports 64 MiB logical, 0 allocated.
- **Hard link:** counted once by `(st_dev, st_ino)`.
- **Symlinks:** a link to `/etc` and a self-loop were counted as links and not traversed.
- **Permission denied:** a `chmod 000` directory produced one `permission_denied` and a partial result.
- **Overlapping roots:** scanning `R` and `R/a` de-duplicated regular files by inode but **counted symlinks twice**. Overlap must be removed by canonical-root nesting before traversal, not by the inode set (which is also bounded).

Unknowable: unique physical bytes under APFS shared extents and snapshots; reclaimable bytes (allocated is an upper bound only, D-048); physical SSD writes.

## 6. Artifact classification and protection matrix

Deterministic, default **protected**. A name such as `cache`, `logs`, `tmp` or `backup` never implies safety. Classification input: provider id, provider version, exact allow-listed root, relative path rule, documented purpose, regenerability evidence, active-use uncertainty, protected descendants, shared relationships, confidence.

| Class | Meaning | Examples (this host) | M8-B disposition |
|---|---|---|---|
| P0 | Credentials, security-sensitive | `~/.codex/auth.json`, `~/.claude/.credentials.json`, `~/.claude.json`, Cookies, `mcp.json`, OAuth locks | Never opened; size optional; never a candidate |
| P1 | User data, AI sessions | `~/.claude/projects`, `~/.codex/sessions`, `archived_sessions`, Codex SQLite stores, Cursor `state.vscdb`, `~/.cursor/projects`, memories | Protected |
| P2 | Recovery data, checkpoints, history | `~/.claude/file-history`, Cursor `snapshots/`, `anysphere.cursor-commits`, `User/History`, `backups/` | Protected |
| P3 | Application state and configuration | settings, `config.toml`, `workspaceStorage`, extensions, plugins, skills, bundled CLI builds, `vm_bundles` | Protected |
| P4 | Verified regenerable cache | none verified yet | Candidate only after per-version evidence (D-169) |
| P5 | Logs | `~/Library/Logs/Claude`, `Cursor/logs`, `~/Library/Logs/com.openai.codex`, Codex `logs_2.sqlite` (DB → P1) | Protected |
| P6 | Temporary runtime artifacts | Codex `.tmp`, `..codex-global-state.json.tmp-*`, `~/.claude/shell-snapshots` | Protected until ownership and inactivity are proven |
| PX | Unknown / unverified | Undocumented directories, every Cursor purpose without vendor evidence | Protected |

M8-B implements this matrix as separate AI types (`AIArtifactClass`, `AIArtifactCategory`, disposition always `protected`) instead of new `StorageCategory` cases, so that no AI category can reach the M7-B cleanup planner or executor (D-173). There is no second cleanup engine; a future M8-D would map evidence-backed P4–P6 categories onto the existing planner.

## 7. Runtime artifacts and project attribution

Runtime artifacts: provider worktrees were not found under `~/.codex/worktrees` (empty); Claude Desktop worktrees live inside project roots (`<project>/.claude/worktrees/` [D]), which Loadvian must not scan. Generic `node_modules`, build outputs, git worktrees and source trees are never AI artifacts.

Attribution evidence available without reading content [V]:

| Provider | Identifier | Best state | Limitation |
|---|---|---|---|
| Claude Code | `~/.claude/projects/<encoded path>` | Probable | Encoding is lossy (`/` and `.` → `-`); exact path is only in transcript content |
| Claude CLI cache | `claude-cli-nodejs/<encoded path>` | Probable | Same encoding |
| Cursor | `~/.cursor/projects/<encoded path>` | Probable | Same class of encoding [A] |
| Cursor | `workspaceStorage/<hash>` | Unattributed | Folder URI is inside `workspace.json` (not read) |
| Cursor | `snapshots/roots/<basename>-<hash8>` | Probable (basename only) | Basename collisions; `stores/` is shared and not attributable |
| Codex | `sessions/YYYY/MM/DD/rollout-*` | Unattributed | Working directory is in rollout content / state DB |

Observed probable mappings (sizes allocated): Loadvian — Claude projects 190 MiB; HayırMatik — Claude projects 187 MiB, `~/.cursor/projects` 1.4 MiB, Cursor snapshot root 4.8 MiB; Chessaro — present in Cursor (project and snapshot root), not in Claude. **No mapping is verified.** Shared: Cursor `stores/` 15.2 GiB, `state.vscdb`, Codex databases. Everything else is unattributed.

Verified attribution needs either (a) a Loadvian project registry where the user explicitly registers project roots (new; Loadvian has no project table today), plus exact encoding comparison, or (b) user-approved reading of one field: Cursor `workspace.json` `folder`, Codex `threads.cwd`. Reading transcripts is never acceptable for attribution. Bytes are assigned to at most one project; shared and unattributed remain separate totals.

**Privacy finding [V]:** Cursor extension-host process titles contain workspace names. Loadvian's process observation must not store or display process titles of AI tools beyond the executable name.

## 8. Growth tracking design [P]

- Sparse, on-demand inventory snapshots (manual scan or at most once per day while the app is open, normal pressure only); never continuous recursion; no FSEvents watcher in M8.
- Per snapshot: timestamp, provider id + variant + version, root id, category, project attribution state, the measurement fields, completeness and reasons. No per-file records, no names, no content.
- Comparisons only between snapshots with equal root set, provider version family and `complete` status; otherwise "not comparable" with the reason. A provider upgrade starts a new comparability window.
- Bounded retention (e.g. 90 snapshots per root, oldest dropped) and a user "reset history" action.
- One inventory is a baseline; this milestone has no growth figures.

## 9. Safe cleanup planning contract for M8-D [P]

M8-B and M8-C produce no AI cleanup candidates. A future candidate requires all of: verified provider + version (compatibility registry), exact allow-listed root, rule-based class P4/P5/P6 with documented regenerability evidence for that version, no protected descendants, `(dev, ino)` identity and scope validation, active-use assessment (provider not running is necessary, never sufficient), expiring plan id, trusted user authorization per plan, and full revalidation (descriptor-relative open, `O_NOFOLLOW_ANY`, ancestor identity, version unchanged) immediately before execution. Execution would reuse the existing M7-B executor gate and Trash-first policy after TD-M7B-01/02 are fixed; it stays disabled.

Before/after verification (S-412): record planned candidate size, logical and allocated bytes removed, observed volume free-space delta with timestamps, and an explicit "concurrent disk activity" caveat; Trash moves report no reclaimed space. Validation only with synthetic fixtures. V-2107 is a separate, still pending check and is not affected.

## 10. Provider compatibility registry [P]

Static, version-aware data in code (no schema change): provider id, variant, version range, validation date, method, evidence quality, and **per-capability status** (`verified`, `partiallyVerified`, `untestedVersion`, `unsupported`, `notInstalled`, `inaccessible`) for `inventory`, `classification`, `attribution`, `cleanupPlanning`. Unknown versions allow metadata-only inventory with all items PX/protected. A version change invalidates classification beyond P0–P3 defaults. Initial status from M8-A: inventory `partiallyVerified` for the three providers at the versions in §3; classification `partiallyVerified` for Claude and Codex, layout-only for Cursor because no vendor documentation was accessible (Q-053); attribution `partiallyVerified` (probable only); cleanup planning `unsupported`.

## 11. Architecture proposal [P]

Reuse: `StorageKit` (`FileTreeScanner` descriptor-relative traversal, budgets, pressure gate, five-field measurement, private size), `StorageRoots` allow-list pattern, `Classification`/`ProtectionRules`, `CleanupPlanner` (non-executable plans), `VolumeCapacityProbe`, `HostIntelKit` process observation (executable names only), `loadvian storage` CLI, MCP read tools, SwiftUI storage views.

New (M8-B, inside `StorageKit`, no new daemon or engine):

- `AIProviderDescriptor` + compatibility table (static data).
- Provider root resolver: fixed home-relative roots per provider; `CLAUDE_CONFIG_DIR`/`CODEX_HOME` honoured only for the Loadvian process environment and reported as such.
- Provider categories in `StorageCategory` with protected dispositions.
- Root-overlap normalization before scanning.

Required decisions: the current `StorageRoot` invariant "roots never point outside `~/Library`" must be extended for `~/.claude`, `~/.claude.json`, `~/.cursor`, `~/.codex`, `~/.local/share/claude` (D-168). Expected protocol and schema impact: M8-B can stay read-only on protocol 5 if AI inventory is CLI/app-local (like `storage scan`); daemon-served inventory or MCP exposure needs protocol 6; growth history (M8-C) needs schema v6 with backup-before-migrate. Neither is implemented.

Scan limits for production: one scan at a time, background QoS, normal pressure only, 60 s and 500 000 entries default per request (existing `ScanBudget`), stop checks every 1 024 entries or 0.25 s, per-root partial reporting, no hashing, no copying, no content reads. The probe needed ~201 000 entries on this host, so default budgets leave headroom.

## 12. M8-B implementation (2026-12-11, D-172–D-175) [V unless marked]

### 12.1 Scope

Read-only, metadata-only native inventory in `StorageKit/AIWorkspace/` plus two CLI commands. No content reads, hashing, SQLite queries, copies, process command lines or provider execution. No schema change (v5), no IPC change (protocol 5), no MCP tools, no daemon, watcher, schedule or history. Attribution (Q-055) and cleanup planning are unsupported.

| File | Role |
|---|---|
| `AIProviders.swift` | Families, variants (Claude Code CLI, Claude Desktop, Cursor IDE, Codex CLI, Codex Desktop), root specs, operations |
| `AIRootCatalog.swift` | 26 fixed home-relative roots (directories and single files) with classification rules |
| `AIRootPolicy.swift` | Root resolution, duplicate/nesting normalization, environment override evaluation |
| `AIArtifactClassification.swift` | P0–P6/PX classes, deterministic classifier, protected disposition |
| `AIProviderDiscovery.swift` | Installation and version discovery without launching anything |
| `AIProviderCompatibility.swift` | Static capability-specific compatibility registry |
| `AIStorageInventory.swift` | Scanner actor, report model, pure report builder |
| `SRMCLI/AIStorageCommands.swift` | `loadvian storage ai providers` and `loadvian storage ai scan` |

### 12.2 Root policy (D-168, operation-specific, D-172)

- Roots are fixed home-relative paths in code; no user-supplied root exists. Each spec authorizes exactly one operation, `metadata-inventory`; `content-read`, `cleanup-planning`, `cleanup-execution` and `move` are refused for every AI root (`AIStorageRootSpec.authorizes`). Resolution asserts this.
- A root is scanned only if `lstat` shows the expected type (directory or regular file), it is not a symbolic link, and `realpath` equals the expected path. Otherwise it is reported as `symbolic_link`, `unexpected_type`, `not_canonical`, `inaccessible` or `missing` and not traversed.
- `CLAUDE_CONFIG_DIR` and `CODEX_HOME` are read only from Loadvian's own process environment, only these two names, and only to report a status: `not_set`, `matches_default`, `unsupported` (`outside_supported_roots`), `rejected_unsafe` (empty, relative, `/`, non-canonical, home or an ancestor of home, system location, outside home, other volume, symlink) or `unresolved`. The value is never printed or serialized. **An override never adds a root and never grants a scan.** Per provider the report has `assumedConfiguration` (`assumed_default` when the relevant variables are unset or name the default root **in Loadvian's own process**, otherwise `unknown`), `configurationEvidence: loadvian-process-environment-only` and `runningProviderConfiguration: not_verified`. `assumed_default` defines the discovery scope only; it is **not** evidence that running Claude Code, Cursor or Codex processes use the default roots (they may be launched with a different environment, which is never read). The text column is labelled `ASSUMED CONFIG` with the same caveat. (Renamed from `effectiveConfiguration` at M8-B final acceptance.)
- AI roots are distinct types from `StorageRoot`; `StorageRoot.all` still lists only `~/Library` roots, and the cleanup allow-lists are unchanged.

### 12.3 Normalization (TD-M8A-01, resolved for AI inventory)

- **Duplicates:** roots with the same `(st_dev, st_ino)` are reported once (`duplicate`, `duplicateOf`), and their owners are merged.
- **Nesting:** each root's traversal excludes the root identities of all other scanned roots (`ScanIdentityContext`), so a nested root's files, directories and symlinks are counted exactly once, in the nested root. This fixes the M8-A symlink double count.
- **Shared roots:** `~/.claude` and `~/.claude.json` (Claude Code CLI + Desktop) and `~/.codex` (Codex CLI + Desktop) are scanned once and reported with both owners (`shared: true`); family totals count them once.
- **Hard links:** one bounded `(dev, ino)` ledger is shared across all roots of a scan; a full ledger makes the result partial (`hardlink_table_full`).
- **Symlinks and mounts:** never followed; mount points are not crossed (unchanged `FileTreeScanner` behaviour).

### 12.4 Classification and accounting

- Root-level entries become their own groups (`rootFilesAsGroups`), so for example `auth.json` (P0), `sessions` (P1), `*.sqlite*` (P1), `log` (P5), `.tmp` (P6) are classified separately. Groups are classified by fixed rules; the strongest matching class wins, and the root's default category is a floor. Unknown entries are PX.
- Conservative mode: when any writer of a root has an untested or unknown version, classes weaker than P3 (P4/P5/P6) become PX. P0–P3 rules are kept.
- Every disposition is `protected`. `protectedAllocatedBytes` is summed from category dispositions (so P5/P6/PX are included); `unknownAllocatedBytes` is PX only; `candidateBytes` is unavailable with validity `unsupported`; cleanup reports `capability: unsupported`, `evaluation: not_evaluated`.
- Measurements reuse the five-field model without a reclaimable field. Missing values stay unavailable, never 0; any partial root makes its family and the total partial.
- Reports contain root ids, display locations (`~/...`), category ids and counts only, never entry names, session ids, workspace hashes, override values or file contents.

### 12.5 Discovery and compatibility

Discovery reads only `Info.plist` of `/Applications` and `~/Applications` bundles with the expected bundle id, `readlink` of `~/.local/bin/claude` (target must be `~/.local/share/claude/versions/<semver>`), version-named directory names under Claude Desktop's `claude-code`/`claude-code-vm`, and the `version` field of the Codex CLI package manifest inside the app bundle (bounded 256 KiB reads, `O_NOFOLLOW_ANY`). Standalone Codex CLI paths are checked for existence only and never executed, so their version is `unknown`.

| Variant | Validated version | Root discovery | Metadata inventory | Classification | Attribution | Cleanup planning |
|---|---|---|---|---|---|---|
| Claude Code CLI | 2.1.337 | partiallyVerified | verified | partiallyVerified | unsupported | unsupported |
| Claude Desktop | 19.9903.1 (runtimes 2.1.341, 2.1.345) | partiallyVerified | verified | partiallyVerified | unsupported | unsupported |
| Cursor IDE | 3.34.8 | partiallyVerified | partiallyVerified (final run deferred: memory pressure) | partiallyVerified (layout only, Q-053) | unsupported | unsupported |
| Codex CLI | 0.177.0-alpha.2.1 (embedded in ChatGPT.app) | partiallyVerified | partiallyVerified | partiallyVerified (Q-054) | unsupported | unsupported |
| Codex Desktop | 26.1209.21633 (ChatGPT.app, `com.openai.codex`) | partiallyVerified | partiallyVerified | partiallyVerified | unsupported | unsupported |

A different or unknown version (or a different embedded runtime set) is `untestedVersion` for discovery, inventory and classification and switches classification to conservative mode; it never inherits evidence. Not installed is `notInstalled` for every capability.

### 12.6 Real-host validation

One bounded run of the debug build (2026-12-11): the Claude family completed (18.96 GiB allocated, 17 838 files; M8-A probe 18.94 GiB); memory pressure rose to WARN during the run, so the scan stopped itself (`pressure_unsafe`) and Cursor/Codex are partial (unavailable, not 0). 99 848 entries, 9.9 s, 11.7 MiB max RSS. Two defects found by this run were fixed (cumulative duration; protected bytes of an unscanned family shown as 0). `metadataInventory` is `verified` for the exact Claude Code CLI and Claude Desktop versions only; Cursor and Codex stay `partiallyVerified`. Details: `docs/phases/m8-b-report.md` §D.

### 12.7 Root catalog coverage (M8-A 28 probe roots → M8-B 26 specs)

No root was merged or normalized away; the difference is three intentional omissions and one addition, and the allow-list was not expanded beyond that.

| Change | Root | Reason |
|---|---|---|
| Omitted | `~/.local/state/claude` | M8-A found only the empty root directory (1 entry, no files); no documented purpose; no evidence it holds provider data on this host |
| Omitted | `~/.cache/claude` | Same: empty root directory only in M8-A |
| Omitted | `~/Library/Caches/claude-hostloop-plugins` | 0 entries in M8-A; purpose undocumented |
| Added | `~/Library/HTTPStorages/com.openai.codex.binarycookies` (single-file root, P0) | A sibling file of the M8-A `HTTPStorages/com.openai.codex` directory root that the M8-A probe did not cover; cookie stores are credential-class and must be counted and protected |

All other 25 M8-A roots map one-to-one to M8-B specs (Cursor 6/6; Codex 10/10 + the cookie file; Claude 9/12). The omitted locations are not inventoried; if a future provider version starts using them, the report does not show that data. This is covered by the standing caveat `complete_traversal_does_not_prove_all_locations_known` and needs a new PO decision before any catalog extension.

### 12.8 Resource safety and known limits

- Admission: memory pressure must be normal at start and is rechecked during traversal; one detailed storage scan at a time **per process** (`ScanAdmission`, shared with `storage scan`/`storage plan`). Separate Loadvian processes (CLI vs app) are not coordinated, because that would need an IPC change (protocol 5 is frozen for M8-B) [O].
- One shared time and entry budget across all roots (defaults 60 s / 500 000 entries); later roots are reported `not_started` after a budget stop. Cancellation is cooperative.
- APFS clones are counted per reference; allocated bytes are not reclaimable bytes; unique physical usage is unknowable; a complete traversal of the known roots does not prove that every provider storage location is known.

## 13. M8-C Storage Growth & Project Attribution (2026-12-11, D-176–D-181) [V unless marked]

M8-B was accepted with restrictions (D-176): the full real-host inventory of Cursor and Codex is an M8-F release requirement (V-2201), not a passed check.

### 13.1 Persistence (D-177)

- Schema **v6** of the authoritative StateStore adds `ai_storage_snapshots` and `ai_projects` (additive; v5→v6 in the existing single-transaction migration after the verified pre-migration backup `authority.pre-v6-from-v5.sqlite3`). No other table changes.
- The CLI opens the store **offline**: it holds the state directory's instance lock, so the daemon of that directory cannot run at the same time (same pattern as `loadviand recover`). There is no second store and no concurrent second writer.
- In this build only `--test-namespace --state-dir <dir>` is accepted (`NamespaceIsolation`, now in `IPCKit`, rejects production locations). The daemon and `loadviand recover` never upgrade a default-namespace v5 store (`StateStore.defaultNamespaceUpgradeAuthorized = false`; the file stays unchanged, no backup). The installed v1.1 production store is never opened. Enabling production history is TD-M8C-01 (M8-E/M8-F).
- IPC stays protocol 5; no MCP tool was added.

### 13.2 Snapshot model and retention (D-178)

One aggregate snapshot per provider family per `storage ai scan --save`: scan id, start/completion time, methodology version (1), catalog revision and fingerprint, variant observations (status, exact versions, embedded runtimes, assumed configuration, inventory status), root observations (id, resolution, shared, completeness), completeness and validity, logical/allocated/private/protected/unknown/shared-root bytes, file and directory counts, categories (with age), age distribution and the attribution summary. Never stored: per-file data, provider file or directory names, workspace hashes, conversation ids, paths, contents, credentials, process arguments. Payload ≤ 64 KiB; per family 90 complete + 10 partial snapshots, pruned in the same transaction; manual scans only (no scheduler, watcher or background scan). `storage ai history reset --confirm` deletes Loadvian's history only.

### 13.3 Comparability and growth

Two snapshots are comparable only when family, methodology, catalog revision/fingerprint, private-size mode, each variant's installation status, exact versions, embedded runtimes and assumed configuration, and root coverage (id + resolution) are equal and both are complete. Each difference is a reason (`provider_version_changed`, `embedded_runtime_changed`, `root_catalog_changed`, `root_coverage_changed`, `unknown_provider_version`, `baseline_partial`, `current_partial`, …). A family is evaluated independently of other families. A partial snapshot is never a baseline nor the current point. Growth compares the newest complete snapshot with the previous comparable one, or with the newest comparable one at least 7 or 30 days older (`--window`); otherwise `insufficient_history` (a baseline alone always is). Deltas are allocated and logical bytes; percent only with a non-zero baseline; dates are the actual scan completion times; nothing is extrapolated or averaged. Allocated decreases are not verified reclaimed space. A provider upgrade keeps the history but starts a new comparability window.

### 13.4 Age distribution (D-179)

Collected by the same `FileTreeScanner` traversal (no extra scan) with one fixed reference (scan start). Regular files after hard-link and nested-root de-duplication; buckets by completed days (0–7, 8–30, 31–90, 91–180, 181–365, >365) plus `unknown` (missing, invalid or future-dated, the latter counted separately). Access time is never used. Modification age is not last use; old files are not unused, orphaned or safe to delete; every bucket is protected.

### 13.5 Project registry and attribution (D-180, Q-055 restricted)

- Registration is explicit (`storage ai projects register --name --root [--provider]`), stores the canonical root locally, `lstat`s it only and never reports it. `/` and the home folder are refused. Unregistering keeps the id and clears the root; no file is touched.
- Attribution uses only directory names of per-project containers (`~/.claude/projects/*`, `~/Library/Caches/claude-cli-nodejs/*`, `~/.cursor/projects/*`), split one level deeper in the same traversal, compared in memory with a lossy key (every non-ASCII-alphanumeric → `-`, coarser than each provider's own encoding).
- States: `probable` (unique match), `unattributed` (no match, collision, container-level data, or opaque per-session/per-workspace data such as Claude `file-history`, Cursor `workspaceStorage`/`snapshots`, Codex `sessions`), `shared` (provider-global locations: databases, caches, extensions, binaries), `inaccessible` (roots that could not be scanned), `verified` (never produced). Every group is in exactly one state, so bytes are never counted twice; colliding names are excluded from all projects.
- Observations per project are descriptive: `recently_modified` (≤ 30 days), `not_modified_within_range` (> 90 days), `registered_root_unavailable`, `possible_historical_workspace` (root unavailable and old data), `ambiguous_ownership`, `unknown_activity`. None is a cleanup signal.

### 13.6 Provider version tracking and coverage (D-181)

History reports version changes, embedded runtime changes, disappearance and reinstallation, unknown versions, several observed versions and shared roots with mixed writer versions, and catalog revision changes. Unknown versions stay conservative and protected; metadata discovery of known roots continues after an update. The catalog revision `m8b-2026-12-11` is recorded per snapshot; three roots empty in M8-A are pending coverage (TD-M8C-03) and are never measured.

### 13.7 Validation

Synthetic fixtures only: StateStore (v6 migration, rollback on failure, production-upgrade refusal, retention, reset, registry lifecycle), StorageKit (age boundaries, future/missing timestamps, hard-link-safe age, attribution, collisions, privacy, growth, comparability, version events) and CLI (test-namespace gate, offline lock, register → scan --save → history/growth/age/projects, privacy). The real-host run was deferred (memory pressure WARN at start, no waiting, D-176).

## 14. M8-D Safe Cleanup Intelligence (2026-12-11, D-182–D-188) [V unless marked]

M8-C was accepted with restricted real-host validation (D-182). M8-D adds a read-only review and a non-executable plan preview. Detection, review, planning and execution stay separate; execution is not authorized and no code path can reach it.

### 14.1 Architecture reuse

Reused: `FileTreeScanner` (descriptor-relative, `O_NOFOLLOW_ANY`, no mount crossing, hard-link de-duplication), `ScanBudget`, the normal-pressure gate, `ScanAdmission`, background traversal and cancellation, the M8-B root catalog, classifier and `AICompatibilityRegistry`, M8-C age reference and attribution, `AIByteDelta`. Not reused on purpose: the M7 `CleanupPlanner`/`CleanupReviewBuilder` and executor operate on `StorageRoot`/`StorageCategory`; feeding AI roots into them would widen executor reach (D-173), so the AI preview is a separate type (D-186). The M7 executor allow-list (`CleanupOperation`) is unchanged; AI roots authorize `metadata-inventory` only.

### 14.2 Review model (D-183)

One observation per (root, category), aggregated; raw names are never kept or reported. Each carries family, writer variants and observed versions, root id and `~/` location, category, class, purpose, group/file counts, logical/allocated/private bytes, completeness, age evidence at the threshold, classification evidence, ownership (`single_writer`, `shared_writers`, `writer_not_installed`, `writer_version_unknown`), regenerability, active use, rule id, descriptive findings, reason codes and the disposition. Dispositions: P0–P3 `protected`; PX `unknown`; P4–P6 `review_required` unless every D-185 requirement holds (`verified_cleanup_candidate`). A protected-descendant rule makes the parent `protected`. Bounded at 512 observations with an explicit `truncated` flag.

### 14.3 Age threshold (D-184)

`--older-than N` (1–3650, presets 30/60/90/180/365, default 90). Older means `floor((reference − mtime)/86 400) > N`, counted per regular file in the same traversal. Future-dated, missing and invalid times are `uncertain`. A scope is entirely older only when no file is recent or uncertain and the newest entry (directories included) is older. Never access time, never last use.

### 14.4 Runtimes, leftovers, workspaces (D-188)

- Claude Code CLI builds (`~/.local/share/claude/versions`, listing + `lstat`, never executed): the launcher target is protected; other builds are review required (`runtime_reference_unresolved`, `running_sessions_not_observable`, `provider_manages_retention`); builds outside the two newest are flagged `potentially_unreferenced_runtime`. Evidence: the native installer deletes old versions itself, keeping the two newest, the launcher target and versions of running sessions (https://code.claude.com/docs/en/setup, accessed 2026-12-11).
- Claude Desktop embedded builds (`claude-code`, `claude-code-vm`): names only, review required; the CLI and Desktop may use different builds.
- Provider presence: installed / installed version unknown / installation not detected; data without a detected installation; data shared with an installed variant. Detection is location-based (for example only the native Claude launcher), so "not detected" never means "uninstalled"; leftover data containing P0–P3 is protected.
- Workspaces: M8-C attribution at the selected interval; registered projects and unattributed family data are always review required (`attribution_is_probable_at_most`, `missing_path_is_not_abandonment`, `unattributed_is_not_orphaned`).

### 14.5 Provider evidence and rules (D-185)

| Rule | Scope | Evidence (accessed 2026-12-11) | Status and reasons |
|---|---|---|---|
| `claude.debug-logs.v1` | `~/.claude/debug` | claude-directory: per-session debug logs; deleting loses nothing user-facing; swept after `cleanupPeriodDays` (default 30) | review-only: provider-managed retention, shared writers (Claude Desktop builds not validated), active use unverifiable, cleanup planning not validated |
| `claude.shell-snapshots.v1` | `~/.claude/shell-snapshots` | removed on clean exit; sweep clears crash leftovers; nothing user-facing | review-only: same reasons |
| `claude.cache.v1` | `~/.claude/cache`, `stats-cache.json` | only `cache/changelog.md` documented (refreshed); `stats-cache.json` holds `/usage` totals | review-only: scope not fully documented, data loss possible |
| `claude.cli-versions.v1` | `~/.local/share/claude/versions` | setup: installer keeps two newest + launcher + running | review-only: provider-managed, references unresolved |

Every other category (all Cursor and Codex P5/P6, Claude Desktop logs) has no rule: no vendor documentation of disposable or regenerable semantics for the installed versions (Q-053, Q-054 open). A directory name (cache, logs, tmp) is never evidence. Result: **zero real verified candidates**; the candidate estimate is `unsupported`.

Candidate requirements (all must hold): candidate-eligible rule for the exact (root, category); every writer of the root installed with a version in the rule's validated list; non-conservative classification; resolved, non-nested root with `(dev, ino)`; complete measurement without overflow or `<other>` grouping; no symlinks, hard links, mount crossings or unverified entries; known private size when measured; threshold ≥ rule minimum and the scope entirely older; documented regenerability; active use established by the rule; no protected descendant rule. Rule maintenance: rules are native code reviewed in the repository; each provider release needs re-validation of `validatedWriterVersions`; the rule catalog fingerprint and root catalog revision invalidate previews.

### 14.6 Plan preview and estimates (D-186)

`storage ai plan` emits `AICleanupPlanPreview`: `planID` (deterministic), creation and expiry (15 min), `executable: false`, `executionCapability: disabled`, status (`candidates_present`, `no_eligible_candidates`, `unsupported`, `partial`, `not_evaluated`), entries for verified candidates only (scope, provider and version evidence, logical/allocated/private bytes, root identity), exclusions by disposition, protection reasons, estimated effects and measurement uncertainty, `synthetic` flag. Estimates: `not_evaluated` without a scan; `unsupported` when no candidate-eligible rule exists; `partial` when a root with candidate rules was not completely measured; `evaluated` with a sum over candidates only (zero is valid). Allocated bytes are never presented as reclaimable space. The preview is not persisted and nothing can apply it.

### 14.7 Before/after verification (D-187)

`AICleanupVerification` records plan id, mode (Trash or permanent), before/after scope measurements, logical, allocated and volume-free deltas, completeness and concurrent-activity uncertainty. A Trash move reports `scope_reduced_space_pending_trash` and `none_until_trash_emptied`; physical reclaim is never claimed. Validated with synthetic values only.

### 14.8 Future execution safety contract [P]

A later, separately authorized milestone must: revalidate immediately before execution (plan not expired, rule catalog, root catalog and writer versions unchanged, active use re-checked); open every component descriptor-relative with `O_NOFOLLOW_ANY` and verify ancestor and target `(dev, ino)`; refuse hard links, symlinks and mount crossings; re-check protected descendants; require explicit per-plan user confirmation on the trusted approval surface; use the existing executor gates (reservation, namespace, development gate) and Trash-first staging where applicable; handle cancellation and partial failure with per-item results; verify after the operation with the D-187 model. TD-M7B-01/02/03, TD-M8D-01/02 and an independent review are prerequisites; TD-M8B-01 remains an M8-E prerequisite.

### 14.9 Validation

Synthetic fixtures (StorageKit `AICleanupReviewTests`, 16 tests; CLI review/plan parsing and privacy, 2 tests; executor refusal of an AI scope, 1 test). One optional bounded real-host review ran at normal pressure (V-2202): complete, 0 verified candidates, estimate `unsupported`; it is not the V-2201 release verification.

## 15. M8-E Native UI & Integration (2026-12-11, D-189–D-196) [V unless marked]

M8-D was accepted (D-189). M8-E puts the M8-B/C/D engine into the native app. It adds no new engine capability, no execution, no schema change (v6 stays test-namespace only), no IPC change (protocol 5) and no MCP change.

### 15.1 Cross-process scan admission (TD-M8B-01, D-190)

`ScanAdmission` now has two layers. The first is an in-process flag, so one process runs one detailed scan. The second is an exclusive, non-blocking `flock` on `<per-user temp>/loadvian-admission/scan-admission.lock`.
- **Shared by every scan.** `storage scan`, `storage plan`, `storage ai scan|review|plan` and the app all take the same lock. An MCP client that runs the CLI goes through the same path.
- **Fixed location.** The per-user temp directory comes from `confstr(_CS_DARWIN_USER_TEMP_DIR)`, never from `TMPDIR` or user input.
- **Safe lock file.** The directory is created `0700` and must be owned by the user with no group or other bits. The lock file is opened with `O_NOFOLLOW` and must be a regular `0600`-type file owned by the user with one link.
- **Busy is reported, never waited on.** When another process holds the lock, the result is the explicit refusal `scan_busy_other_process` with the holder PID. It is never a silent wait or retry.
- **Fails closed.** When the location is unusable the result is `scan_admission_unavailable`.
- **No stale locks.** The kernel releases the lock when the holding process exits, crashes or is killed. The lock file is left in place on purpose; deleting it would race with another process.
- **Host-wide, not per namespace.** It protects the shared host budget (disk I/O, memory) across the production and test namespaces. Namespace isolation of stores is unchanged.
- **Pressure is checked first.** The pressure gate runs before admission, so a refused scan never takes the lock.
- **Why not the daemon.** Daemon-mediated admission would need protocol 6, which is not authorized.

TD-M8B-01 is **resolved**. Evidence: `ScanAdmissionTests` (7 tests), including a real second process (`/usr/bin/lockf`) holding the lock and releasing it when terminated, and unsafe locations failing closed.

### 15.2 Shared service layer (D-192)

`AIWorkspaceService` (SRMCLI) is the one entry point for the CLI and the app:
- `discover` lists providers without any traversal.
- `scan` validates the threshold, then runs **one** bounded traversal. From it, it builds the report, runtime inventory, review and non-executable preview. It reports progress and supports cancellation.
- `validatedProjectRoot` uses `realpath` and `lstat` only.

`AIWorkspaceHistory` opens the isolated test-namespace store offline for each call (`AIHistorySession`, instance lock, `NamespaceIsolation`). `storage ai review|plan` and `history projects register` now use the service, and their output is unchanged.

### 15.3 Navigation and views (D-191)

There is one sidebar destination, **AI Workspace** (`sparkles.rectangle.stack`). It is listed under Monitor after Storage and is the last `Destination` case, so the existing ⌘1…⌘0 shortcuts keep their targets (D-196). It has six segmented sub-views:

| View | Content |
|---|---|
| Overview | Families, installed variants, logical / reported allocated / private bytes, protected and unknown totals, a per-family bar chart and modification-age buckets. Before a scan, values read "Not scanned", never 0. |
| Providers | Variants with version evidence, last validation and assumed configuration. Roots appear as `~/…` with shared / counted-once pills. Categories and coverage limitations are shown. |
| Growth | Saved snapshots (PointMark only, no interpolated line), comparable windows (latest/7/30) with their non-comparable reasons, and version events. Save, reload and reset (with confirmation) appear only in the isolated development namespace. |
| Projects | Register (name, folder chosen with `NSOpenPanel`, optional provider) and remove with confirmation. Attribution is labelled probable at most. Removing a project never deletes files. |
| Cleanup Review | Threshold presets 30/60/90/180/365 days and a custom value (1–3650). Changing the threshold shows "Scan at N days" and never rescans by itself. Disposition counts, a filterable read-only list (family, disposition, class, older-only; at most 200 rows, no checkboxes), runtimes, provider presence, workspaces, and the plan preview card with no apply button. |
| Compatibility | Per-variant capabilities (root discovery, metadata inventory, classification, attribution, cleanup planning) with evidence, plus an execution row that always says "Disabled in this version", and a version-change notice. |

Integration elsewhere in the app:
- The Overview page has a summary card. It shows the last scan or "No scan yet" and never starts one.
- The Storage page has a link card to AI Workspace.
- Settings has a read-only "AI Workspace History" section that states availability.
- Demo mode shows a notice. It never runs discovery or a scan and shows no history.

### 15.4 Scan lifecycle

The phases are `idle`, `discovering`, `scanning`, `completed`, `partial`, `cancelled`, `busy`, `pressure_denied`, `permission_denied` and `failed`.
- **Start.** Every scan starts from an explicit button; nothing scans on appearance.
- **Progress.** Progress shows entry counts only, never a percentage, relayed at most every 0.4 s. Traversal runs detached at utility priority.
- **Cancel.** Cancel stops the traversal, and the scan reports `cancelled`.
- **Stale results.** A generation counter discards results from an older scan.
- **Pressure.** The app refuses a scan when the host condition is warning or critical, or the resource policy is constrained (`DeviceMeasurementGate`). The engine's own normal-pressure check also applies.
- **Refusals.** Busy and pressure refusals are shown as such and are never retried automatically.

### 15.5 History availability and the production migration gate (D-193)

Production history needs the v5→v6 upgrade of the authoritative store, which is not authorized (`StateStore.defaultNamespaceUpgradeAuthorized = false`, TD-M8C-01). The app therefore never opens or migrates the production store:
- **Release builds, and development builds without the variable:** history shows "Not available in this version" and says why.
- **Development builds with `LOADVIAN_DEV_AI_HISTORY=1`:** history uses the isolated test-namespace store `<per-user temp>/loadvian-ai-dev-state`, validated by `NamespaceIsolation`, offline only and labelled as development data. The code path is compiled in only under `#if DEBUG`.
- **Directory depth fix:** the isolated directory sits one level under the per-user temp directory because `SecureDirectory.ensure(create: true)` creates one level only. The first real-app check found that the earlier nested path failed with `permission_denied`. A regression test now covers it.
- **Demo:** no history.

### 15.6 Privacy and accessibility (D-195)

Privacy:
- Locations are shown as `~/…`. Any absolute path is shortened to `…/<last component>`.
- No session identifiers, file names, contents, transcripts or private configuration values are read or shown.
- Project roots are never traversed. Diagnostics show machine-readable codes, localized when known.

Accessibility:
- Every value tile has a combined accessibility label.
- Status pills carry text, not colour alone.
- Charts carry accessibility labels, and each review row is one combined accessibility element.
- Destructive buttons use the destructive role and confirmation dialogs.

### 15.7 Execution restrictions (D-194)

- Nothing in the AI Workspace is selectable for deletion. `AIReviewFilter.isSelectable` returns true only when execution is authorized and the item is verified, and execution is never authorized in this build.
- The preview shows `executable: false` and `executionCapability: disabled`.
- An `unsupported` or `not_evaluated` estimate is shown as such, never as a verified zero. `zeroIsNotAFinding` holds whenever the status is not `evaluated`.
- No apply, force or move control exists. The M7 executor allow-list is unchanged.

### 15.8 Compatibility limitations

Compatibility is shown exactly as `AICompatibilityRegistry` records it:
- Attribution is "not supported" for every variant.
- Cursor and Codex have no cleanup rules (Q-053, Q-054).
- The Claude Desktop embedded builds and the Codex build bundled in the ChatGPT app are partially verified at most.

Nothing is upgraded to "verified" by the UI.

### 15.9 V-2202 against V-2201

V-2202 (M8-D, development build, normal pressure) completed one metadata traversal of all three families, including Cursor and Codex. That shows a complete Cursor and Codex traversal is achievable with the current engine and root catalog.

V-2202 does **not** satisfy V-2201:
- It ran on a development build, not the M8-F release candidate.
- It is a single observation through `storage ai review`; per-family coverage, entry counts and completeness were not recorded as release evidence.
- It was not initiated from the M8-E app.
- The M8-E real-app check could not repeat it: the app refused the scan with `pressure_denied`, because swap was about 90 % used and the resource policy was not normal. Per the brief it was not retried.

V-2201 stays an M8-F release requirement and is not shown as passed.

### 15.10 M8-F execution-gate prerequisites [P]

A future milestone that would enable any AI cleanup execution needs all of the following:
1. **Closed debt.** TD-M7B-01/02/03 must be closed.
2. **Active-use evidence (TD-M8D-01).** An approved, narrowly scoped signal must be available.
3. **Writer versions (TD-M8D-02).** Exact validated versions are required for every writer of a shared root.
4. **Real candidate evidence.** At least one rule needs vendor-documented regenerability for the installed versions. Synthetic rules never count.
5. **Authorization isolation.** A separate operation authorization for AI roots is required. Today AI roots authorize `metadata-inventory` only (D-172).
6. **Revalidation at execution time.** The plan, both catalogs, writer versions, identity `(dev, ino)` of ancestors and targets, protected descendants and active use are all re-checked immediately before execution.
7. **Race-safe operations.** Every component is opened descriptor-relative with `O_NOFOLLOW_ANY`; hard links, symlinks and mount crossings are refused.
8. **Trash first** where possible, with recovery guidance.
9. **Before/after verification** with the D-187 model and per-item results.
10. **Trusted approval surface.** Explicit per-plan confirmation is required, with the development gate kept in development builds.
11. **Independent security review** and explicit PO acceptance.

Release-side requirements are listed separately in `docs/roadmap.md` (M8-F): V-2201, the v5→v6 production upgrade decision (TD-M8C-01) and V-2107.

## 16. M8-F.1 Release Hardening (2026-12-11, D-197–D-203) [V unless marked]

**Scope.** Hardening and acceptance preparation only. No new feature. No change to IPC (5), MCP, cleanup, the executor allow-lists or the rule catalog (zero real candidates). No production migration (D-197).

### 16.1 Scan admission (D-198)

- **Location.** `confstr(_CS_DARWIN_USER_TEMP_DIR)` is the per-user `/var/folders/…/T/`, mode `0700` and owned by the user. The admission directory `loadvian-admission` is created `0700`. It is opened with `O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC` and checked by `fstat`: it must be a directory, owned by the effective user, with no group or other bits. A symlinked directory is refused with `unsafe_directory`.
- **Lock file.** `openat(dirfd, "scan-admission.lock", O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0600)` and `fstat`: it must be a regular file owned by the user, mode `0600`, with link count 1. A hard link is refused with `unsafe_lock_file`.
- **Lock.** `flock(LOCK_EX|LOCK_NB)`. If another process holds it, the scan gets an explicit busy refusal with the holder PID; it never waits.
- **Replacement check.** After locking, `fstatat(dirfd, name, AT_SYMLINK_NOFOLLOW)` must report the locked `(dev, ino)`. If it does not, the lock is released and the scan is refused (`lock_file_replaced`). Loadvian never unlinks or renames the file, so normal operation cannot replace an active lock.
- **Lifetime.** The descriptor lives exactly as long as the admission. It is closed on release, and the kernel drops the lock on exit or crash. `O_CLOEXEC` keeps child processes from inheriting it. This is tested by holding the lock while spawning a child, releasing it, and admitting again.
- **Pressure.** Pressure is checked before admission and again right after it, by `StorageScanner` and `AIStorageInventory`. On refusal the admission is released at once. The traversal keeps its own per-entry pressure and budget checks (M8-B).
- **Interoperability.** One admission covers `storage scan/plan` and `storage ai scan/review/plan`, from the CLI or the app, and from any namespace, because the lock is per user and not per state directory. Unit tests isolate it with `ScanAdmission.isolateForUnitTests()`.
- **Limits.** The lock is per macOS user, not system-wide: two users scan independently. Binaries without the mechanism (v1.0.0, the installed v1.1.0) neither take nor honour it. A process of the same user that deliberately removes or replaces files in its own temp directory is out of scope; it can already change that user's data. No IPC v6.

### 16.2 UI and localization (D-199)

- **Overview tiles.** Equal minimum height (104 pt) and up to three detail lines. Every tile has an explanation.
- **Scan bar.** "Last scan" moved to a second line, so the bar fits the 920 pt minimum window.
- **Compatibility.** Method and limitation text is localized (`AIEvidenceText`), and the raw registry text is kept as a tooltip.
- **Refusals.** The phase pill names the cause: memory pressure, host resources or resource policy.
- **TR terminology.** The terms follow the PO list. "Protected" is explained as *excluded from cleanup*, never as unreclaimable. The Review tab is "İnceleme".
- **Screenshots.** The UI was checked in a development preview at the default size in dark appearance (git-ignored `private/m8-f1/`). Light appearance was not captured again; the views use only system and DesignSystem colours.

### 16.3 Compatibility registry check (§10 of the brief)

`loadvian storage ai providers` read installed versions from bundle `Info.plist` and the launcher link target. No provider app was launched. Results (2026-12-11):

| Variant | Installed | Validated |
|---|---|---|
| Claude Code CLI | 2.1.337 | 2.1.337 |
| Claude Desktop | 19.9903.1 | 19.9903.1 |
| Cursor IDE | 3.34.8 | 3.34.8 |
| Codex CLI | 0.177.0-alpha.2.1 | 0.177.0-alpha.2.1 |
| Codex Desktop | 26.1209.21633 | 26.1209.21633 |

Every installed version matches its validated version. Capability statuses are unchanged: there was no promotion, and attribution and cleanup planning stay `unsupported`. An unknown version keeps discovery safe, keeps every item protected, voids cleanup assumptions and discloses incomplete coverage (M8-B/D, unchanged). There are no remote rules.

### 16.4 Migration, rollback and release

- The production migration contract and the rollback procedure are in `docs/upgrade-and-rollback.md` §6–§10 (D-200).
- The release-candidate configuration is in `docs/release-signing.md` §6 (D-201).
- The draft notes are `release/v1.2.0/RELEASE_NOTES.md`.
- The public release path is proposed in D-202.
- The real-host verification rule is proposed in D-203.

## 17. M8-F.2A Production History & Registry Integration (2026-12-11, D-204–D-207) [V unless marked]

**Root cause of the gap (TD-M8C-01).** M8-C stored history in the authoritative v6 store but reached it only offline, holding the state directory's instance lock. That model cannot run beside a running service, so it was confined to isolated test namespaces, and release builds had no history and no registry.

**Architecture.** The running `loadviand` is the only owner of `ai_storage_snapshots` and `ai_projects`. Clients use one interface (`AIHistoryAccess`) with two implementations:
- `AIHistoryServiceSession` (production): socket, `daemon.hello` first, protocol 6 required, typed requests only.
- `AIHistorySession` (offline, instance lock): only `--test-namespace --state-dir` stores and the development app variable `LOADVIAN_DEV_AI_HISTORY=1` (D-193).

`AIWorkspaceHistory` (app) and `AIHistoryCLI` / `storage ai scan --save` (CLI) choose the backend; growth, version events and attribution are still computed on the client from the decoded snapshots (`AIGrowthAnalyzer`, `AIVersionTracker`, `AIAttributionEngine`), unchanged. No second database, daemon or persistence path.

**Protocol and authority.** IPC v6, six methods (`docs/ipc-protocol.md` §11). Only the app next to the daemon or `loadvian storage …` next to it (`TrustedSurfacePolicy.verifyHistory`), never `mcp`. No AI MCP tools. Writes need normal mode and run through `LeaseAuthority.historyWrite` (lock, mutable store, `guarded` error classification).

**Validation and provenance (D-206).** See the decision. Saved data is labelled `client_reported_validated`: the service checks form, catalog and limits, not the measurement. History does not promote compatibility and creates no cleanup authorization (`AICleanupRuleCatalog`, the executor allow-list and the plan preview are unchanged).

**Privacy.** Unchanged aggregate payloads (no per-file rows, names, transcripts, credentials, provider DB contents, process arguments, workspace hashes or session ids). Project roots are stored for matching and returned only to trusted surfaces; the CLI never prints them. Root checks use `realpath` and `lstat` only.

**UI.** Growth and Projects use the service path in release builds. States: service not running, older (incompatible) service, refused client, store unavailable — each localized EN/TR; nothing is fabricated. The first save shows insufficient history; two comparable complete saves show growth; incomparable saves keep their reason. Reset and project removal keep their confirmation dialogs. No automatic scan or save.

**Limits (open).**
- Production use needs the store upgrade (RB-F1-01); with the gate closed a v1.2 service on a v5 production store is in recovery mode and history writes are refused.
- Verified only with isolated test-namespace services and the real `loadviand`/`loadvian` binaries of this build; no live app screenshots (V-2401).
- A v1.2 CLI against a v1.1 service is refused (TD-M8F2A-02).
