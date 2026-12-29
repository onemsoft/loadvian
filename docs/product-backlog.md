# Product Backlog

Priority: P0 = MVP-critical, P1 = v1, P2 = later. Phase = target phase. All items are proposals.

Milestones (D-075, see roadmap): M0 = phases 00–00-A, M1 = 01–03, M2 = 04–05, M3 = 06 (Alpha), M4 = 07–08 (Beta), M5 = 09–10 (v1.0), M6 = 11. Low-risk debt is deferred here instead of opening extra remediation phases (D-074).

Release state (2026-12-10, D-131): Loadvian v1.0.0 is publicly released and development is complete. Every open item below is preserved unchanged as the future backlog; none is scheduled. M6 Onemsoft HQ integration is deferred until HQ is ready (D-132). Post-v1.0 Product Owner feedback (2026-12-11) is recorded in its own section below as proposed v1.1–v1.3 groupings, not approved milestones (D-133).

## Epics

| ID | Epic | Phase | Milestone | Priority |
|---|---|---|---|---|
| E1 | Simulator & runtime discovery | 01 (read-only foundation done in Phase 01) | M1 | P0 |
| E2 | Resource sampling & attribution | 02 | M1 | P0 |
| E2b | Host-wide Resource Intelligence | 02 | M1 | P0 |
| E12 | Recovery, degraded mode, quarantine | 04 | M2 | P0 |
| E3 | Optimization provider (SimSlim) | 02 | M1 | P1 |
| E4 | Storage analysis & safe cleanup | 03 | M1 (executor: after Q-016, milestone open) | P1 |
| E5 | Daemon, state store, protocol | 04 | M2 | P0 |
| E6 | Leasing, pools, reset policies | 04 | M2 | P0 |
| E7 | Policy engine & build coordinator | 05 | M2 | P0 |
| E8 | Dashboard app | 06 | M3 | P1 |
| E9 | MCP & agent integration | 07 (min. in 05) | M4 (min. M2) | P0 |
| E10 | Menu bar & notifications | 08 | M4 | P2 |
| E11 | Hardening, benchmarks, release | 09–10 | M5 | P0 |
| E13 | Localization EN/TR (D-045) | 06–08, 10 | M3–M5 | P1 |

## Stories

| ID | Epic | Story | Acceptance | P |
|---|---|---|---|---|
| S-101 | E1 | As a developer I can list devices and runtimes with state, ownership and runtime availability | Matches `simctl list -j`; works with cryptex runtimes. **Phase 01: devices/runtimes/state/availability done (`srm devices list`, `srm runtimes list`); ownership pending (leases, Phase 04)** | P0 |
| S-102 | E1 | Device inventory updates on FSEvents without polling | Change visible ≤ 2 s after `simctl create`. **Deferred: observing it needs device changes (S-02)** | P1 |
| S-103 | E1 | Boot state is reported from CoreSimulator, independent of Simulator.app windows | Test: close window, device still Booted | P0 |
| S-201 | E2 | Host snapshot: pressure, swap rate, compressor, CPU, disk | Within 5 ms per sample. **Phase 02: done (`srm resources watch`, 0.2–0.65 ms per sample)** | P0 |
| S-202 | E2 | Per-simulator footprint and process count | ±10 % vs SimSlim `measure`. **Phase 02: implemented (`srm devices resources`), not live-verified (no booted device; SimSlim not installed)** | P0 |
| S-203 | E2b | Group processes into applications/agents (Claude, Codex, Cursor, Chrome, Brave, others) with attributed footprint and confidence | Unknown ≠ 0; sums labelled "attributed". **Phase 02: done (`srm host top`)** | P0 |
| S-205 | E2b | Show host counters (pressure, compressor, swap rates) separately from attributed sums | Never present process sums as host usage. **Phase 02: done** | P0 |
| S-206 | E2b | Count unmanaged simulators, XCTest clones and builds as load | Labelled unmanaged | P0 |
| S-207 | E2b | Read-only MCP tool `host_top_consumers` | No termination capability anywhere | P1 |
| S-204 | E2 | Detect unmanaged builds and simulators | Labelled "unmanaged" | P0 |
| S-301 | E3 | Detect SimSlim path/version and compatibility | Disabled outside version range. **Phase 02: done (`srm providers simslim status`)** | P1 |
| S-302 | E3 | `dev-light` profile applies SimSlim to disposable devices and runs `doctor --requires` | Lease handed out only if doctor OK | P1 |
| S-401 | E4 | Storage report with logical/allocated/private sizes per category | Unreadable ≠ 0. **Phase 03: implemented (`srm storage summary/scan/devices/runtimes`); real-host detailed sizes pending a normal-pressure window (Q-026)** | P1 |
| S-402 | E4 | Cleanup plan with five measurement fields; execution only via trusted approval surface; Trash never reported as reclaimed | Safety suite green; disabled until approval surface exists. **Phase 03: dry-run plans only (`srm storage plan`, `executable: false`); execution not implemented (Q-016)** | P1 |
| S-501 | E5 | Single-writer daemon with SQLite WAL and one Unix socket transport (protocol v2 since Phase 04-A) | Two daemons cannot run. **Phase 04: implemented (foreground `srmd`, `flock`, second instance exits 75), fixture- and multi-process-verified** | P0 |
| S-502 | E5 | Protocol limits: frame size, timeouts, rate limits, session binding, replay-safe ids | Fuzz tests pass. **Phase 04: limits implemented and tested (64 KiB/1 MiB, timeouts, 20 req/s, sessions, `requestId` idempotency); fuzzing deferred to Phase 09. Phase 04-A: protocol v2, aggregate limits (global, per process, expensive reads), per-session sequence (D-061, D-064, D-069)** | P0 |
| S-1201 | E12 | Degraded mode on integrity failure: preserve files, observe-only, admission suspended | No automatic discard of state. **Phase 04: recovery mode implemented (mutations refused, state preserved)** | P0 |
| S-1202 | E12 | Explicit recovery procedure with ownership-journal reconciliation | Uncertain devices stay quarantined. **Phase 04: `srmd recover --acknowledge` implemented; ownership journal for real devices deferred** | P0 |
| S-601 | E6 | Acquire/renew/release fenced leases with TTL | Zero double grants in stress test. **Phase 04: implemented for synthetic devices; concurrent in-process, two-connection and multi-process races verified (light load only, host at WARN)** | P0 |
| S-602 | E6 | End leases of dead clients (pid + start time) and move devices to `reconciling` | Device never re-granted while workload uncertain. **Phase 04: bound sessions end `holder_lost` on disconnect; restart ends all authority; production probe always `unknown` → quarantine** | P0 |
| S-605 | E6 | Quarantine state with user-visible reasons and resolution actions | **Phase 04: quarantine + reasons implemented; resolution only in test namespace (production needs Q-016/Q-033)** | P0 |
| S-603 | E6 | Pools with warm reuse and idle shutdown (managed devices only) | User devices never shut down | P1 |
| S-604 | E6 | Detect lease violations (leased UDID in foreign xcodebuild argv) | Event logged | P2 |
| S-701 | E7 | Admission by request kind; hard gates before reuse; no grants under critical pressure | Property tests | P0 |
| S-702 | E7 | Hysteresis and cooldown | No oscillation in replayed traces | P0 |
| S-703 | E7 | `build` / `exec` wrapper with build slots, destination injection, per-worktree DerivedData identity and per-identity lock | No two builds write one DerivedData | P0 |
| S-704 | E7 | Parallel testing caps | Worker count limited by policy | P1 |
| S-901 | E9 | MCP tools: lease_acquire/renew/release/status, pool_status, resources_snapshot | Works in Claude Code, Codex, Cursor | P0 |
| S-902 | E9 | Agent instruction snippets (CLAUDE.md/AGENTS.md) printed, not auto-written | — | P1 |
| S-1101 | E11 | Overhead benchmarks in CI-like harness | Budgets met | P0 |
| S-105 | E1 | Developer harness `srm status` / `--json` with stable envelope and exit codes (D-028) | JSON valid, deterministic, no ANSI; errors on stderr | P0 |
| S-1203 | E12 | Benchmark recovery never adopts devices from intent + name (D-029); future explicit per-UDID recovery authorization | `UNCERTAIN` reported, nothing deleted | P0 |
| S-208 | E2b | Attribute `node`-hosted CLI agents (Claude Code, Codex CLI, MCP servers) with confidence | Depends on Q-021 | P0 |
| S-209 | E2b | Resolve the application a macOS service works for (WebKit content, Virtualization) | Only with a public API; otherwise stays `macos_services` | P2 |
| S-210 | E2 | Validate per-device attribution on a booted simulator (S-01) | `matched/partial` → verified; compare with `simslim measure` | P0 |
| S-403 | E4 | Storage attribution per simulator, runtime (counted once) and DerivedData project with confirmed/probable/ambiguous/unknown | Runtimes never per device; workspace paths never printed. **Phase 03: implemented** | P1 |
| S-404 | E4 | Phase 04 interface: daemon persists `StorageInventory`/`CleanupPlan` snapshots and serves them over the socket; one scan at a time, cancellable | No scan triggered under WARN/CRITICAL; snapshot age exposed | P1 |
| S-405 | E4 | Phase 05 interface: admission reads volume available capacity and plan totals as inputs; DerivedData policy uses `DerivedDataAttributor` identities | Admission never starts a scan; unknown storage ≠ free | P1 |
| S-406 | E4 | Storage executor (after Q-016): plan re-derivation, single-use approval token, per-item `(dev, ino)` re-validation, Trash-first, audit, observed free delta | Safety suite incl. TOCTOU green; Trash never reported as reclaimed | P1 |
| S-1301 | E13 | App UI in EN/TR via String Catalogs, follows macOS language, System Default / English / Turkish override | Completeness test: every key translated; fallback to English | P1 |
| S-1302 | E13 | CLI human-readable output localizable; JSON keys, error codes, commands stay English | Snapshot tests in both languages; JSON identical across locales | P1 |
| S-1303 | E13 | Notifications and menu bar EN/TR | Completeness test | P2 |
| S-1304 | E13 | EN and TR README/public docs at release | Both present and in sync at release | P1 |
| S-1306 | E13 | Storage `reasons` (risk/plan explanations) become stable codes with arguments; English sentences only in the render layer | `storage plan --json` identical across locales; schema change recorded | P1 |
| S-1307 | E13 | Language setting System Default / English / Turkish; switching changes no business-logic behaviour | Phase 06 | P1 |
| S-1308 | E13 | A new language can be added through catalogs only | No change to domain targets; fallback tests green | P2 |
| S-1305 | E13 | Locale-aware number, date and byte formatting in human output | Tests for `en` and `tr` (decimal separator, dates) | P1 |

## Future milestone candidates (post-v1, unassigned)

These proposals extend existing stories and depend on separate phase approval. They do not change M0–M6 deliverables, acceptance gates, or release commitments. See the [future milestone sequence](roadmap.md#future-milestone-candidates-post-v1-unassigned).

| ID | Feature | Extends | Acceptance evidence |
|---|---|---|---|
| S-211 | Process Disk I/O Monitor | S-203, S-208, S-209 | Show per-process and app-group read/write deltas over a bounded sample; use PID plus start time, separate host totals, and report inaccessible or missing counters as unknown. |
| S-212 | Swap Activity Monitor | S-201, S-205 | Expose swap-in/out page deltas and rates beside pressure and allocated/used swap. Use monotonic intervals, handle counter resets, and distinguish logical page movement from physical SSD writes. |
| S-407 | AI Workspace Storage Analyzer | S-401, S-403 | Classify approved local roots as generated output, cache, logs, or protected state. Use metadata by default; preserve projects, sessions, credentials, settings, MCP, skills, and memory. |
| S-408 | AI Runtime Artifact Detection | S-407 | Distinguish active runtimes, historical installer staging, and VM session state with version, ownership, references, and open-file evidence. Keep ambiguous items protected. |
| S-409 | Storage Growth Tracking and Simulator Growth Tracking | S-401, S-403, S-404 | Compare sparse local samples by stable path or device identifier. Count shared runtimes once, label unavailable samples and scan coverage, and suspend expensive scans under pressure. |
| S-410 | Cursor Snapshot Analyzer | S-407, S-408 | Separate staged packs from committed/shared objects and Cursor User state. Require positive reference and open-file checks before suggesting staging candidates; never infer removability from age alone. |
| S-411 | Spotlight Advisor | S-211, S-407 | Report observed index status, exclusion visibility, and short CPU/I/O samples with permission gaps. Provide scoped advice without changing macOS settings or promising a measured gain before comparison. |
| S-406 follow-up | Safe Cache Cleanup | S-402, S-406, Q-016 | Reuse the existing executor gate. Exclude protected state and active or ambiguous caches; revalidate each item and require explicit approval. Cover only identified regenerable items; offer no scheduled cleanup. |
| S-412 | Before/After Cleanup Verification | S-402, S-406, Q-016 | Record estimated item sizes and observed free-space deltas separately; recheck targets and protected state, and highlight concurrent changes and Trash/APFS limitations. Keep read-only baselines available independently of any executor. |

## Post-v1.0 Product Owner feedback (2026-12-11, D-133, proposed)

Product Owner feedback after the v1.0.0 release. **Recorded only: no implementation, milestone or phase is authorized.** The v1.1/v1.2/v1.3 groups are proposed release groupings, not approved milestones. Overlapping requests are merged into existing stories (marked *expanded*) instead of duplicated; new IDs are used only for scope that no existing story covers. Every item stays subject to the guardrails at the end of this section and, for any mutation, to the trusted approval surface (Q-016, S-1603).

### Simulator Intelligence (proposed group: v1.1)

M7-A (D-134, D-135, committed locally) implements S-106, S-107, S-108 (read-only presentation) and the app-side per-device storage of S-403/S-1604; S-109 pinning/protection and S-202/S-210 per-device resources remain open.

M7-B (D-138–D-141, pending PO acceptance) implements S-109 device pinning, S-402/S-406 for DerivedData (Trash) and unavailable simulators (`simctl delete`) behind a debug-only development gate, the S-412 before/after record, and a developer storage dashboard. Open: production enablement (independent Codex security review + PO acceptance), S-406 follow-up cache cleanup, S-407–S-411, S-202/S-210.

Integration note (2026-12-11, M7-B closure, D-142): M7-B delivers a first, non-interactive form of the D-136 item 6 distribution bar (measured groups only, runtimes reported separately, tiles open contextual category details). Interactive segments, device support and AI workspaces remain open under D-136 item 6; visual refinement remains with v1.4 (D-137). No D-136/D-137 entry is changed or superseded.

| ID | Capability | Merges / extends | Acceptance evidence |
|---|---|---|---|
| S-106 | Simulator list defaults to **Running**; filters All / Running / Shutdown / Managed / Unavailable; search; runtime filter | S-101, S-103 | Default view shows booted devices only; filters combine with search and runtime; "running" (boot state) and "available" (runtime availability) are separate columns and never merged into one status. |
| S-107 | Device details: full UDID (copyable), device type, runtime, state, availability, last used where reliable | S-101, S-1614 | Last-used shows its source (for example device metadata timestamp) or `unknown`; never estimated from unrelated file times without labelling. |
| S-403 / S-1604 *expanded* | Per-device disk usage in the app | S-403, S-1604 | Reuses the existing per-device attribution; shared runtimes never added per device; values carry scan age and coverage. |
| S-202 / S-210 *expanded* | Per-device resource measurements | S-202, S-210 | Shown only when attribution is `matched/partial` and verified; otherwise `unknown`, never 0. |
| S-108 | Participating agent and lease information per device | S-101 (ownership), S-601, S-901 | Shows lease holder, client kind and TTL from the daemon; unmanaged devices labelled; coordination claims limited to participating agents (D-130). |
| S-109 | Protected and pinned simulators | S-603, S-605 | Protected devices are excluded from cleanup, removal, pool shutdown and reset candidates; protection can only restrict, never enable, a mutation; pinning affects ordering/visibility only. Stored locally. |

### Storage Intelligence & Safe Cleanup (proposed group: v1.1)

| ID | Capability | Merges / extends | Acceptance evidence |
|---|---|---|---|
| S-1604 *expanded* | Developer-specific storage dashboard (simulators, runtimes, DerivedData, test results, developer caches) | S-401, S-403, S-404, S-1604 | Built from cached daemon snapshots (S-404); categories separate logical / allocated / private sizes; unreadable ≠ 0. |
| S-403 *expanded* | Per-device, runtime and DerivedData project analysis | S-403 | Existing CLI attribution exposed in the app; runtimes counted once. |
| S-406 follow-up *expanded* | Selective DerivedData cleanup and safe cache/log cleanup (also covers v1.2 AI cache/log cleanup) | S-402, S-406, S-703, Q-016 | DerivedData of an active build identity or leased workload is never a candidate; only identified regenerable items; per-item revalidation; explicit approval; Trash-first where possible. |
| S-413 | Unavailable simulator cleanup and explicitly approved simulator removal | S-109, S-601, Q-016 | Per exact UDID, unavailable devices listed first; never a booted, leased, protected or unmanaged-in-use device; approval per device; reported as irreversible. |
| S-414 | Runtime removal through supported Apple mechanisms only | S-101, S-403, Q-016 | Uses the supported `simctl runtime` / Xcode path, never direct file deletion; blocked while any device or build depends on the runtime; irreversible label; approval required. |
| S-415 | Test result and developer cache analysis (`.xcresult`, Xcode, CoreSimulator and package caches) | S-401, S-403 | Read-only, fixed allow-listed roots only; regenerable vs. protected classification with confidence. |
| S-402 *expanded* | Potential reclaimable space estimates | S-402 | Labelled as estimates; shared/cloned (APFS) storage never double-counted; Trash not reported as reclaimed. |
| S-412 | Before/after cleanup verification | — (existing) | Unchanged; PO feedback confirms scope. |
| S-406 *expanded* | Cleanup history and local audit records | S-406 (audit) | User-visible, local-only history of approved operations: item, estimate, observed delta, result, recoverable vs. irreversible. |

### AI Workspace Intelligence (proposed group: v1.2)

| ID | Capability | Merges / extends | Acceptance evidence |
|---|---|---|---|
| S-407 *expanded* | Claude Code, Cursor and Codex storage analysis | S-407 | Per-client categories; protected state (see guardrails) excluded from candidates by default. |
| S-408 | AI runtime artifact detection | — (existing) | Unchanged. |
| S-410 | Cursor snapshot analysis | — (existing) | Unchanged. |
| S-416 | Project-level storage attribution | S-403, S-407, S-415 | Attributes DerivedData, test results and AI workspace caches to a project identity with confirmed/probable/ambiguous/unknown; workspace paths never printed. |
| S-409 | Storage growth tracking | — (existing) | Unchanged; warnings added under S-409 in the Resource Advisor group. |

### Resource Advisor (proposed group: v1.3)

| ID | Capability | Merges / extends | Acceptance evidence |
|---|---|---|---|
| S-213 | Deterministic local resource recommendations | S-1617 | Pure, rule-based and unit-tested; each recommendation cites its observed evidence; advisory only, never triggers a mutation; no paid AI API. |
| S-212 | Memory pressure and swap activity | S-201 (done) | Unchanged. |
| S-211 | Process-level disk I/O where measurable | — (existing) | Unchanged; unknown where counters are inaccessible. |
| S-214 | Uptime-aware counters | S-201, S-212 | Since-boot counters shown with uptime; rates normalised per interval; reboot counter resets handled. |
| S-215 | Clean restart baseline comparison | S-201, S-212, S-409 | User-triggered read-only baseline after a restart; later snapshots compared against it with the baseline's age and conditions. |
| S-409 *expanded* | Storage growth warnings | S-409, S-1801 | Warnings only from sparse samples; no continuous scanning. |
| S-216 | Simulator reuse recommendations | S-603, S-106 | Suggests reusing an existing compatible device and points out duplicate devices per type/runtime; read-only, never creates or deletes. |
| S-411 | Spotlight Advisor | — (existing) | Unchanged. |
| S-1804 | WidgetKit | — (existing) | Placement resolved (D-134): stays a **v1.1 candidate, P1**, as in D-120; not a v1.1 release gate; not moved to v1.3 and not implemented in M7-A. Listed here only because the PO feedback names it. |

### Mandatory safety and efficiency guardrails (apply to all items above)

Most of these restate guarantees that already exist; they are listed so every future item is reviewed against them.

| Guardrail | Existing basis |
|---|---|
| No automatic or scheduled destructive cleanup; explicit user approval for every destructive operation | S-402, S-406, Q-016, S-1603 |
| No root privileges, no privileged helper | Hard safety rules |
| No modification of protected system files; no arbitrary filesystem deletion (fixed allow-listed roots, no user-provided roots) | Phase 03 storage rules |
| Never shut down, erase or delete an actively leased simulator; protect active builds and workspaces | S-601, S-602, S-703, S-109 |
| Revalidate each cleanup candidate immediately before execution; block the mutation when safety cannot be established (fail closed) | S-406 (`(dev, ino)`), D-126 |
| Distinguish recoverable operations (Trash) from irreversible deletion in plans, approvals and history | S-402, S-406 |
| Prevent double-counting of shared storage (runtimes, APFS clones) | S-403, S-409 |
| No continuous or expensive filesystem scans; cancellable scans with cached results; defer expensive analysis under constrained memory pressure | S-404, Phase 03 rules |
| Protect conversation history, credentials, settings, source code and active workspaces by default | S-407, S-410 |
| No paid AI API dependency; recommendations are local and deterministic | New (S-213) |
| Preserve the single authoritative coordination engine (one daemon; widgets and app only read shared snapshots) | S-501, S-1804 |

Onemsoft HQ integration (M6) stays deferred until HQ is ready (D-132).

## Competitive feature expansion (Product Owner, 2026-12-11, D-136)

The Product Owner approved SimCleaner-inspired functional capabilities for future implementation, **subject to technical feasibility and safety review**. https://simcleaner.com/ is a competitive reference only: no assets, visual identity, source code or exact layouts are copied, and no competitor screenshot is stored in this repository. **Recorded only:** no milestone, phase or implementation is authorized; M7-B is not changed; the implementation scope is evaluated after M7-B acceptance. Overlaps are merged into existing stories (*expanded*); new IDs only where no story covers the scope. All D-133 guardrails apply, plus the requirements at the end of this section.

### v1.1 candidates, ranked by user value, cost and safety

Rank 1 is the best value/cost/safety ratio. All items are read-only and work without booting a simulator.

| Rank | ID | Capability | Merges / extends | Value · Cost · Risk | Acceptance evidence |
|---|---|---|---|---|---|
| 1 | S-106 *expanded* | Filters **Recently used**, **Empty**, **With apps**; category counts | S-106, S-107, S-110 | High · Low · Low | Counts and filters come from the cached inventory; "Recently used" uses only the S-107 last-used source and its window is a product default; "Empty" and "With apps" need S-110 and show `unknown` when the inventory is missing. A filter never implies that a device is safe to delete. |
| 2 | S-107 *expanded* | Human-readable last-used time ("2 hours ago"), exact time on hover | S-107 | High · Low · Low | Relative and absolute form from the same recorded source; "never launched" only when the source proves it, otherwise `unknown`. |
| 3 | S-113 | Safe **Reveal in Finder** for a device, runtime or category folder | S-403, Phase 03 rules | High · Low · Low | Reveal only (`NSWorkspace` selection), never open or execute; only paths resolved under the fixed allow-listed roots with `O_NOFOLLOW_ANY` checks; a missing or out-of-root path is reported, not revealed. |
| 4 | S-112 | **Preview simulator and test clone identification** | S-101, S-109, S-403 | Medium-high · Low · Low | Devices from Xcode Previews and test-clone device sets are labelled by verified device-set origin (exact roots to be verified per Xcode version; label only, never inferred from the name). Origin never makes a device a cleanup candidate. Adding device-set roots to the allow-list needs a decision-log entry. |
| 5 | S-110 | **Installed application inventory** per simulator: app name, bundle identifier, version, icon | S-101, S-107 | High · Medium · Low | Read from the device's on-disk bundle metadata (`Info.plist`, container metadata) without booting; system apps separated from user apps; icons extracted from bundle files only when available locally (otherwise a generic symbol, never a downloaded icon); inventory and icons cached per device and invalidated by device data modification time; bounded per-device work, no continuous scan. |
| 6 | S-1604 *expanded* | **Interactive developer storage distribution bar** (simulators, runtimes, DerivedData, device support, test results, caches, AI workspaces when available) | S-1604, S-402, S-404 | High · Medium · Low | Built only from cached snapshots (S-404, D-135); categories without a complete measurement are shown as `unknown`, not as a zero-width segment; shared runtimes and APFS clones counted once; selecting a segment filters the related list; free space is the volume's reported value. |
| 7 | S-415 *expanded* | **Xcode cache intelligence**: DerivedData per project, module caches, device support, previews, `.xcresult`, archives | S-403, S-415, S-416 | High · Medium · Medium | Read-only, fixed roots; each category labelled regenerable / protected / unknown with confidence; Archives and device support of a connected device are protected by default; DerivedData of an active build identity or lease is never suggested. |
| 8 | S-417 | **Smart Cleanup recommendations** (advisory) | S-213, S-216, S-402, S-406 follow-up | High · Medium · Medium | Deterministic, rule-based, unit-tested; each item cites its evidence, estimate and confidence; never suggests a booted, leased, protected or in-use device; age or emptiness alone is never a reason; execution only through the S-406/S-413 approval path (Q-016). |
| 9 | S-111 | **Per-application storage attribution** where reliably measurable | S-110, S-403 | Medium · Medium-high · Low | Bundle and data container sizes only from complete bounded scans; app groups and shared containers reported separately; partial or unreadable values stay `unknown`; never summed into device totals twice. |
| 10 | S-114 | **Supported Xcode Device Hub integration** | S-101 | Medium · Unknown · Medium | Open (feasibility): only through a documented, supported Apple mechanism (Device Hub, Xcode 27); opening it is user-initiated and must not boot a device implicitly; not shipped while the mechanism is beta-only or undocumented. Revisit per Xcode release. |

### v1.2 candidates

| ID | Capability | Merges / extends | Acceptance evidence |
|---|---|---|---|
| S-418 | **Explicitly approved removal of an individual simulator application** | S-110, S-413, S-1603, Q-016 | Approval per app and device through the trusted approval surface; irreversible label; never on a leased, protected or in-use device. If the supported mechanism needs a booted device, the boot is part of the same explicit approval, is never automatic, uses the lease path, and Loadvian shuts down only a device it booted. Not part of any design milestone. |
| S-407 *expanded* | AI workspace storage intelligence | S-407, S-408, S-410, S-416 | Unchanged scope from D-133; confirmed by this request. |
| S-406 follow-up / S-415 *expanded* | Developer cache and artifact management | S-406, S-412, S-415, S-416 | Regenerable items only, per-item revalidation and approval, Trash-first, before/after verification (S-412). |
| S-409 | Storage growth tracking | — (existing) | Unchanged; sparse samples only. |

### Future premium polish items from this request

Contextual right-side inspector, native three-column layouts where appropriate, device-specific iconography, compact application inventory presentation, interactive storage visualization and an original premium Loadvian visual identity are merged into the v1.4 milestone candidate below (S-2002, S-2003, S-2004, S-1604 *expanded*).

### Requirements for the items in this section

- Do not copy competitor assets, identity, source code or exact interface designs.
- Reuse the existing architecture (`SimulatorKit`, storage planner, daemon snapshots, `KnownCommand` + `CommandRunner`).
- Never boot a simulator for inventory discovery; never boot automatically for any purpose.
- Unknown measurements remain `unknown`; never 0, never estimated without a label.
- Empty, old or unused simulators are never assumed safe to delete.
- No continuous recursive scanning; bounded, cancellable, cached per device; icons and inventory cached efficiently with explicit invalidation.
- Preserve every active build, lease and data protection guarantee.
- No mandatory paid or third-party dependencies; minimal resource overhead.

## v1.4 Premium UI/UX & Product Polish (milestone candidate, Product Owner, 2026-12-11, D-137)

**Post-v1.3 milestone candidate, P0 for the final product experience.** Not scheduled and not authorized; it needs a separate Product Owner decision. Visual quality, native interaction design and everyday usability are treated as equal to technical capability: Loadvian should read as a premium, professionally designed native macOS developer application, not a generic engineering dashboard. https://simcleaner.com/ is evaluated as a competitive design reference (three-column layout, sidebar navigation, contextual inspector, device icons, app inventory, compact tables, storage bar, contextual actions, relative timestamps, category counts, cleanup presentation); the Loadvian experience is original.

**This milestone is a holistic, app-wide refinement. It is not a reason to postpone usability defects:** every current milestone (M7-B onwards) still owns the UI quality of what it ships.

| ID | Item | Merges / extends | P |
|---|---|---|---|
| S-2001 | Unified application-wide design system: typography and visual hierarchy, spacing and alignment, consistent status and risk indicators, Light and Dark appearance | `DS` tokens (D-119), S-1616 | P0 |
| S-2002 | Navigation and information architecture: native sidebar with category counts, three-column layouts where appropriate, adaptive window layouts | S-106, S-1614 | P0 |
| S-2003 | Contextual inspector panels (right side) with contextual actions; destructive actions only through the trusted approval surface | S-107, S-1603, S-1614 | P0 |
| S-1612 *expanded* | Premium Overview dashboard | S-1612, D-119 | P0 |
| S-2006 | Helpful empty states; loading, scanning and progress states (cancellable, with scan age and coverage) | S-404, D-135 | P0 |
| S-1607 *expanded* | Keyboard navigation and accessibility (VoiceOver, full keyboard access, Reduce Motion, contrast) | S-1607 | P0 |
| S-1615 *expanded* | English and Turkish localization quality | S-1615, D-045 | P0 |
| S-2004 | Device-specific iconography (SF Symbols or original Loadvian artwork) and compact application inventory presentation | S-110, D-118 | P1 |
| S-1604 *expanded* | Interactive storage visualization (visual refinement of the v1.1 distribution bar) | S-1604, S-1613 | P1 |
| S-2005 | Progressive disclosure of technical information; human-readable timestamps everywhere | S-107, S-1614, S-1617 | P1 |
| S-1803 *expanded* | Improved menu bar experience | S-1803, D-119 | P1 |
| S-2008 | Onboarding and contextual guidance (local only, no account, no network) | — | P1 |
| S-2009 | Professional product screenshots from demo or synthetic data only (no host data); public website/README asset changes need approval | D-118, D-130 | P1 |
| S-2221 | **Contextual help and feature discoverability (PO evaluation, D-214; evaluate for v1.4):** contextual information buttons; clear explanations of technical metrics; user-friendly EN/TR terminology; explanations of measurement limitations; first-use guidance; feature-specific empty states; clear explanations of unavailable functionality; consistent destructive-action confirmation dialogs; privacy-safe history reset audit improvements. Backlog only, not implemented | S-2006, S-2008, S-2220 | P1 |
| S-2007 | Accessible, efficient animations: short, purposeful, respect Reduce Motion, no continuous or idle animation | — | P2 |
| S-1804 *note* | Widget visual consistency, only if WidgetKit is implemented (stays a v1.1 P1 candidate, D-120, D-134) | S-1804 | P2 |

Engineering constraints: native Swift and SwiftUI; Midnight Teal brand identity preserved (D-116, D-118); every safety and authorization guarantee preserved; no unnecessary animation overhead; no continuous filesystem scans; no mandatory third-party UI dependencies; no external AI API; no telemetry; minimal resource consumption; one authoritative coordination engine. **Not part of this milestone:** destructive application removal (S-418) and any automatic simulator startup.

## Deferred debt (Phase 04-A, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1401 | Implement retention/pruning for ended sessions, leases and queue rows following the strategy in state-store §7 (deferred to M5 by the PO, D-076) | F-12, Q-032 | M5 |
| S-1402 | Comprehensive benchmarks, stress tests and protocol fuzzing of `srmd` (concurrency, restart, WAL growth under load) | 04-A brief, M5 scope | M5 |
| S-1403 | Release-mode overhead measurement of `srmd` at normal memory pressure (Phase 04 figures 4.26 MB / 0.19 % are short-window observations; 04-A did not measure because the host stayed at WARN) | 04-A §13 | M5 |
| S-1404 | Connection-bound sessions for MCP clients (PO preference, D-076); decide for the app (Q-030) | F-07 | M4 |
| S-1405 | Verify UDID → workload attribution on a booted device (S-01) before enabling a production workload probe | F-10, S-210 | M2/M3 |

## Deferred debt (Phase 05, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1501 | Persist terminal workload history (audit only; never restores authority after restart, D-051/D-080) | D-080 | M5 |
| S-1502 | Priority classes and bounded aging for the FIFO queue (`resource-policy.md` §7); Phase 05 is strict FIFO by brief | Phase 05 brief §7 | M4 |
| S-1503 | `xcodebuild` execution adapter: typed options, managed DerivedData identity (§10.1), leased `-destination`, capped test parallelism; needs Q-037 approval | D-081 | M4 (not in M3 scope, D-085) |
| S-1504 | Wire SimSlim availability into `optimization_opportunity` notes (engine input exists; the daemon does not probe providers; the app shows SimSlim status separately) | Phase 05 brief §11 | M4 |
| S-1505 | Count observed unmanaged builds/XCTest clones as fixed load in `CoordinatorLoad` (today only kernel pressure reflects them) | resource-policy §9 | M4 |
| S-1506 | Calibrate policy defaults (warm-up 30 s, hold 120 s, cooldown 45 s, swap 3.2/16 MB/s, disk floor 10 GiB, CPU 95 %) with benchmarks B5/B6 | D-082 | M5 |
| S-1507 | Optional per-workload heartbeat; today liveness = session liveness plus admission-start (60 s) and run (4 h) deadlines | build-coordinator §3 | M4 |

## Deferred debt (Phase 06, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1601 | App icon, About credits and final product name (Q-001; name: Loadvian, D-111) | Phase 06 | M5 |
| S-1602 | Xcode project or `xcodebuild` archive path, Developer ID signing and notarized DMG (today: SwiftPM + `scripts/build-app.sh`, ad-hoc signature, local use only) | D-089 | M5 |
| S-1603 | Trusted approval surface in the app (Q-016/Q-036) before any production mutation, cleanup or `request_user_approval` resolution | D-083, D-087 | M4/M5 |
| S-1604 | Detailed storage scan from the app (today only the lightweight summary; detailed scans stay CLI-only at normal pressure) | D-086 | M4 |
| S-1605 | `srmd` itself should create (or clearly report) the missing private product folder above `authority` on a fresh host; the app launcher does this today (D-087) and `srmd run` alone fails with `state_directory_rejected: create_failed` | Phase 06 verification | M4 |
| S-1606 | Persist chart history across launches (today 300 points in memory by design) and optional export | D-086 | M5 |
| S-1607 | Accessibility pass (VoiceOver labels on all charts and pills, keyboard navigation of tables) and UI tests | Phase 06 | M5 |
| S-1608 | App process footprint (~80 MB observed, short window, WARN pressure) and idle CPU measurement under benchmark conditions | §12 | M5 |
| S-1609 | Chart x-axis: the last tick label can be clipped at narrow widths | Phase 06 verification | M5 — addressed in M5-B (aligned axis labels, D-119), pending acceptance |

## M3 visual polish (D-090, non-blocking, M5)

Final product polish; keep the existing native SwiftUI design system.

| ID | Item | Milestone |
|---|---|---|
| S-1610 | Permanent brand identity (with Q-001) — **name selected: Loadvian (D-111)**; spec `brand-identity.md`, rename `rename-plan.md`, checklist `release-identity-checklist.md` | M5 |
| S-1611 | Application icon (supersedes the icon part of S-1601) | M5 |
| S-1612 | More distinctive Overview design | M5 |
| S-1613 | Improved chart axes and time formatting (includes S-1609) | M5 |
| S-1614 | Better table detail presentation | M5 |
| S-1615 | English and Turkish terminology refinement | M5 |
| S-1616 | Clearer policy and coordination status presentation | M5 |
| S-1617 | Actionable resource insights | M5 |

## Deferred debt (Phase 07 / M4-A, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1701 | Verify `srm mcp` with Codex and Cursor (Claude Code verified, D-093); confirm Cursor's current configuration format from official docs | Phase 07 verification | M4-B |
| S-1702 | Production activation of MCP coordination tools (default namespace) together with real workload/simulator activation (Q-034, Q-035, Q-037) | D-091 | M4-B |
| S-1703 | Optional MCP `outputSchema` per tool and `notifications/cancelled` handling for long calls (today requests are served sequentially; the longest read is ~1 s) | D-091 | M5 |
| S-1704 | ~~Native-app integration panel (supported clients, MCP sessions)~~ **Done in M4-C** (Integrations page, D-108) | M4-A brief §11 | M4-C |
| S-1705 | Localized (EN/TR) human-readable CLI output (D-045) | Phase 07 roadmap | M5 |
| S-1706 | Bounded MCP stdin read loop shares a cooperative thread; move to a dedicated thread if more concurrency is ever needed | D-091 | M5 |

## Deferred debt and candidates (Phase 08 / M4-C, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1801 | Real-world confirmation of notification delivery and click-through navigation for every category on the bundled app (engine verified with synthetic observations; delivery depends on the user's macOS permission) | Phase 08 verification | M5 |
| S-1802 | Signed app identity for notifications and the status item (Developer ID; ad-hoc builds may be auto-denied or reset by macOS) | D-107 | M5 (with S-1602) |
| S-1803 | Optional launch at login (`SMAppService`, explicit opt-in) and menu bar icon refinement with the brand identity (S-1610, S-1611) | M4-C brief §7 | M5 |
| S-1804 | **Native macOS widgets (WidgetKit):** System Health, CPU & Memory, Swap & Memory Pressure, Storage Intelligence, AI Workloads & Queue, Simulator Status; Small/Medium/Large where appropriate. Reuse shared resource snapshots (no duplicate collectors, no additional coordination authority); respect WidgetKit refresh limits and show stale data clearly; English and Turkish; low overhead; future brand identity. Evaluated in M5-B: **deferred to v1.1** (D-120: needs an app-extension target, signing with an App Group and a shared snapshot writer) | Product Owner, 2026-12-10 | v1.1 |

## Deferred debt and candidates (M5-C, D-074)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-1901 | Lower the background service's idle CPU (about 0.8 to 0.9 % of one core at WARN pressure, from periodic host sampling) by adaptive sampling when no client is connected | `docs/benchmarks/m5-c-overhead.md` | v1.x |
| S-1902 | Energy, wake-up and per-file I/O measurements (need `powermetrics`/`fs_usage` with root) and repeated runs under normal pressure | M5-C §5 | v1.x |
| S-1903 | Real-client validation of Codex (CLI not installed on the reference Mac) and an end-to-end Cursor tool call (Cursor 3.33.38 discovered the isolated project server; tool listing and calls were not confirmed) | M5-C §7 | before public claims |
| S-1904 | Notarize and staple the app itself before building the DMG, so an app copied out of the DMG needs no online check on first launch | M5-C review | v1.0.x |
| S-1905 | Legacy probe: cache the result for about 1 s instead of probing 2–3 times per request under the authority lock; repeated shared locks could make a simultaneously starting legacy `srmd` refuse to start | M5-C review | v1.x |
| S-1906 | **Done in M5-C (D-126).** Report a detected legacy authority in `production status` / `get_production_status` (today status shows activated while mutations are refused with `legacy_authority_running`) | M5-C review | v1.x |
| S-1907 | **Done in M5-C (D-126).** Queued workloads are admitted on tick without the activation/legacy check (no execution happens: `workloadStart` is gated; only capacity is reserved needlessly); pre-existing | M5-C review | v1.x |

## M7-C status (2026-12-11, D-143…D-148)

| Item | Status after M7-C | Remaining / deferred |
|---|---|---|
| S-110 Installed application inventory | Implemented (read-only, no boot; name, bundle id, version, icon, user vs system) | Icons stored only in `Assets.car` (no loose PNG) show the native generic app icon; decoding asset catalogs is out of scope (no private framework). Layout verified on iOS 26.5 only; verifying other runtimes/platforms is deferred (D-148) |
| S-111 Per-application storage | Implemented (bundle and data containers from complete scans; shared groups once, unattributed) | Attributing app groups to apps (needs entitlements from the code signature) deferred |
| S-112 Preview / test clone identification | Partial: census of the Previews and XCTestDevices sets; name heuristic for clones in the standard set (labelled heuristic, D-145) | Listing those device sets as rows with their own measurement/management semantics |
| S-113 Reveal in Finder | Implemented for the device data directory | Runtime and storage-category folders |
| S-114 Device Hub integration | Unchanged: candidate; no supported interface established | Revisit per Xcode release |
| New: app inventory in CLI/MCP | Candidate (`loadvian simulators apps <udid>`) | Not started |
| New: real-world app size measurement | Deferred at closure: memory pressure stayed WARN | One bounded read-only measurement on an iOS 26.5 device at normal pressure |

## Technical debt before any cleanup execution activation (M7-D, D-160)

**All three fixed in M10 (2026-12-23), accepted as a development version (D-258).**

From the final Codex verification of M7-B.2 (`docs/reviews/m7-b2-codex-verification.md`). Production cleanup execution stays disabled; TD-M7B-01 and TD-M7B-02 are **mandatory** before DerivedData-to-Trash (or any execution) can be considered again. No M7-B.3 is opened.

| ID | Item | Severity | Required fix (minimum) |
|---|---|---|---|
| TD-M7B-01 | **Same-owner premature reconciliation after a daemon restart.** A restarted daemon loads `executing` rows as `uncertain`; `cleanup.reconcile` checks liveness only for a *different* caller, so the original owner can release the hold of an operation that may still be running. The Storage page acknowledgement (`acknowledgeCleanupOperation`) does not check `cleanupExecuting`. The restart test covers only a different owner. | H1 High | Refuse reconciliation while the previous generation's owner is alive or unknown; take the owner's safe close through `finish`; apply the same operation boundary to the manual acknowledgement; add a same-owner restart test. |
| TD-M7B-02 | **Retryable persistence failure can discard a completion report.** `finish` keeps the hold and returns `persistenceFailure`, which the IPC adapter classifies as `.refused`; executor and reconciler keep only unanswered reports, so a transient SQLite write failure after the file operation can drop the report while the row stays `executing`. | H1 Medium | Keep retryable persistence failures as pending reports; drop only on a definitive result or a non-retryable protocol refusal. |
| TD-M7B-03 | **Metadata write errors are not shown.** Cleanup history write failures and the scan-cache write result are not surfaced to the user. | Low (non-blocking) | Show a non-alarming notice when history or cache could not be saved. |

## M7-D candidates and observations (D-163, D-166)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| S-2101 | Client-side protocol negotiation down to the daemon's maximum (retry a request refused with `unsupported_protocol_version` once at `max` when the method allows it), so the newer CLI and MCP server can read an older running service (the app already negotiates) | M7-D mixed-version check | v1.x candidate |
| S-2102 | Show a clear "the running Loadvian service is older than this app; restart it to use v1.1 features" hint in the app when it negotiated down | M7-D mixed-version check | v1.x candidate |
| S-2103 | Responsive layout at narrow window widths: at 920 pt the Installed Applications heading and the "Measure App Storage" button are clipped (observed on the installed v1.1.0, M7-D smoke) | M7-D physical smoke | v1.4 |
| S-2104 | Version- and date-aware agent integration status: show which Loadvian version and date each client (Claude Code, Codex, Cursor) was verified against, instead of a version-less "Verified" (today Claude Code's badge reflects a v1.0.0 check with a temporary configuration) | M7-D physical smoke | v1.x candidate |
| S-2105 | Persistent Claude Code MCP registration of `loadvian mcp` on the reference Mac (none exists today); a separate, explicitly authorized task, never done implicitly | M7-D physical smoke | separate PO-authorized task |
| S-2106 | Activity-aware swap evaluation: distinguish occupied swap from active swap-in/out and real resource contention, so high but idle swap occupancy does not alone mark the host constrained (observed: storage scan deferred with ~7.4/8 GB swap occupied at normal memory pressure). Investigation only; no policy change before a decision | M7-D physical smoke | v1.3 |
| V-2107 | **Passed (M8-F.2C, D-211):** on the installed v1.2.0 at normal memory pressure, a full storage scan measured all categories and Cleanup Planning showed real data (0 likely eligible, 86 review required, 1 insufficient evidence, 6 blocked by active work, 26 protected); planning only, nothing selectable or executed, no file moved. | M7-D physical smoke | passed |

## M8-A findings (D-167–D-170)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| TD-M8A-01 | Normalize nested/overlapping storage roots before traversal; inode de-duplication alone double-counts symlinks and is bounded. **Resolved for AI inventory in M8-B** (identity-based nested-root exclusion, duplicate roots, shared hard-link ledger; D-173). The developer `storage scan` roots are disjoint `~/Library` roots and were not changed. | M8-A fixture | Done (M8-B, AI inventory) |
| TD-M8A-02 | Never store or display AI tool process titles (Cursor extension-host titles contain workspace names); executable names only. **Partially addressed in M8-B:** AI inventory reads no process information at all, and `HostIntelKit` process observation uses executable paths/`pbi_comm` only. Still open: the daemon's simulator process observation reads `KERN_PROCARGS2` arguments in memory for UDID matching; it must be reviewed so arguments of non-simulator processes are never retained, logged or exported. | M8-A host observation, M8-B review | M8-E or a security pass |
| S-2201 | AI provider inventory (read-only, metadata-only, all protected) on top of `StorageKit`. **Implemented in M8-B** (`loadvian storage ai`), pending PO acceptance. | D-167, D-171 | M8-B |
| TD-M8B-01 | ~~Cross-process scan admission~~ **Resolved in M8-E (D-190):** per-user `flock` admission shared by the CLI, MCP-invoked CLI and the app; explicit busy refusal, kernel-released on owner exit, fail-closed, no IPC change. Evidence: `ScanAdmissionTests` (real second process). | D-175, D-190 | Closed 2026-12-11 |
| TD-M8B-02 | Standalone Codex CLI version is reported as unknown because discovered binaries are never executed; a safe manifest-based source is needed if a standalone install appears. | M8-B | M8-C or later |
| S-2202 | Explicit Loadvian project registry for verified attribution. **Registry implemented in M8-C (D-180)**; attribution stays probable at most (Q-055 open). | Q-055 | M8-C |

## M8-C findings and carried requirements (D-176–D-181)

| ID | Item | Origin | Milestone |
|---|---|---|---|
| V-2201 | **Passed (M8-F.2C, D-211):** one app-initiated complete inventory on the reference Mac at normal pressure: Cursor IDE 3.34.8 (6 known roots, 40.81 GB allocated, 124,803 files, complete), Codex CLI 0.177.0-alpha.2.1 and Codex Desktop 26.1209.21633 (shared `~/.codex`, 3.14 GB, 26,642 files, complete). Evidence screenshots in git-ignored `private/m8-f2c/`. | D-176, D-211 | passed |
| TD-M8C-01 | History persistence for the production store. **M8-F.1 (D-200):** the v5→v6 upgrade contract is verified on isolated v1.1.0 fixtures and the rollback is documented. **M8-F.2A (D-204–D-207): writes resolved in code** — the service owns history and the registry over protocol 6; app and CLI use it; verified only against isolated test-namespace services. Remaining: RB-F1-01 (the PO authorizes `defaultNamespaceUpgradeAuthorized = true` in M8-F.2), then a real production check. | D-177, D-200, D-204 | M8-F.2 (upgrade gate + real check) |
| TD-M8C-02 | History payloads are decoded per family with a bounded row count (≤ 300). Undecodable rows, and since M8-F.1 rows with another `payloadVersion`, are skipped and reported, never reinterpreted (D-200). A payload migration path is needed when `payloadVersion` changes. | D-178, D-200 | Later |
| TD-M8C-03 | Roots pending coverage (`~/.local/state/claude`, `~/.cache/claude`, `~/Library/Caches/claude-hostloop-plugins`): verify with a future provider version before adding them to the catalog (new catalog revision). | D-181 | M8-D or later |
| TD-M8C-04 | Inactivity is evaluated against provider-data modification only (newest file or directory change in attributed containers); a narrowly scoped, approved activity signal is needed before any review workflow relies on it. M8-D still uses modification age only and reports `active_use_unverified`. | D-180 | M8-E or later |

## M8-D findings and carried requirements (D-182–D-188)

| ID | Item | Source | Target |
|---|---|---|---|
| TD-M8D-01 | Active use of provider scopes is not observable with permitted evidence (no process or command-line inspection). Every real rule reports `active_use_unverified`; a narrowly scoped, approved signal (for example provider-documented lock files) is needed before any real candidate. | D-185 | M8-E or later |
| TD-M8D-02 | Real candidate rules need exact validated writer versions for every writer of a shared root (Claude Code CLI and the builds bundled with Claude Desktop write `~/.claude`). Re-validate with each provider release; unknown versions keep rules disabled. | D-185 | Per provider release |
| TD-M8D-03 | Desktop embedded runtime builds are listed by name only; per-build size needs a bounded traversal of those directories (currently in the desktop category totals). | D-188 | Later |
| TD-M8D-04 | Cursor (Q-053) and Codex (Q-054) have no cleanup rules: no official documentation of regenerable or disposable categories for the installed versions. | D-185 | When evidence exists |
| V-2202 | Optional bounded real-host review (2026-12-11, normal pressure): complete scan of the three families at 90 days, 0 verified candidates, estimate `unsupported`. One observation; it does not replace V-2201 (M8-F). | D-185 | Recorded |
| TD-M8E-01 | MCP read tools for AI Workspace (providers, review summary) are not part of M8-E (no MCP change in v1.2 so far). Needs a separate decision; any tool must reuse `AIWorkspaceService`, keep `executable: false` and respect scan admission. | D-192, D-270 | **Done (M12, D-270)** |
| TD-M8E-02 | The AI Workspace view in the app shows at most 200 review rows (filters narrow the list). A paged list is needed if real catalogs grow beyond the 512-observation bound. | D-191 | Later |
| V-2301 | **Passed (M8-F.2C, D-211):** same single app-initiated scan (D-203): all three families, 5 variants, 187,320 entries in 8 s, status complete, 64.41 GB allocated, 1.48 GB unknown, all protected, age distribution shown. | D-191, D-211 | passed |
| RB-F1-01 | **Release blocker v1.2.0 — resolved in the candidate (D-209):** `defaultNamespaceUpgradeAuthorized = true`, verified on the isolated v1.0.0/v1.1.0 fixtures. The real production upgrade stays an M8-F.2C step. | D-200, D-209 | M8-F.2C (physical) |
| RB-F1-02 | **Release blocker v1.2.0 — resolved (D-204, D-208):** service-based EN/TR history texts; the obsolete "store is not upgraded" text is removed; final wording in M8-F.2B (compatible running service, explicit save, baseline, structural validation). | D-200, D-204, D-208 | Done (PO wording check with the RC) |
| TD-M8F2A-01 | Client-reported history: the service validates form, catalog and limits but cannot verify measurements (provenance `client_reported_validated`). A same-user process driving Loadvian's own app/CLI could save plausible fabricated aggregates. Accepted under the same-user model; history authorizes nothing. | D-206 | Later (if a daemon-side measurement is ever justified) |
| TD-M8F2A-02 | A v1.2 CLI is refused by a v1.1 service (`unsupported_protocol_version`) because the CLI sends protocol 6 for every call; the app negotiates down. Documented; upgrade the bundle as a unit. Per-call negotiation in the CLI is optional later. | D-205 | Later |
| V-2401 | **Passed for the production scope (M8-F.2C, D-211):** explicit Save stored 3 family snapshots through the installed service, list and versions verified, provenance text shown, baseline and "insufficient history" shown, persisted across an app and service restart. Service-not-running and incompatible-service states were covered by tests only. Comparable growth moves to V-2402. | D-204, D-211 | passed (production scope) |
| V-2402 | Comparable growth on real data: needs a second complete, comparable inventory saved at a later date (never fabricated). | D-211 | after a natural second observation |
| TD-M8F2C-01 | The static compatibility registry still says the Cursor/Codex real-host file inventory is missing although V-2201 passed. Change needs a separately approved candidate update; the signed artifact was not modified. | D-211 | **resolved:** registry updated with the production evidence (D-212) |
| TD-M8F2C-02 | Cleanup-review intro text says "Loadvian 1.1 only plans"; should not name a version. | D-211 | **resolved:** wording made version-independent (D-212) |
| TD-M8F2C-03 | AI Workspace Projects list does not refresh after a CLI registration until history is reloaded (toolbar refresh does not reload it). | D-211 | **resolved:** Projects reloads the registry on open (D-212) |
| TD-M8F2C-04 | `storage ai history --json` does not print the service provenance (`client_reported_validated`); the app shows it as text. | D-211 | **resolved:** `measurementOrigin` added to history/growth/age JSON (D-212) |
| RB-F1-03 | **Release check v1.2.0 — passed on a release build of the M8-F.2B working tree (D-208):** 0 `DerivedDataStager` symbols in the app, CLI and `loadviand`; no cleanup executor execution symbols; `AIHistoryFeatureGate.compiledIn` is `#if DEBUG` (release ignores `LOADVIAN_DEV_AI_HISTORY`); `LOADVIAN_CLEANUP_EXECUTION` defined only for debug; repository rule catalog has no synthetic rules; Info.plist 1.2.0/1.2.0, minimum macOS 26.0, arm64; `loadviand 1.2.0 protocol 6`. Repeated on the signed candidate from `c3dbe8c`: passed. | D-201, D-208 | Done |
| TD-M8F1-01 | Scan admission is per user and not honoured by v1.0/v1.1 binaries. If a cross-version or system-wide guarantee is ever needed, it requires daemon-mediated admission (IPC v6). | D-198 | Later |

## M8-F.2D Product Owner evaluation findings (D-214)

Backlog only; nothing is implemented during the PO evaluation period. The PO may prioritize specific usability fixes before public release after the evaluation.

| ID | Item | Source | P |
|---|---|---|---|
| S-2220 | **History reset UX:** rename ambiguous reset actions; explain exactly which records are removed (Loadvian's saved AI storage measurement snapshots only); show the number of affected snapshots; state that provider files, AI conversations, project files and application data are not deleted; state that deleted measurement history cannot be restored; use explicit confirmation wording (EN/TR) | PO manual reset, D-213/D-214 | **Done (M12, D-272)** |
| S-2221 | Contextual help and feature discoverability (v1.4 evaluation; see the v1.4 section) | D-214 | P1 |

## Future AI cleanup capabilities (PO request; M8-D status in the last column, D-183–D-188)

Recorded from the Product Owner's request; they belong to M8-D and later safety acceptance. Old age alone is never cleanup authorization; conversation history, credentials, settings, source code and recovery/checkpoint data stay protected.

| ID | Item | Origin | Milestone | M8-D status |
|---|---|---|---|---|
| S-2210 | Detection of old and potentially unused AI artifacts (review only, never automatic). | PO, M8-C brief | M8-D | Implemented as review findings (M8-D) |
| S-2211 | Configurable retention age filters for review views. | PO | M8-D | Implemented: exact `--older-than` (M8-D) |
| S-2212 | Orphaned artifact detection (provider data without a provider installation). | PO | M8-D | Implemented as review-only provider presence (M8-D) |
| S-2213 | Old runtime version detection (bundled CLI/runtime builds no longer in use). | PO | M8-D | Implemented for Claude CLI and Desktop builds, review-only (M8-D); Cursor/Codex runtimes deferred |
| S-2214 | Leftovers of uninstalled AI applications. | PO | M8-D | Implemented as review-only presence findings (M8-D) |
| S-2215 | Potentially inactive workspace review (from M8-C observations; descriptive, never deletion). | PO, D-180 | M8-D | Implemented as review-only workspace findings (M8-D) |
| S-2216 | Safe cleanup preview for P4–P6 with per-version evidence. | PO, D-169 | M8-D | Implemented as non-executable preview; zero real candidates (D-185) |
| S-2217 | User-authorized cleanup through the trusted approval surface (execution gated as in M7-B). **AI provider data:** a future, separately authorized execution capability. It is not part of v1.2, has zero real candidates and must not be advertised (M8-F.1). Prerequisites are in `ai-workspace-intelligence.md` §15.10. | PO | after v1.2, separate authorization | Deferred (execution not authorized; TD-M7B-01/02/03) |
| S-2218 | Before/after cleanup verification (verified reclaimed space, not allocated-byte deltas). | PO | M8-D+ | Model implemented, synthetic only (D-187); real verification deferred |
| S-2219 | Provider-version-specific cleanup safety rules (unknown versions stay protected). | PO, D-170 | M8-D | Implemented: native rule catalog, unknown versions disable rules (D-185) |

## M9 open items (D-215–D-219)

| ID | Item | P |
|---|---|---|
| V-2501 | **Real simulator:** optimize, read back, before/after memory, restore, interruption and recovery. **Done on a disposable iOS 26.5 iPhone (2026-12-23)**, `docs/simslim-integration.md` §11.2 | Done |
| V-2502 | Mac restart while a simulator is optimized (expected: `reverted`, nothing to do) | P2 |
| V-2503 | Rollback of rc2 with an open optimization hold: **done on an isolated store (M9-R1)**, the fence is refused by the real rc2 binary. Open: the same through the installed app | P2 |
| V-2504 | Probe of session optimization. **Passed on iOS 26.5 (2026-12-23)**, `docs/simslim-integration.md` §11.1 | Done |
| V-2508 | Physical check of the app's optimization screens (D-240). **Passed on a disposable iOS 26.5 iPhone (2026-12-23)**, `docs/simslim-integration.md` §11.4 | Done |
| V-2505 | Session optimization on iOS 27.x and on an iPad (Q-058). Part of the M14 release acceptance (PO, 2026-12-23); each passed combination becomes a row of `OptimizationCompatibility` | P0, M14 |
| V-2506 | One start of the simulator on a real device. **Passed on iOS 26.5 (2026-12-23)**, `docs/simslim-integration.md` §11.3 | Done |
| V-2507 | Binding of a stop command to one start with `simctl spawn -w`. **Implemented and passed on a disposable iOS 26.5 iPhone (2026-12-23, D-284)**, `docs/simslim-integration.md` §11.5 | Done |
| TD-M9-01 | Optimization depended on one exact SimSlim build. The reviewed service list is built in now (D-299) | **Done**, M17 (2026-12-24) |
| TD-M9-02 | The hold cannot stop work started outside Loadvian after `begin` | P2 |
| S-2222 | Recommend optimization from the Overview when memory is short (Recommend step of the product model) | P1, not started |
| S-2223 | Session optimization for normal simulators (D-231): **implemented**, pending Codex verification and PO acceptance | Done |
| S-2224 | Offer to optimize again after a simulator was restarted; the optimization ends with every restart | P1, not started |
| S-2225 | **A simulator shown in the Claude desktop app's panel is refused** (`host_process`, its permanent `simctl spawn … notifyutil` watcher). Name the blocking tool in the message first; whether a purely listening command may be ignored is a safety decision for the PO | P1, PO decision |

## M10 open items (D-241–D-247)

| ID | Item | P |
|---|---|---|
| V-2601 | First cleanup of a real project folder with the PO. **Passed 2026-12-24** (`storage-cleanup.md` §10.16). The decision on the cleanup gate stays with the PO | Done |
| V-2602 | The app's cleanup screens (selection, confirmation, result, unfinished deletion) by hand in a test home; M10 checked their code by build and unit tests only | P0, M14 |
| V-2603 | Repeat the lock and rebuild check (§10.7) for every new Xcode build and add it to `BuildToolchain.verified`; without it cleaning stops after an Xcode update | P1, each Xcode |
| TD-M10-01 | Fixed in M10-R2 (D-255), verified by Codex: the approved list is stored and limits `finish` | Closed |
| TD-M10-02 | Safe retention of cleanup records and lists (D-257): which ones no recovery, continuation or service hold can need any more, proven under concurrent processes, with a user-visible way to free the budget. Until then nothing is removed | P1, before M14 |
| S-2601 | More categories, each with its own proof of regeneration and inactivity (index, module caches, preview devices, AI tool caches) | P2 |
| S-2602 | Actionable recommendations from the plan on the Overview | Done in M11 (D-259) |

## M11 open items (D-259–D-263)

| ID | Item | P |
|---|---|---|
| V-2701 | The Recommendations page and its buttons by hand in the running app, with and without the service. **Passed 2026-12-24, TR** (development build of `bc412e6`, isolated service): two suggestions, both buttons open the right page, details open, the page stays usable after the service stops and the badge says so. EN by hand not repeated; EN texts are checked by the localization tests | Done |
| S-2701 | Read-only MCP access to the same report | **Done (M12, D-270)** |
| S-2702 | Visual polish of the cards | **Done (M13, D-274)** |

## M12 — Product Completion & Agent Integration (D-269–D-272)

| ID | Item | P |
|---|---|---|
| V-2801 | (Partly done 2026-12-23 on installed 1.3.0, TR, service running: the panel opens, shows live values and zero counts, and its Simulators button opens that page.) By hand in the running app, EN and TR: menu bar panel with the service running, stopped and incompatible; the confirmation for deleting the measurement history; the client list in Integrations. M12 checked these by build, logic and text tests only | P0, M14 |
| V-2802 | Cursor: one real tool call from a current version. Its editor has to be operated by hand and its configuration belongs to the user | M14 |
| V-2803 | Codex: tools used from an agent session. M12 checked only its MCP connection, because a session needs the user's account | M14 |
| TD-M12-01 | An installed service older than IPC 8 answers growth and projects with `service_outdated`; `loadvian recommendations` then works without the saved history, as before M12 | With the next installation |
| TD-M12-02 | Without a saved scan the two scanning views of `get_ai_workspace` can take up to 40 s; there is no progress message | P2 |
| TD-M12-03 | (Done, D-281) The coordination test waited 5 s for idle evidence that the service renews at most every 10 s. 15 runs unchanged: 1 failure; 16 runs with a 15 s wait: none, one took 10.3 s | Done |

## M13 — Premium Product Experience (D-274–D-277)

| ID | Item | P |
|---|---|---|
| V-2901 | By hand in the running app, EN and TR: VoiceOver order, full keyboard use, Reduce Motion, Increase Contrast, the approval sheets with a real preview. M13 checked them by code and by screenshots with synthetic data **v1.5.0:** still open; list for the Product Owner in `docs/phases/v1.5.0-install-report.md` **v1.6.0, 2026-12-26:** the Product Owner reported the whole list `docs/phases/v1.6.0-manual-checklist.md` as done on the installed signed build, without findings | Done |
| V-2902 | CPU and memory of the signed release build on the open Overview and with only the menu bar; M13 compared debug builds in short runs **Measured on the installed signed 1.5.0, 2026-12-25:** `docs/benchmarks/v1.5.0-signed-performance.md`; finding TD-4020 | Done |
| S-2901 | The sidebar selection uses the system accent color, because the app has no accent color asset | P2 |
| S-2902 | A sidebar row can stay bold after the page was left (seen in the showcase with Settings) | P2 |
| S-2903 | Policies, Sessions and Active Management have the new components but their earlier structure | P2 |
| S-2904 | Growth lists technical scope names (`category:…`) | P2 |

## M14 — Independent acceptance and release (D-278–D-281)

| ID | Item | P |
|---|---|---|
| S-3001 | When an optimization hold ends, reset `lastVerifyCheck` of the device, so that a lease is possible at once and not up to 10 s later (D-281) | P2 |
| S-3002 | (Obsolete: the gate is open since D-285.) Eligibility and the advisor did not know a closed release gate | Closed |
| S-3003 | The segments of the storage bar can be selected with the mouse only (`DesignSystem.swift`, `onTapGesture`); the list below offers the same information | P2 |
| S-3004 | MCP identifiers may start with `-` (`^[A-Za-z0-9._:-]{1,64}$`). Only read-only commands are reachable with them, and values are passed as separate arguments | P2 |
| S-3005 | Audit records of M9–M11 are quoted in the phase reports but not stored under `docs/reviews/` | P2 |
| S-3006 | Accessibility: while the simulator detail panel is open, the controls of the list under it stay reachable. A press aimed at a button of the panel was delivered to the filter segment or pop-up behind it (seen in V-2508 with accessibility actions; a mouse click is not affected). Hide the covered list from accessibility while the panel is over it; check with VoiceOver in V-2901 **Fixed in M20:** the covered list is hidden and the panel is modal; read back from the accessibility tree of the running app. VoiceOver itself stays in V-2901 | Done |
| S-3007 | A simulator with an unfinished optimization was offered for optimizing. **Done (D-285):** the advisor, `optimize eligibility` and the MCP tool know it from the record alone (`recovery_needed`) | Done |
| S-3008 | Once, right after the activation dialog was cancelled, the app showed "service cannot be reached" (`frame_io`, errno 32) for a moment and reconnected by itself; the service had not stopped (same instance). One failed request should be retried before the banner is shown **Fixed in M20:** a broken pipe on a reused connection counts as a closed one and is tried once more | Done |
| S-3009 | Accessibility: Tab order and the focus ring in the main window and Escape in the approval dialog could not be checked with background input (installed 1.3.0, 2026-12-23). Seen: arrow keys move the sidebar selection; the dialog exposes title, message, two named buttons and a cancel button, and has no default button. A pass by hand with the app in front and VoiceOver stays in V-2901 | P2 |
| V-2505 | Not part of 1.3.0 (D-279): iOS 27.x and iPad stay refused | Next version |
| V-2601, V-2602 (execution), V-2603, TD-M10-02 | Not part of 1.3.0: cleanup execution stays out of release builds. Mandatory before the cleanup gate is opened | Own milestone |

## v1.4.0 — Intelligent Resource Optimization (proposed in v1.4.0 M15-A)

Plan: `docs/intelligent-resource-optimization.md`. M15-B is conditionally accepted, M15-C is implemented, V-2601 passed; each milestone needs PO approval. "M15" alone is the closed v1.3.0 release (D-288).

| ID | Item | P |
|---|---|---|
| S-3101 | One release gate for cleanup in service, app and CLI, production hold only for a client of the same installation, release builds with the build output remover only (plan §4.1, items 1–3) | **Done**, M15-B (2026-12-24) |
| TD-M10-02 | Retention started by the user; lists and records apart; unknown keeps everything (plan §4.2) | **Done**, M15-B (2026-12-24) |
| S-3102 | Projects used in the last 14 days are not preselected; an unknown date is never "old" | **Done**, M15-B (2026-12-24) |
| S-3103 | Going back to 1.3.0 with an open cleanup: message in the app and step in `upgrade-and-rollback.md` | **Done**, M15-B (2026-12-24) |
| V-2602 | Cleanup screens by hand in a test home | **Passed** 2026-12-24, EN and TR (`storage-cleanup.md` §10.12) |
| S-3104 | Trial path for exactly one real project folder with an isolated service (D-296) | **Done**, M15-C (2026-12-24). V-2601 passed (`storage-cleanup.md` §10.16) |
| TD-3101 | An unreadable cleanup record blocks removing old records entirely; the only way out is by hand. Records with the result `uncertain` or `preserved` are never removable | P3 |
| TD-3102 | After a cleanup the measured totals of the Storage page stay as scanned until the next scan (the deleted item itself is no longer offered) | P3 |
| TD-3103 | Audit finding F1 (Medium): use of a project after the saved scan was not seen at approval or execution. Read again at confirmation, approval, preflight and under the build database lock (D-294), with regression tests | **Done**, M15-C (2026-12-24) |
| TD-3104 | Audit finding F2 (Low): CLI texts offered a removal while the gate is closed | **Done**, M15-C (2026-12-24) |
| S-3105 | Smart Optimize: `SpaceGoalPlanner` in `AdvisorKit`, Storage page, `loadvian cleanup goal` (D-295) | **Done**, M15-C (2026-12-24) |
| V-3103 | Run a cleanup by hand from the Smart Optimize page in a test home. **Passed 2026-12-24** (`storage-cleanup.md` §10.15). Cancelling during the deletion was not repeated here (V-2602) | Done |
| TD-3105 | Smart Optimize result: when the goal was reached and the rest was left on purpose, the badge still says "not everything was finished" | P3 |
| TD-3106 | A refused reservation shows "no cleanup reservation" without the service's reason (for example an app of another installation) | P3 |
| TD-3107 | M18 audit 1: `CleanupCommandTests` depend on the real memory pressure of the Mac | P2 |
| TD-3108 | M18 audit 2: symbols of the simulator slice of an XCFramework; add a note to the text about lost symbols | P3 |
| TD-3109 | M18 audit 3: cleaning a project without Xcode's use date by hand in the CLI after a warning; decide whether to keep it | P3 |
| TD-3110 | M18 audit 4: calibrate the thresholds of "seems idle" (120 s, 5 %). V-3104: a really idle iPhone 17 on iOS 26.5 had single readings up to 6.1 %, so the advice rarely appears | P2, after v1.4.0 |
| TD-3111 | M18 audit 5: end the approvals of items skipped after the goal at once instead of after 5 minutes | P3 |
| TD-3112 | M18 audit 6: a trial record does not say that it needs `--pilot-folder` to be recovered (development builds) | P3 |
| TD-3113 | The empty folder `DerivedData/.loadvian-cleanup` stays after a cleanup. Not a release blocker (PO, 2026-12-24) | P3 |
| V-3104 | Physical optimize and restore with the built-in service list on a disposable iOS 26.5 iPhone. **Passed 2026-12-24** (`simslim-integration.md` §11.6). "Seems idle" was not shown for a really idle simulator, see TD-3110 | Done |
| TD-3114 | Recommendations and process readings stayed frozen when the window was covered at the start and uncovered later: only the visibility of the whole app was observed, which the menu bar item keeps unchanged. Also in 1.3.0 (code of 2026-12-10); found in V-3104, fixed and checked in the app | Done, M18 |
| TD-3115 | M18 audit D-7: an automated test of the live cleanup adapter without a test home, on a redirected home (today: a manual script with the release binaries) | P2, after v1.4.0 |
| TD-3116 | `loadvian --help` 1.4.0 still says “optional SimSlim tool” in the optimization heading (`Sources/SRMCLI/CommandLine.swift`); SimSlim is no longer needed. Text only | P3, next version |
| S-3113 | The advisor's cleanup recommendation opens the list of all items, not Smart Optimize | P3 |
| S-3106 | Guided official commands for runtimes and package managers; Loadvian does not run them (D-300) | **Done**, M16 (2026-12-24) |
| S-3107 | Spikes: unavailable simulators (Q-051), preview devices, XCTest clones. Not in v1.4.0: the reference Mac has no unavailable simulator, and proving each category needs created and deleted devices. They stay read-only | P2, after v1.4.0 |
| S-3108 | Grok Build recognized as the renamed Cursor; everything stays protected (D-301) | **Done**, M16 (2026-12-24) |
| S-3109 | "Seems idle" for running simulators, with evidence (`resource-advisor.md`). The before/after measurement of an ended target belongs to S-3110 and S-3111; optimization already has its own | **Done** (advice), M17 (2026-12-24) |
| S-3110 | Shut down an idle simulator. Allowed by D-289 with one disposable iOS 26.5 iPhone for the check. Not in v1.4.0: a new command that ends something needs its own physical proof and audit | P1, after v1.4.0 |
| S-3111 | Ask a normal app to quit, never forced (allowed by D-289). Not in v1.4.0: "takes no part in development work" cannot be proven yet | P1, after v1.4.0 |
| V-3101 | Upgrade 1.0.0 → 1.4.0. **Passed 2026-12-24 with real binaries on an isolated store** (`upgrade-and-rollback.md` §12). Open: the installed app on the reference Mac (PO approval) and `brew upgrade` (after publication) | P0, M18, partly done |
| V-3102 | Observed free space with a local Time Machine snapshot present | P2 |
| V-2603 | Repeat for the Xcode build that is current at release. The installed Xcode on 2026-12-24 is the verified 27.3 (27C47), also used in V-2601; repeat only if Xcode is updated before the release | Done for 27C47 |
| S-3112 | Spikes: project index, module, SDK, symbol and compilation caches, old Claude Code versions | P2 |
| S-4001 | Delete a dependency folder that can be installed again (own operation, sealed staging like build output). M19 shows it only | P1, after M19 |
| S-4002 | Clean the Claude Code folders that the vendor lists as safe to delete. Not started | P2, after M19 |
| S-4003 | Package caches in folders that a tool's configuration names | P3 |
| V-4001 | The package cache path through approval, service, record and the real command on synthetic folders: SwiftPM, npm, Yarn 1, Composer, pip and uv, in a sandbox that forbids the real home. **Passed 2026-12-24** (`PackageCacheCommandTests`, uv and Yarn 1 with `LOADVIAN_PACKAGE_TOOLS`) | Done |
| V-4002 | The first cleanup of a real package cache: `~/.npm/_cacache`, approved by the PO on the terminal, through the trial path of D-407. 13,159 entries, 1.26 GB, free space +1.26 GB, 5 s. **Done 2026-12-24 with one finding:** npm also deleted one old file in `~/.npm/_logs`; fixed in D-408, not repeated on a real cache (V-4005). `docs/phases/m19-report.md` | Done |
| V-4003 | By hand on the screen, development build with its own preferences and an isolated service. Quitting a real app (Grapher, opened for this check): with an unsaved document the app asked, nothing was forced, Loadvian said "still open"; without one it quit. Discovery on a real folder (this repository): refused at memory pressure "warning", then complete at normal pressure, `.build` protected because the project is in use, size equal to `du`. **Passed 2026-12-24** Done by the developing session, **not verified independently** | Done, not independent |
| Q-402 | Which M19 gates are opened? **None (PO, 2026-12-24, D-409):** `CleanupReleaseGate.packageCaches` stays closed for every provider. The auditor could recommend uv, pip, Composer, Yarn 1 and SwiftPM, and npm after V-4005. The per-tool switch exists since M20 (D-410), all closed. Opening one tool needs its own evidence, review and a new PO decision. **2026-12-25 (D-417): Composer and SwiftPM open for 1.5.0; npm, pip, uv and Yarn 1 closed** | Decided |
| TD-4001 | Between the last check of a package tool's file and its start the file could be replaced by a program of the same user (review D-4) | P3 |
| TD-4002 | pip is found at the fixed path of Xcode only, not at the selected Xcode (review D-3, rest) | P3 |
| TD-4003 | The documents of the v1.4.0 publication (`df54aed`, `c8ea0cb`, `fe9b4ce`) are in the branch of M19 (review D-6). **Merged 2026-12-24** on the PO's instruction; `main` and the tag unchanged | Done |
| TD-4004 | Kinds of personal files are a list of name endings and never complete (review D-5). Nothing found is selected for deletion | P3 |
| V-4004 | Discovery measured again after D-406, release build, 106,240 synthetic entries: 1.1 to 1.7 s when every project is in use, 3.1 to 3.7 s when none is; an earlier run gave 1.5 to 2.2 s, `c312ba6` 0.33 to 0.83 s. Cause: §"Discovery speed" in `docs/phases/m19-report.md`. **Done 2026-12-24** Done by the developing session, **not verified independently** | Done, not independent |
| TD-4005 | npm has no lock on its cache: an install started during the cleanup can fail and has to be repeated (`docs/security-model.md`). The preview, the terminal approval and the approval sheet of the app warn about it (O-6). A warning is no lock: the limit stays | Open, before npm in the gate |
| V-4005 | Repeat D-408 on a real npm cache. **Done 2026-12-24, evidence of the moment lost (audit F-3), repeat in V-4007:** `_cacache` emptied after a code typed by the PO, `~/.npm/_logs` unchanged by SHA-256 (50 files), `_npx` and the rest unchanged. The log in the private folder was not seen directly in this run. `docs/phases/m20-real-world-validation.md` | Done |
| V-4006 | First cleanup of a real user cache with each of SwiftPM, Yarn 1, Composer, pip and uv. **2026-12-24: Composer and SwiftPM passed; pip failed** (safe, but 1.1 of 17.6 MB, TD-4011). uv and Yarn 1 are not installed on the reference Mac. One approval per run | Partly open: pip, uv, Yarn 1. The before/after files of this run were lost (audit F-3): repeat in V-4007 |
| TD-4006 | *(M20-R1: the discovery takes 1.3 s since D-413, still under the target of 2 s.)* Discovery became slower with D-406 (V-4004). Measured causes: the process and open file check, about 1.5 to 2 s per scan, and the private size of each file, about 0.3 s per 106,000 entries. The rest is unexplained (review D-9). The checks are safety checks and stay **Solved in M20 (D-411):** 1.4 to 1.7 s became 0.7 s for 105,600 entries in the same session. The rest above `c312ba6` (0.3 s) is the private size of each file, a safety check that stays | Done |
| TD-4007 | CPU and memory of the app itself were not measured with the M19 screens, neither at rest nor during discovery (see V-2902) **Measured in M20:** `docs/benchmarks/m20-performance.md`. The signed release build stays in V-2902 | Done |
| TD-4008 | The M19 screens (package caches, discovery, open apps, the install warning in the approval sheet) were not checked by hand for accessibility: VoiceOver, keyboard, contrast, Reduce Motion (see V-2901). The install warning was not seen on the screen **Partly done in M20:** names, order, headings and disabled controls read from the accessibility tree of 17 screens, light and dark, English and Turkish, narrow and wide. Not done: a person with VoiceOver, Tab order with the app in front, Reduce Motion and Increase Contrast (V-2901, S-3009) | P1, before a release with M19 |
| TD-4009 | Newer versions of uv can keep the environments of projects inside the cache folder; emptying it would then remove environments, not only downloads. Check with the installed version before uv is released. uv was not installed on the reference Mac in M20 | P1, before uv in the gate |
| TD-4010 | `OlderVersionTests` (opt-in, needs the 1.2.0-rc2 service) failed on 2026-12-24 with `device_busy`/`host_process`. **Cause, corrected:** not a process of the Mac, as first written, but the test's own synthetic `launchd_sim`. M9-R3 (`e5a48fb`) gave it a path outside a `RuntimeRoot`, so the service rightly counted it as host work. The test is opt-in and was not run after that, so its evidence was older than M9-R3. Path corrected, no product code changed; passes with the unmodified 1.2.0-rc2 service (SHA-256 `5bf2bb3b…`) | Done (2026-12-24) |
| TD-4011 | pip empties only the cache format it knows. The installed pip 21.2.4 left `http-v2`, written by newer versions: 1.1 of 17.6 MB removed, and the result still read "Deleted". Count only what the installed version removes, and name what stays, for every tool. Then repeat on a real pip cache **M20-R1 (D-414): the result says so now**, for every tool, and the checked pip 21.x is refused when the cache holds `http-v2`. Still open: a pip version that knows both formats, checked and tried on a real cache | Result wording: remediated, to be audited. Compatibility: open, P1, before pip in the gate |
| TD-4012 | Audit F-4: the space macOS could free by itself is up to 60 s old (`FreeSpaceReader`). If macOS uses it up meanwhile, the sum is too high and the 10 GiB floor of admission can look respected. Drop the kept value when the free blocks fall clearly. Affects only the admission of new work, no data | P2 |
| TD-4013 | Audit F-5, older than M20: `approval.decide` of the app can be sent again when its answer is lost after the service has handled it, so an approval could exist twice. It is consumed once per approval. Give the request an id of the client, or repeat only after a failed write (`DaemonTransport`) | P2 |
| TD-4014 | Audit F-7: six runs of npm wrote into the real `~/.npm/_logs` 1 to 4 minutes before the trial of 2026-12-24. **Origin found in M20-R1:** the title lines of the logs name ordinary scripts of another project (`npm run typecheck`, `npm exec vitest`, `npm exec vite`, `npm test`, `npm run lint`). Not caused by Loadvian. A trial must not run while npm is used elsewhere | Done (2026-12-24) |
| TD-4015 | After an interruption the record holds only the digest and totals of a cache, not its list. Recovery can then say only "partly deleted (interrupted)" without counts, also when everything is gone | P3 |
| TD-4016 | Audit N-1: count how often the exception for system programs (`EPERM`, D-413) is used in a check, and put the number into the diagnostics. No change of the source for it now (PO, 2026-12-25) | P3 |
| TD-4017 | Real use, seen in V-4007 (2026-12-25): MCP servers based on npm (`npm exec …@latest`, three of them open for 20 hours) keep an npm process alive on a developer's Mac, so the rule "no active npm process" blocks the cleanup for as long as the editor runs. Loadvian itself did not count these idle processes as a blocker in its preview; the rule was a condition of the trial. When such servers start, they write into the cache, and Loadvian then refused with `changed_since_review`. Consider telling an active install from a long-running server safely, without ending processes and without weakening a check. No source change now (PO, 2026-12-25). **Future product improvement, not in 1.5.0 (D-417)** | P2, before npm in the gate |
| TD-4018 | The complete process check (D-413) answers "unknown" while many short processes start and end, for example during a script test or a large build. Loadvian then refuses (`open_files_unknown`) or keeps the hold until the next `recover`; nothing is deleted. Seen on 2026-12-25 at `3d01d10`: `testAToolThatStillRunsIsNotSettled` failed in a full run while the script tests ran beside it, and in 2 of 3 runs under the same load; 3 of 3 passed on a quiet Mac. Safe, but a busy developer's Mac can meet it. Measure how often, then consider a bounded repeat of the whole check that never accepts an incomplete answer. **Audit L-3 (v1.5.0-rc.1):** the same "unknown" is not always on the safe side. After a tool that ended successfully, `PackageCaches.swift:603` (`.unknown: !sure`) takes it as "nothing is running any more", so the result can be written and the hold released while a process the tool started still works. What is deleted does not change, only whether the result is right. Fix both together. Until then: full runs without other work beside them **Stays open (PO, 2026-12-25):** judge how often the signed candidate refuses needlessly in daily use, before a public release **M21 (D-424):** up to four whole passes. Measured on the reference Mac, 25 checks each, before → after: no load 0 → 0 unknown, two script loads 3 → 0, six 13 → 4. No false "in use". Real use under heavy load still refuses now and then, which is safe. `docs/benchmarks/m21-performance.md` | P2, before a public release |
| TD-4019 | The description of the MCP tool `plan_storage_recovery` (`Toolbox.swift:91`) names only DerivedData, but since D-417 the plan also lists the package caches. Read-only, a text; found by the audit of v1.5.0-rc.1 and left alone so that the candidate stays unchanged **Done in M21** | Done |
| TD-4020 | With the window closed the app costs about 1 % of one core and 102 MiB after some 15 minutes of use, against 0.26 to 0.39 % and 81 MiB after a new start (signed 1.5.0, 2026-12-25; M20 measured 0.23 to 0.34 %). A stack sample shows layout work for a window that is closed. With the Overview open the footprint was 168 MiB, target 150 MiB. The cause is not established. Harmless; quitting and starting again restores the low value **M21 (D-425):** cause found and fixed, see `docs/benchmarks/m21-performance.md`. A long run with ordinary use is still open (V-4011) | P2 |
| V-4007 | Repeat the trial of Composer, SwiftPM and npm with kept evidence (`scripts/validation/cache_trial.py`). **2026-12-25: Composer and SwiftPM passed, with regeneration and reuse. npm: refused with `changed_since_review`, nothing deleted**, because other npm commands wrote into the cache while the approval was open: recorded as BLOCKED, the PO decides separately. `docs/phases/v4007-report.md`. Opens no switch by itself; the PO then authorized Composer and SwiftPM (D-417) | Composer, SwiftPM: done. npm: blocked |

## M21 — Storage Recovery & Resource Intelligence (D-423–D-435)

Accepted as a development version at `4d922f9` (D-435). Order of the open checks: `docs/phases/m21-production-readiness.md`.

| ID | Item | Priority / state |
|---|---|---|
| V-2505 | iOS 27.2 (24B8117) on iPhone and iPad | **Passed 2026-12-25** (D-433, `docs/simslim-integration.md` §11.7) |
| V-4008 | Reset of one disposable simulator with the real `simctl erase` | **Passed 2026-12-25** on an iPhone and an iPad, with the limits named in `docs/phases/m21-validation-plans.md`. The gate stays closed |
| V-4009 | Removal of one disposable runtime. Needs its own approval and a runtime that nobody needs; never iOS 26.5 | Open, same plan |
| V-4010 | One real project per kind, as fresh clones in a test home: SwiftPM, Xcode, Next.js. One PO approval each | Prepared, `docs/phases/m21-validation-plans.md` |
| V-4011 | Closed window after hours of ordinary use, signed build | Open. A first reading on 2026-12-26, 11 h after the start with sleep in between, **window open**: app 0.8 % of one core and 114 MB, service 0.3 % and 6.8 MB (one sample of 60 s). The closed window was not measured |
| V-4012 | Closing and opening the window by hand from the menu bar panel, the Dock and the Window menu; VoiceOver and keyboard on the map and the runtime card | Done 2026-12-26, reported by the Product Owner with V-2901 |
| V-4013 | Reset through the real command and the open optimization steps on two disposable iOS 27.2 simulators | **CONDITIONAL PASS 2026-12-25 (PO)**, `docs/phases/m21-validation-plans.md`; late code and real lease only by automated tests |
| V-4014 | S-1 of the second look: with the installed signed build, delete one SwiftPM and one Xcode build folder made for this purpose through the app window | **PASS 2026-12-26 (PO approved)**, `release/v1.6.0/RC_MANIFEST.md` |
| TD-4021 | **Closed in the source by D-436, not yet reviewed.** Approval in app and CLI for reset, runtime removal and project build output (no button while a gate is closed); interrupted operations are settled by `CleanupReconciler`; a partly deleted folder is finished with a new approval. The physical part is V-4009, V-4010 and V-4013 | Review with the final candidate |
| TD-4022 | **Closed in the source by D-436, not yet reviewed.** A build that starts during the removal is found after the atomic move and the folder goes back, or it makes its own `.next`; versions of Next.js without a lock refuse. Limit: a custom server that shows the project neither in its arguments nor in its working folder nor in open files is not seen | Review with the final candidate; V-4010 |
| TD-4023 | The map does not see space that only root or Full Disk Access can read; it stays "not measured". Accepted limit | Limit |
| TD-4024 | `loadvian artifacts ~/Sites/htdocs` took 37 s on the reference Mac (2026-12-25, debug build); most of it is the discovery | P3 |
| TD-4025 | If the process that optimizes dies in the middle, its suspended `simctl spawn -w` commands stay and name the simulator, so `recover` answers `device_in_use` until the user restarts the simulator. Safe, since 1.3.0 (D-284). The message now says so; recognizing Loadvian's own leftovers would be better | P2 |
| TD-4026 | iOS 27.2 warns on `launchctl bootout system/<service>`: "Please switch to user/foreground/<service>". It works in 27.2; a later runtime may drop it. Each new build needs its own check anyway | Watch, with the next runtime |
| TD-4027 | Optimizing in the first minutes after the very first start of a new simulator can end as partial and see settings that iOS itself writes then. The restore was correct. The advice to wait a few minutes is in the app and the CLI since the 1.6.0 readiness work | Closed |
| TD-4028 | **Closed in the source by D-436, not yet reviewed.** Both tests of N-1 exist; the SHA-1 of the git index is mandatory and part of the approval | Review with the final candidate |
| TD-4029 | `next_build` is closed (D-439). `NextProject` compares arguments as text, so a server started from another folder with a relative path, or through a symbolic link, is not seen (review F-1). Fix: resolve each argument against the program's working folder and compare real paths; containers, virtual machines and other users stay unseen. Needs its own review before the gate opens | P2 |
| TD-4030 | A second service in the default namespace with its own state folder is taken as the production service (F-3). It has to be started on purpose | P3 |
| TD-4031 | A leftover whose folder the user removed, and a record whose project was made again, stay listed for ever; the user cannot clear the row (F-4). Nothing is blocked | P3 |
| TD-4032 | A shell or an editor in the project refuses the removal with `in_use` (F-6). Safe; the window says so since 1.6.0, the command shows only the code | P3 |
| TD-4033 | After build output was deleted, the card "Dependency folders" on the same page keeps the size of `.build` from the last look until "Look now" is pressed again. Seen in V-4014. The deletion and its result are right | P3 |

## After 1.6.0 (PO direction of 2026-12-26, D-443)

**Not approved for implementation.** Safety design and acceptance criteria are decided first, for each item.

### 1.6.1 — Usability & Reliability

| ID | Item | Limit |
|---|---|---|
| S-4101 | Keep the last successful storage map | – |
| S-4102 | Show the age of all shown data | – |
| S-4103 | A read-only, limited plan while memory is under pressure | no heavy scan is started |
| S-4104 | The existing recovery planner knows the new cleanup providers | no second planner |

Dated data is never a direct authority to delete: every deletion reads again, as today.

### 1.7.0 — Real Resource Recovery

| ID | Item | To be decided first |
|---|---|---|
| S-4201 | Safe handling of finished temporary work folders of AI agents | when a folder counts as finished; provider data stays untouched |
| S-4202 | Temporary copies of builds | recognition |
| S-4203 | Safe handling of Git worktrees | uncommitted and unpushed work, sessions in use |
| S-4204 | The open safety conditions of Next.js cleanup | TD-4029, own review |
| S-4205 | Unused project dependencies | what "unused" means; offline restore |
| S-4206 | Feasibility: shut down idle simulators with the user's approval | D-238 says Loadvian never shuts one down |
| S-4207 | Validate the coordination engine with two real AI agents | clients, projects, measurement |
| S-4208 | Measurable gain in memory and disk | method, before and after |

### Open items of rc.2

| ID | Item | Priority |
|---|---|---|
| TD-4034 | `cleanup prune` and "Remove old records" cover the records of DerivedData and package caches only; those of project build output, reset and runtime removal stay | P3 |
| TD-4035 | A reset with an unknown end keeps `uncertain` or `no_result` in the history after the user released it | P3 |

### Product Completion Sprint (D-444)

Done in the source, not accepted: S-4201 (D-450), S-4202 (existing engine, D-447), S-4203 (D-449), S-4204 (TD-4029), S-4205 (D-446, closed), S-4206 (D-448, closed). S-4207 is planned (D-452). S-4208 needs approved runs (V-4015, V-4016).

| ID | Item | Priority |
|---|---|---|
| TD-4029 | *Update 2026-12-26:* arguments are resolved against the working folder of the program and compared as real paths, with `file://`, `--option=path` and links; a program whose file was replaced by an update is identified by its start path. `next_build` stays closed until its own review | Review |
| TD-4036 | The limits of `cpu.app_busy` (80 %, 5 minutes) and of the idle check before a shutdown (5 %, one interval) are chosen, not calibrated | P3 |
| TD-4037 | Homebrew, CocoaPods, npm and pnpm stay commands to copy: none names exactly what it will remove (D-300) | P3 |
| V-4015 | Measured disk gain of at least 10 GB on real data, each folder approved by the PO | Partly passed 2026-12-29: six folders of a trial, 1.17 GB, history correct, nothing else changed. 10 GB not shown |
| V-4016 | Shutdown of one idle simulator with a measured fall in memory use, target 2 GB; needs the gate or a disposable simulator | Partly passed 2026-12-29: one disposable simulator, about 1.6 GB (one measurement). 2 GB not shown |
| V-4017 | Trial with two real agents (`docs/phases/two-agent-trial-plan.md`) | Run on 2026-12-29: no overlap, but 87 % and 364 % longer; benefit **not proven**; third pair incomplete (quota of one agent) |
| TD-4038 | SwiftPM's lock file lies in the temporary folder of the user and disappears; build output without it is refused (`interlock_unavailable`), so old output cannot be cleaned (D-454). Answered in the source by D-455, closed | P1 |
| TD-4039 | One heavy workload at a time, with the wait after memory pressure, costs small builds more time than it saves (V-4017). The other limits of D-456 are in the source and not used; the repeated trial belongs to 1.7.0 (D-462) | P1 |
| TD-4040 | Test data such as `.sqlite3` copied into `Products/Debug` blocks the whole folder, also when the same file is in the sources. Since D-458 the intermediates beside it can go; the products stay | P2 |
| TD-4041 | Texts older than D-457, to be corrected together with the findings of the review: `about.safety.noMutations` and `sim.locked.message` say that Loadvian shuts simulators down only for leases; `advice.rule.simulators.several_booted.body` names only Xcode and Simulator; the button "Kapat" can be read as closing the window. Corrected with D-461 | Done |
| TD-4042 | Git worktrees: changes hidden with `skip-worktree` or `assume-unchanged` are not seen, and a patched `node_modules` counts as made again (rest of F-5). Loadvian only shows git's command | P2 |
