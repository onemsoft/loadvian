# Roadmap

Product: **Loadvian** (formerly the working title Simulator Resource Manager; D-111).

Each phase ends at an acceptance gate with a Turkish phase report and requires explicit approval before the next phase starts. Exit criteria are proposals.

## Milestones (D-075, approved 2026-12-09)

Phases keep their identifiers and are grouped into milestones. This is a planning view only; it does not authorize advancing any phase.

| Milestone | Scope | Phases | Release | Status |
|---|---|---|---|---|
| M0 | Discovery & Architecture | 00–00-A | – | Completed |
| M1 | Resource Intelligence Foundation | 01–03 | – | Completed with documented limitations |
| M2 | Coordination & Orchestration | 04–05 | – | **Completed** 2026-12-10 (D-084): Phase 04 FINAL APPROVED, 04-A CLOSED (D-078), Phase 05 APPROVED WITH EXPLICIT LIMITATIONS |
| M3 | Native Product Experience | 06 | Alpha | **Completed** 2026-12-10 (D-090): Phase 06 APPROVED WITH EXPLICIT LIMITATIONS, Alpha accepted; visual polish deferred to M5 |
| M4 | AI Agent Ecosystem | 07–08 | Beta | **Completed** 2026-12-10 (D-109): Beta accepted; M4-C APPROVED WITH EXPLICIT LIMITATIONS. GO 2026-12-10 (D-090). Work packages: **M4-A** / Phase 07 CLI and MCP integration (**completed**, D-093); **M4-B** / Phase 07 real workload and simulator activation (**FINAL APPROVED WITH EXPLICIT LIMITATIONS**, D-105); **M4-C** / Phase 08 menu bar and notifications (**APPROVED WITH EXPLICIT LIMITATIONS**, D-109) |
| M5 | Production & Public Release | 09–10 | v1.0 | **Completed 2026-12-10 (D-131). Loadvian v1.0.0 publicly released 2026-12-10.** Baseline `docs/capability-inventory.md`. **M5-A Brand & Product Identity: GO 2026-12-10 (D-111)**; brand **Loadvian** provisionally selected (not legally cleared, Q-038); deliverables [brand-identity.md](brand-identity.md), [rename-plan.md](rename-plan.md), [release-identity-checklist.md](release-identity-checklist.md); M5-A brand planning **APPROVED**; controlled rename R1+R2 implemented and accepted (D-115, D-117); **final visual identity APPROVED (D-118)**: Layered Core symbol, Midnight Teal, app icon, menu bar glyph, wordmark, web/social assets (`assets/brand/`); M5-A completed; **M5-B Premium Product Polish: APPROVED WITH DOCUMENTED LIMITATIONS** (D-119, D-120; `docs/phases/m5-b-report.md`); **M5-C Production Readiness: GO 2026-12-10** (final engineering package before public release; v1.0.0 target), **COMPLETED WITH DOCUMENTED LIMITATIONS 2026-12-10 (D-127)**: signed, notarized v1.0.0 DMG accepted, not published ([m5-c-report](phases/m5-c-report.md), [overhead](benchmarks/m5-c-overhead.md)); M5-C installation and upgrade items recorded ([release-plan.md](release-plan.md)); Midnight Teal visual direction (D-116). **M5-D Public Release & Global Launch: accepted (D-128–D-130), COMPLETED 2026-12-10 (D-131)**: public repository, GitHub Release v1.0.0, Homebrew tap and loadvian.com live ([m5-d-report](phases/m5-d-report.md), [v1.0.0 closure report](phases/v1.0.0-release-closure-report.md)). Rename steps R1/R2 need separate approval (D-112); feature freeze (D-110) stays until the rename plan is reviewed; comprehensive benchmarks, stress testing and hardening are reserved here |
| M6 | Onemsoft Ecosystem Integration | 11 | – | **Deferred** until Onemsoft HQ is ready (D-132); not scheduled, no active phase |
| M7 | v1.1 Simulator & Storage Intelligence | M7-A…M7-D | v1.1.0 | **Development complete, local daily-use ready** (D-166); public release pending PO approval |
| M8 | v1.2 AI Workspace Intelligence | M8-A…M8-F | v1.2.0 | **M8-A accepted, CONDITIONAL GO (D-171). M8-B accepted with restrictions (D-176; Cursor/Codex real-host inventory carried to M8-F). M8-C accepted with restricted real-host validation (D-182). M8-D accepted (D-189). M8-E accepted with conditions (D-197). M8-F split into F.1/F.2/F.3; M8-F.1 accepted (D-204). M8-F.2A Production History & Registry Integration implemented (D-204–D-207), pending PO acceptance.** The rest of M8-F.2 and M8-F.3 not authorized |
| M9 | Active Simulator Optimization | M9 | next public version | **Implemented 2026-12-23 (D-215–D-219); Codex audit NO-GO; M9-R1 (D-220–D-226) NO-GO in re-verification; the last five findings remediated in M9-R2 (D-227–D-230); session optimization (D-231–D-234) replaced the persistent method and passed V-2504 and V-2501 on iOS 26.5; its audit left 1 High and 2 Medium findings, remediated in M9-R3 (D-235–D-237); closure with restore by the user's restart (D-238) and V-2506 passed; accepted conditionally as a development version at `49020ce` (D-240), not a release acceptance;** V-2505, V-2507 and the physical check of the app screens moved to M14. Report `docs/phases/m9-closure-report.md`. No public release before optimization, safe cleanup and recommendations are complete (PO, 2026-12-23) |
| M10 | Safe Cleanup & Storage Recovery | M10 | next public version | **Implemented 2026-12-23 (D-241–D-247); 2 High and 3 Medium findings of the Codex audit remediated in M10-R1 (D-248–D-254, report `docs/phases/m10-r1-report.md`), the last two open ones in M10-R2 (D-255–D-256, `m10-r2-report.md`); automatic record retention removed (D-257); accepted as a development version at `8f39b1b` (D-258, 2026-12-23), not a release acceptance.** First real removal: one project's build output, after approval, with lock, record, recovery and measured result; app, CLI and a read-only MCP plan. Execution in development builds and a marked test home only; the gate opens in M14 at the earliest. Report `docs/phases/m10-closure-report.md` |
| M11 | Intelligent Resource Advisor | M11 | next public version | **Implemented 2026-12-23 (D-259–D-263; three audit findings remediated, D-264–D-267; `docs/resource-advisor.md`, report `docs/phases/m11-report.md`); accepted as a development version at `83d185e` (D-268), not a release acceptance.** V-2701 stays open for M14 |
| M12 | Product Completion & Agent Integration | M12 | next public version | **Implemented 2026-12-23 (D-269–D-272), conditionally accepted as a development version at `942b32f` (D-273).** Read-only MCP access to recommendations, AI tool storage and optimization eligibility; client compatibility matrix; consistent service states and menu bar access; clear history reset (S-2220). IPC 8, no schema change, no gate opened. Report `docs/phases/m12-report.md`. Visual polish and contextual help are M13, the extensive audit M14 |
| M13 | Premium Product Experience | M13 | next public version | **Implemented 2026-12-23 (D-274–D-277), pending PO acceptance.** Redesign of the whole app, `docs/design-system.md`, report `docs/phases/m13-report.md`. Presentation only: engines, gates, IPC and store unchanged. Independent acceptance in M14 |
| M14 | Independent Acceptance & Release | M14 | 1.3.0 | **Closed 2026-12-23 (D-287): local production acceptance GO at `0510304`.** Review of `e1a286b` (D-279), stop commands bound to one start (D-284), optimization gate open for iOS 26.5 (23F73) iPhone (D-285), targeted audit in a separate session (D-286), signed and notarized candidate installed on the reference Mac. Report `docs/phases/m14-report.md`. Published 2026-12-23 as 1.3.0 (M15, D-288) |
| v1.4.0 M15-B | Production cleanup preparation | v1.4.0 | 1.4.0 | **Conditionally accepted 2026-12-24 at `f2aae05` (D-293), not a release acceptance.** Audit CONDITIONAL GO; report `docs/phases/v1.4.0-m15-b-report.md`. The production cleanup gate stays closed |
| v1.4.0 M15-C | Smart Optimize & first verified real-world cleanup | v1.4.0 | 1.4.0 | **Implemented 2026-12-24 (D-294–D-298).** V-2601, the first cleanup of a real project folder, passed (`storage-cleanup.md` §10.16). Not accepted |
| v1.4.0 M16 | Guided cleanup, tool names | v1.4.0 | 1.4.0 | **Implemented 2026-12-24 (D-300, D-301), not accepted.** S-3107 moved behind v1.4.0. Report `docs/phases/v1.4.0-m16-m17-report.md` |
| v1.4.0 M17 | Memory | v1.4.0 | 1.4.0 | **Implemented 2026-12-24 (D-299, S-3109), not accepted.** S-3110 and S-3111 moved behind v1.4.0. Same report |
| v1.4.0 M18 | Acceptance and release | v1.4.0 | 1.4.0 | **Accepted at `df54aed` and published 2026-12-24 (D-305).** Cleanup gate open for build output (D-304), independent audit CONDITIONAL GO without a blocking finding, signed and notarized candidate `rc-e975e70` installed on the reference Mac (`release/v1.4.0/RC_MANIFEST.md`). Website live |
| M19 | All-in-One Developer Optimization Core | M19 | not assigned | **Conditional technical acceptance 2026-12-24 at `f330469` (D-409), development complete; Production Acceptance: NO-GO.** Package caches, discovery, open apps, growth. The package cache gate stays closed for every provider; nothing published. Report `docs/phases/m19-report.md` |

## M8 milestones and acceptance criteria (D-167; M8-B restricted by D-171/D-172)

| Milestone | Scope | Acceptance (summary) |
|---|---|---|
| M8-A | Discovery & Engineering Validation | Report, storage map, classification matrix, compatibility evidence, architecture proposal; no production code (`docs/ai-workspace-intelligence.md`) |
| M8-B | AI Storage Intelligence Engine | Read-only metadata inventory of fixed provider roots (D-168, metadata-inventory only per D-172), P0–PX classification with everything protected (D-169), capability-specific compatibility registry (D-170), root-overlap normalization (D-173), corrected protected/candidate semantics (D-174), budgets, pressure gate and per-process scan admission (D-175); CLI only (`loadvian storage ai`); no candidates, no schema/IPC/MCP change. Implemented, pending PO acceptance |
| M8-C | Storage Growth & Project Attribution | Sparse snapshots with comparability rules and bounded retention; attribution states verified/probable/shared/unattributed/inaccessible; bytes counted once; schema change only with backup-before-migrate. **Implemented (D-177–D-181), pending PO acceptance:** schema v6 (test namespace only, offline access, production upgrade refused in this build), aggregate family snapshots, growth only between comparable complete snapshots, age buckets in the same traversal, local project registry, probable-at-most attribution; IPC v5, no MCP change |
| M8-D | Safe Cleanup Intelligence | Planning only for P4–P6 with per-version evidence; execution stays disabled until TD-M7B-01/02/03 and an independent review. **Implemented (D-183–D-188), pending PO acceptance:** read-only `storage ai review`, non-executable `storage ai plan`, exact `--older-than` threshold in the same traversal, native review-only rule catalog (zero real verified candidates), runtime/leftover/workspace observations, synthetic before/after verification model; separate from the M7 planner/executor (allow-list unchanged); IPC v5, no MCP change, no schema change |
| M8-E | Native UI & Integration | SwiftUI views, MCP read tools, EN/TR strings. **Accepted with conditions (D-197); implemented (D-190–D-196):** one AI Workspace destination (Overview, Providers, Growth, Projects, Cleanup Review, Compatibility), Overview/Storage/Settings integration, cross-process scan admission (TD-M8B-01 resolved, no IPC change), shared `AIWorkspaceService`, history only in an isolated development namespace, no selection or execution, EN/TR. MCP read tools deferred (TD-M8E-01); IPC v5, no MCP or schema change |
| M8-F | Acceptance & Release | PO acceptance, signing/notarization; publishing needs separate approval. **Release requirements carried forward (D-176, D-177):** complete real-host inventory of the Cursor and Codex families (V-2201); a release decision authorizing the default-namespace v5→v6 upgrade (`defaultNamespaceUpgradeAuthorized`) with its rollback note; V-2107; an app-initiated real-host AI scan (V-2301). Execution-gate prerequisites for any future AI cleanup: `docs/ai-workspace-intelligence.md` §15.10 |
| M8-F.1 | Release Hardening | **Accepted (D-204):** scan admission hardening, UI polish, TR terminology, localized compatibility evidence and refusal reasons, v1.1.0→v1.2 migration evidence and rollback procedure, v1.2.0 RC configuration (version 1.2.0), draft release notes, release path proposal. Report `docs/phases/m8-f1-report.md` |
| M8-F.2A | Production History & Registry Integration | **Implemented (D-204–D-207), pending PO acceptance:** service-owned AI history and project registry over additive IPC protocol 6, service-side snapshot validation, app and CLI on the service path, explicit incompatible/not-running states. Report `docs/phases/m8-f2a-report.md` |
| M8-F.2B | Signed Local Release Candidate | **Implemented (D-208, D-209), pending PO acceptance:** source `c3dbe8c`, gate enabled in the candidate, signed, notarized (Accepted) and stapled DMG `build/release/v1.2.0/Loadvian-1.2.0.dmg` (SHA-256 `3b9e4346…5488c`), not installed. Report `docs/phases/m8-f2b-report.md` |
| M8-F.2C | Local Production Installation | **Accepted (D-212):** v1.2.0 installed on the reference Mac, store migrated v5 → v6, V-2107/V-2201/V-2301 passed, V-2401 passed (production scope). Report `docs/phases/m8-f2c-report.md` |
| M8-F.2D | Final Release Candidate Update | **Accepted (D-214):** TD-M8F2C-01…04 resolved, rc2 from `be978f5` notarized, stapled and installed (SHA-256 `c35f0183…96a1`). Report `docs/phases/m8-f2d-report.md`. **Status: DEVELOPMENT COMPLETE — LOCAL PRODUCTION READY — PRODUCT OWNER EVALUATION** (UX findings S-2220, S-2221) |
| M8-F.2 | Local Production Acceptance | Superseded by F.2A–F.2D (all accepted). RB-F1-01/02/03, signed and notarized candidate, upgrade on the reference Mac (`docs/upgrade-and-rollback.md` §7), V-2107, V-2201 and V-2301 (D-203) |
| M8-F.3 | Public Release | **On hold** until explicit PO approval after the evaluation period (D-214). Proposed path D-202 (direct v1.0.0 → v1.2.0) |

Future releases are unchanged: v1.3 Intelligent Resource Advisor, v1.4 Premium UI/UX & Product Polish, v1.5 candidate Performance & Everyday Experience, Onemsoft HQ integration when HQ is ready, Android Emulator support in a future release.

## Current stage (2026-12-10, D-131, D-132)

**LOADVIAN V1.0.0 — PUBLICLY RELEASED · DEVELOPMENT COMPLETE · COMMUNITY ADOPTION & FEEDBACK STAGE.**

- Initial public release date: **2026-12-10** (GitHub Release `v1.0.0`, https://github.com/onemsoft/loadvian/releases/tag/v1.0.0).
- No development milestone is open, and this closure creates none. New work starts only from a separate Product Owner decision.
- Future feature work stays in the preserved backlog ([product-backlog.md](product-backlog.md), "Future Milestone Candidates" below, public [ROADMAP.md](../ROADMAP.md)). Nothing was removed or reprioritized.
- M6 / Phase 11 Onemsoft HQ Integration is deferred until Onemsoft HQ is ready (D-132).

Principles (D-074, D-075): product delivery over excessive engineering; keep phase ids; no repeated work; targeted tests for confirmed defects; concise reports; low-risk debt goes to the backlog instead of extra remediation phases; English primary, Turkish secondary. Filesystem safety, exclusive leasing and authorization guarantees are never relaxed.

## Future Milestone Candidates (Post-v1, Unassigned)

This sequence is proposed for separate approval after the current roadmap. It assigns no active phase and adds no deliverables or exit criteria to M0–M6.

| Sequence | Proposed focus | Product backlog |
|---|---|---|
| 1 | Read-only process disk I/O and swap activity | S-211, S-212 |
| 2 | AI workspace/runtime storage, storage and simulator growth, Cursor snapshots, and Spotlight advice | S-407–S-411 |
| 3 | Approval-gated cache cleanup and observed before/after results | S-406 follow-up, S-412; execution still depends on Q-016 |

The measurement and advisory features remain local and read-only. Cleanup stays opt-in and approval-gated. See [Product Backlog](product-backlog.md#future-milestone-candidates-post-v1-unassigned).

### Proposed post-v1.0 release grouping (Product Owner feedback 2026-12-11, D-133)

**Proposed release groupings, not approved implementation milestones.** No phase is opened; each group needs a separate Product Owner decision. The sequence above is preserved; these groups reorganize the same stories plus the new items from the feedback.

| Proposed release | Focus | Product backlog |
|---|---|---|
| v1.1 | Simulator & Storage Intelligence (**scope frozen at M7-D, D-160**: Simulator, Installed Application and Storage Intelligence, read-only Cleanup Planning; cleanup execution, simulator deletion and WidgetKit deferred) | S-106–S-109, S-413–S-415, expanded S-202/S-210, S-402, S-403, S-406, S-1604; S-412; cleanup execution still depends on Q-016. Competitive candidates (D-136, ranked): expanded S-106/S-107 filters and relative times, S-113 Reveal in Finder, S-112 preview/test clone labels, S-110 app inventory, S-1604 storage distribution bar, expanded S-415 Xcode cache intelligence, S-417 Smart Cleanup recommendations, S-111 per-app storage, S-114 Device Hub (feasibility open) |
| v1.2 | AI Workspace Intelligence | S-407 (expanded), S-408, S-409, S-410, S-416; cache/log cleanup via the S-406 follow-up; developer cache and artifact management (S-406 follow-up, S-415); S-418 approved removal of an individual simulator app (D-136) |
| v1.3 | Intelligent Resource Advisor | S-211–S-216, S-409 warnings, S-411 (S-1804 WidgetKit stays in v1.1, D-134) |
| v1.4 | Premium UI/UX & Product Polish (milestone candidate, P0 for the final product experience, D-137) | S-2001–S-2009, expanded S-1612, S-1604, S-1607, S-1615, S-1803; S-1804 visual consistency only if implemented |
| v1.5 | Performance & Everyday Experience (candidate, recorded at M7-D, D-160) | Not scoped yet; candidates include S-1901 adaptive idle sampling and the cleanup-execution debt TD-M7B-01…03 before any execution activation |
| – | Onemsoft HQ integration | Remains deferred until HQ is ready (D-132) |

**v1.1 development cycle (D-134):** M7-A Simulator Intelligence & Everyday Usability is GO (S-106–S-109 read-only parts, app-side per-device storage, read-only cleanup preparation). M7-B Storage Intelligence & Safe Cleanup is implemented and conditionally accepted (D-138–D-142); cleanup execution exists only behind a debug-only development gate and stays disabled for production until an independent security review and PO acceptance. M6 remains the deferred HQ integration.

**Competitive feature expansion and v1.4 candidate (D-136, D-137):** recorded only; M7-B is not interrupted and its scope is unchanged. The v1.1 scope of the D-136 items is evaluated after M7-B acceptance. https://simcleaner.com/ is a competitive reference only; nothing is copied. v1.4 is a holistic refinement and does not defer current usability defects: each milestone keeps its own UI quality bar. Public `ROADMAP.md` is unchanged.

Mandatory safety and efficiency guardrails for all groups: [Product Backlog](product-backlog.md#mandatory-safety-and-efficiency-guardrails-apply-to-all-items-above).

Native macOS widgets (WidgetKit, S-1804) were evaluated in M5-B and deferred to v1.1 (D-120); D-134 keeps it a v1.1 P1 candidate that does not gate the v1.1 release. M4-C follow-ups S-1801–S-1803 (notification delivery confirmation, signed identity, optional launch at login) are M5 items. None of these changes M5 exit criteria until separately approved.

## Phases

| Phase | Goal | Key deliverables | Exit criteria |
|---|---|---|---|
| **00** Discovery & Engineering Validation | Evidence for build/contribute decision | Docs set, competitive matrix, host record, benchmark scripts | Reviewed: CONDITIONAL GO |
| **00-A** Architecture Review & Workspace | Address review R-001…R-014, initialize local workspace | Updated docs, hardened scripts + fixture tests, review record | APPROVED (2026-12-09) |
| **01** Core Foundation & Simulator Discovery | SPM workspace, `SRMCore`, `SimulatorKit`, read-only discovery CLI, engineering spikes S-01…S-08 (below) | Fixture-based tests, spike reports | Discovery matches `simctl` on host; zero mutations; spike results documented — **ACCEPTED 2026-12-09** (see phase-01-report) |
| **02** Resource Intelligence & SimSlim Integration | `ResourceKit` + `HostIntelKit` (host-wide attribution), pressure/swap rates, `OptimizationProvider` + SimSlim adapter (read-only parts) | `resources`, `top-consumers` commands, overhead benchmark | Within performance budget; **differentiation checkpoint** (below) — **APPROVED WITH EXPLICIT LIMITATIONS (2026-12-09)** |
| **03** Storage Intelligence & Safe Cleanup | `StorageKit` read-only scanner (logical/allocated/private), attribution, protection/risk model, **non-executable** dry-run plans | `srm storage summary/scan/devices/runtimes/plan` | Safety test suite (symlink, cross-volume, TOCTOU, budgets, pressure) green; plans never executable — **APPROVED WITH EXPLICIT LIMITATIONS 2026-12-09** after R-015…R-018 (see phase-03-report). Approval tokens, Trash-first execution and audit moved to a later phase after Q-016; estimate-vs-observed (±10 %) needs execution and is deferred |
| **04** Simulator Pool & Exclusive Leasing | Foreground `srmd`, Unix socket protocol v1 (v2 since 04-A), SQLite WAL store, sessions, leases/fences/TTL/heartbeat, FIFO queue, reconciliation/quarantine, recovery mode; mutations only in a test namespace with synthetic devices | `srm daemon status`, `pool/sessions/leases list`, `leases inspect/acquire/renew/release`, crash-recovery and multi-process tests | Concurrent clients: zero double grants; **daemon restart ends authority (D-051, revises "restart keeps leases")** and never makes a device available — implemented, conditionally approved; **Phase 04-A** security & concurrency remediation (F-01…F-15) **APPROVED FOR INDEPENDENT REVIEW** 2026-12-09 (see phase-04-a-report §17); Phase 04 FINAL APPROVED and 04-A CLOSED after the independent Codex review (C-001…C-003, `d5829ce`, D-078). Reset policies, warm pool and real managed devices moved to a later phase |
| **05** Resource Policy Engine & Build Coordinator | `PolicyKit`, admission decisions, hysteresis, fairness; workload coordinator (atomic admission, FIFO queue, lease/fence boundaries), protocol v3, fixture execution adapter | `srm policy status/evaluate`, `srm workloads …`, targeted tests, test-namespace demo | **APPROVED WITH EXPLICIT LIMITATIONS 2026-12-10 (D-084).** Limitations: no production-namespace mutations, real build orchestration and real simulator leasing not validated/activated, S-01 open, thresholds uncalibrated, no persistent workload history, no approval mechanism. Real `xcodebuild` wrapper, DerivedData policy and benchmarks B5/B6 are deferred (Q-037, S-1503, S-1506); "beats unmanaged" is not verified |
| **06** Native macOS Dashboard | SwiftUI app (Overview, Resources, Simulators, Storage, Workloads, Queue, Policies, Sessions, Settings, About) over the existing Unix socket (no XPC, D-086); explicit-action daemon launch and isolated demo mode (D-087); **app localization EN/TR with String Catalogs (D-045, D-088)** | `SRMApp` + `SRMAppCore`, `scripts/build-app.sh`, [docs/app.md](app.md) | **APPROVED WITH EXPLICIT LIMITATIONS 2026-12-10 (D-090)**; M3 completed, Alpha accepted (phase-06-report). Read-only by default; production mutations disabled; EN/TR completeness test green; no benchmark (M5) |
| **07** CLI, MCP & Agent Integration (M4-A + M4-B) | **M4-A:** `srm mcp` stdio server (MCP 2026-07-28 + handshake), `srm queue status`, agent configuration docs (D-091, D-092). **M4-B:** real workload and simulator activation. CLI human-readable EN/TR output localization (D-045; JSON/MCP stay English) remains open | [docs/mcp.md](mcp.md), [docs/agent-integration.md](agent-integration.md) | **M4-A COMPLETED 2026-12-10 (D-093)**: Claude Code verified as a real client; Codex and Cursor unverified. M4-B not started; the 4-agent zero-collision benchmark is not yet verified (M4-B/M5) |
| **08** Menu Bar & Notifications (M4-C) | `MenuBarExtra` over the shared app model (status icon normal/warning/critical/unavailable, compact display preference, read-only panel with resources and coordination counts, navigation), opt-in local notifications (UserNotifications; transition-based, dedup, cooldown, per-category preferences, safe navigation), Integrations page (S-1704), menu-bar-only lifecycle with explicit quit, **localized EN/TR (D-045)** (D-106–D-108) | `docs/phases/phase-08-report.md` | Idle footprint observed (window closed: ~0 % CPU, ~91 MB footprint); full budget verification in M5 |
| **09** Benchmarks & Production Hardening | Full benchmark suite, fuzzing of protocol, migration tests, docs | Benchmark report | All budgets met or documented |
| **10** Public Release & Homebrew | Public repo, MIT, GitHub releases, signed/notarized DMG and Homebrew cask, formula for CLI/daemon; no Mac App Store edition, no billing (D-089), **EN and TR README/public docs (D-045)** | v1.0 | Approved release checklist |
| **11** Onemsoft HQ Integration | Internal integration (scope TBD, Q-013) | — | Deferred until Onemsoft HQ is ready (D-132) |
| Future | Android emulator support | — | Out of scope for v1 |

## Phase 01 scope (as approved; delivered state in `docs/phases/phase-01-report.md`)

In scope: SPM package skeleton (Swift 6, strict concurrency), `SRMCore` models, `SimulatorKit` read-only inventory (`simctl list -j` parsing with recorded fixtures, runtimes incl. cryptex runtimes), FSEvents-based change detection prototype, read-only CLI (`devices`, `runtimes`, `doctor`), fixture test suite, and the spikes below. Delivered CLI: `status`, `devices list`, `runtimes list`, `resources snapshot` (`status` covers `doctor`); FSEvents prototype deferred (needs device changes).
Out of scope: daemon, SQLite store, IPC server, MCP server, GUI, any mutation of simulators or files.

| Spike | Question | Method (no new boots without separate approval) | Exit evidence |
|---|---|---|---|
| S-01 | Map UDID → `launchd_sim` tree reliably (R-006) | Inspect argv/paths of existing processes when a device is already booted by the user, or in an approved disposable boot; compare with `simctl list -j` `dataPath` | Mapping rule + confidence levels; failure cases listed |
| S-02 | `simctl` latency and FSEvents coverage | Time `simctl list -j` (read-only) ×20 at normal pressure; watch device-set dirs | Median/p90 latency; event coverage notes |
| S-03 | `proc_pid_rusage` access to simulator and app processes as same user | Read-only Swift prototype over existing processes | Readable fields; failures recorded as unknown |
| S-04 | Host-wide grouping (Claude, Codex, Cursor, Chrome, Brave) | Read-only process walk prototype | Grouping rules; confidence per group |
| S-05 | Pressure signals: sysctl level vs `DispatchSource`, startup behaviour, stale-snapshot detection | Read-only prototype, passive observation | Signal agreement; startup rule validated or revised |
| S-06 | Unix socket on-demand activation via LaunchAgent `Sockets` for Homebrew-style installs | Desk research + throwaway prototype **outside** the user's launchd (no agent installed without approval) | Feasible/not feasible |
| S-07 | Recorded parser fixtures | Capture read-only `vm_stat`, `iostat -c 2 -w 1`, `vm.swapusage`, `top -l 1 -stats pid,mem`, `ps` output on host; add to `benchmarks/tests/fixtures` | Parsers pass on recorded output |
| S-08 | DerivedData identity | Derive identities for existing worktrees read-only (no builds) | Identity rule stable across runs |

## Phase 02 differentiation checkpoint

Result (2026-12-09): **CONTINUE WITH REVISED POSITIONING** (D-035, `reviews/phase-02-differentiation-gate.md`), **approved by the PO on 2026-12-09** (Q-024 closed). Phase 02 itself: **APPROVED WITH EXPLICIT LIMITATIONS** (2026-12-09). Benchmark-based benefit evidence (B4/B6) is still outstanding because live benchmarks were not authorized.


Go on only if evidence shows at least one measurable benefit over existing open-source tools on the reference host, for example: pressure-driven admission avoids critical pressure where a static budget/load-average gate (Voltline simlease, manzanas) would admit; host-wide attribution explains WAIT decisions; overhead stays within budget. Otherwise recommend contribution (D-001).

Explicitly out of scope for v1: Android, cloud infrastructure, remote device farms, subscriptions, paid features.

Suggested re-ordering (for approval, D-009): ship a minimal `srm mcp` (lease + status tools only) together with Phase 05, before the dashboard (06). AI agents are the primary consumers of leases; waiting until Phase 07 delays real-world validation of the core value.
