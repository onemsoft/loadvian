# CLAUDE.md

Guidance for Claude Code working in this repository.

## Project state

**Current state (2026-12-10, D-131, D-132): LOADVIAN V1.0.0 — PUBLICLY RELEASED · DEVELOPMENT COMPLETE · COMMUNITY ADOPTION & FEEDBACK STAGE.** Initial public release date: 2026-12-10. No development milestone is open; do not create one or add features without a new Product Owner decision. The future backlog (`docs/product-backlog.md`, roadmap "Future Milestone Candidates") is preserved unchanged. M6 / Phase 11 Onemsoft HQ integration is deferred until HQ is ready (D-132). Production activation stays disabled on the reference Mac. **v1.1 cycle (2026-12-11, D-134):** M7-A Simulator Intelligence & Everyday Usability is committed locally on `v1.1/m7-a-simulator-intelligence` (`29dfe28`, closure fixes `49796ed`; `docs/phases/m7-a-report.md`, D-135); M7-B Storage Intelligence & Safe Cleanup is implemented on `v1.1/m7-b-storage-cleanup` and awaits PO acceptance (`docs/phases/m7-b-report.md`, `docs/storage-cleanup.md`, D-138–D-141, protocol v5); cleanup execution exists only behind the debug-only gate `LOADVIAN_DEV_CLEANUP_EXECUTION=1` and stays disabled for production until an independent Codex security review and explicit PO acceptance; never run a real cleanup on the PO's Mac; new decisions start at D-143; WidgetKit (S-1804) stays a v1.1 P1 candidate, not a release gate; no push, no release, no install over the production app. The history below is kept for context; where it says something is pending or not started, these paragraphs win.

Phase 00 (CONDITIONAL GO) and Phase 00-A (APPROVED) are done. Phase 01 (read-only Swift foundation, `srm` developer harness) was ACCEPTED by the Product Owner on 2026-12-09. Phase 02 (Resource Intelligence & SimSlim, GO 2026-12-09) was **APPROVED WITH EXPLICIT LIMITATIONS** on 2026-12-09 (`docs/phases/phase-02-report.md`); SimSlim installation (Q-005) was approved the same day. Phase 03 (Storage Intelligence & Safe Cleanup) was **APPROVED WITH EXPLICIT LIMITATIONS** on 2026-12-09 after corrections R-015…R-018 (`docs/phases/phase-03-report.md`). Phase 04 (Simulator Pool & Exclusive Leasing: foreground `srmd`, Unix socket IPC, SQLite, leases) is **FINAL APPROVED** and Phase 04-A is **CLOSED** after the independent Codex review (C-001…C-003 fixed, commit `d5829ce`, D-078). **Phase 05** (Resource Policy Engine & Build Coordinator: `PolicyKit`, in-memory `WorkloadCoordinator`, protocol v3, fixture execution only) was authorized (GO) and implemented on 2026-12-10 (`docs/phases/phase-05-report.md`, `docs/build-coordinator.md`); it was **APPROVED WITH EXPLICIT LIMITATIONS** on 2026-12-10 and **M2 is COMPLETED** (D-084). Workload mutations only in the test namespace; fixture commands only, never real builds of other projects. **M3 / Phase 06** (Native macOS App, Alpha) is GO (D-085) and was implemented on 2026-12-10 (`SRMApp` + `SRMAppCore`, `docs/app.md`, `docs/phases/phase-06-report.md`); it was **APPROVED WITH EXPLICIT LIMITATIONS** and **M3 is COMPLETED** (Alpha accepted, D-090). **M4 AI Agent Ecosystem is GO** (Beta): only **M4-A / Phase 07 CLI and MCP integration** is authorized; it was implemented on 2026-12-10 (`srm mcp`, `docs/mcp.md`, `docs/agent-integration.md`, `docs/phases/phase-07-report.md`) and is **COMPLETED** (D-093; Claude Code verified as a real client, Codex/Cursor unverified); **M4-A FINAL APPROVED and M4-B GO (D-094)**: M4-B / Phase 07 Real Resource Orchestration (production activation, trusted approvals, user-enrolled real simulators, real `xcodebuild` adapter, protocol v4, schema v3; `docs/production-activation.md`, `docs/phases/phase-07-b-report.md`) was **APPROVED WITH EXPLICIT LIMITATIONS** after a successful Chessaro generic-build pilot (D-100, commit `353a77d`; pilot findings fixed by D-101…D-103); production activation stays **disabled** on the reference Mac; no further real build, boot, enrollment or activation without Onur's approval; MCP coordination tools work only against a `--test-namespace` daemon unless the user activated production; never edit or enable client configurations (Claude Code, Codex, Cursor) without approval; **M4-B is FINAL APPROVED WITH EXPLICIT LIMITATIONS and M4-C / Phase 08 is GO (D-105)**; M4-C (menu bar extra, local notifications, Integrations page; `docs/app.md`, `docs/phases/phase-08-report.md`, D-106–D-108) was **APPROVED WITH EXPLICIT LIMITATIONS**; **M4 AI Agent Ecosystem is COMPLETED and the Beta release is accepted (D-109)**; do not start M5 without approval. Lease mutations only in the test namespace with `synthetic-` fixtures; no LaunchAgent installation, no simulator mutations, real devices stay unmanaged. No push, no further installs, no simulator create/boot/optimize/restore, no cleanup execution and no real-host detailed storage scan without separate approval. **Do not start a new phase without Onur's explicit approval.** Each phase ends with a Turkish report in `docs/phases/phase-NN-report.md` and stops at its acceptance gate. Phases are grouped into milestones M0–M6 (D-075, `docs/roadmap.md`); the current milestone is M4 AI Agent Ecosystem (Beta), M4 is completed (Beta accepted, D-109); the next milestone M5 Production & Public Release is not started. **Feature freeze (D-110):** no new feature development until the permanent brand identity (Q-001) is selected; the next work package is M5-A Brand & Product Identity (not started, needs approval); `docs/capability-inventory.md` is the M5 planning baseline. **M5-A Brand & Product Identity is GO (D-111):** product brand **Loadvian** by Onemsoft Labs (`loadvian.com`), provisionally selected, not legally cleared (Q-038). Spec `docs/brand-identity.md`, rename plan `docs/rename-plan.md` (D-112), release checklist `docs/release-identity-checklist.md`. Controlled rename implemented (D-115): CLI `loadvian`, daemon `loadviand`, bundle id `com.onemsoft.labs.loadvian`, MCP server `loadvian`, `Loadvian.app` (executable stays `SRMApp`), state `~/Library/Application Support/Loadvian/authority`, socket `$TMPDIR/loadvian/loadviand.sock`; the legacy `SimulatorResourceManager` folder is never read, migrated or deleted, and `loadviand` refuses to run beside a legacy `srmd`. Internal `SRM*` modules, IPC/MCP schemas and safety semantics stay stable. Midnight Teal visual direction (D-116); no final icon without PO design approval. M5-A controlled rename APPROVED (D-117 pragmatic legal scope: basic trademark screening only, never claim clearance). M5-C items recorded in `docs/release-plan.md`. Final visual identity APPROVED (D-118, `assets/brand/`, generator `scripts/brand/`); M5-A completed. **M5-B Premium Product Polish APPROVED WITH DOCUMENTED LIMITATIONS** (D-119 menu bar, D-120 WidgetKit → v1.1; product glossary in `docs/app.md`). **M5-C Production Readiness is GO**: release blockers, fresh-install safety, service lifecycle, reproducible overhead benchmarks, policy validation, Codex/Cursor checks, signing/notarization readiness (v1.0.0 target); no new features, no upload to Apple, no publishing, no push; production activation stays disabled; no M5-C commit before PO acceptance. **M5-C is COMPLETED WITH DOCUMENTED LIMITATIONS (D-127):** v1.0.0 signed (Developer ID V8UM4MK8DB), notarized and stapled DMG accepted; provenance in `docs/release-signing.md` (source `a9f9dd5`, SHA-256 `d8fbf6fa…cda31`); never rebuild, re-notarize or modify the accepted artifact without approval; open PO verification items: notifications, login startup, service startup/shutdown; Claude Code verified, Cursor partial, Codex unverified. **M5-D Public Release & Global Launch is COMPLETED and M5 is CLOSED (D-128–D-131, `docs/phases/m5-d-report.md`, `docs/phases/v1.0.0-release-closure-report.md`).** Public repository `onemsoft/loadvian` (MIT, copyright Onur Ömer Kırıcı, publisher Onemsoft Labs, D-129), GitHub Release `v1.0.0`, Homebrew cask `onemsoft/tap/loadvian` (public `onemsoft/homebrew-tap`; source copy `packaging/homebrew/Casks/loadvian.rb`), website https://loadvian.com/ (Netlify; separate private repository `loadvian-web`, deploy previews private); launch drafts in git-ignored `private/m5-d/`. Never change public release assets, the tag, DNS or Netlify configuration, and never post announcements without explicit approval. Contact info@onemsoft.com; coordination claims always limited to participating agents configured to use Loadvian.

## Pragmatic development principle (D-074, permanent, all phases)

- Fix confirmed critical defects with targeted regression tests; run only the tests affected by a change.
- No repeated full-suite runs, audits or benchmarks without a concrete reason; comprehensive benchmarks, stress and hardening belong to M5.
- Defer low-risk debt to `docs/product-backlog.md`; no extra remediation phases for minor issues; no coverage or test-count targets.
- Keep reports and docs concise.
- Never relax filesystem safety, exclusive leasing or authorization guarantees.
- Never present skipped tests as passed and never weaken a test to get a green result.

## Language

- Code, comments, technical docs, commit messages: **English**.
- Conversation with the developer and phase reports: **Turkish**.
- Product localization (D-045): English (primary/fallback) + Turkish. Keep user-facing strings in presentation layers; CLI commands, arguments, JSON keys, error codes, IPC and MCP schemas stay English.

## Hard safety rules (all phases unless a phase approval says otherwise)

- No `sudo`, no privileged helpers, no installing dependencies without approval.
- Never delete files, runtimes, caches or simulator devices; never `simctl erase/delete/shutdown` a device the tool did not create, unless explicitly approved for that exact device.
- Never kill or signal processes you did not start.
- Never boot additional simulators without approval; benchmarks use disposable `SRM-Bench-*` clones only.
- Never modify other projects, Xcode settings, `xcode-select`, or simulator configuration.
- Run external tools with argv arrays (`Process.executableURL` + `arguments`), never through a shell string.
- Bound every external command with a timeout; avoid recursive scans of `~/Library` while memory pressure ≥ WARN.
- Do not read credentials, environment secrets or unrelated personal files.

## Engineering conventions (from Phase 01)

- Swift 6, Swift Package Manager, strict concurrency. Apple silicon first; deployment target macOS 26+; only tested combinations may be called supported.
- One per-user daemon, SQLite WAL, one versioned Unix socket transport for every client. No TCP listener, no XPC until a decision-log entry justifies it.
- Observe other applications (browsers, editors, AI agents) but never terminate or signal them.
- Destructive features stay disabled until a trusted approval surface exists (docs/security-model.md).
- Run `benchmarks/tests/run_tests.sh` after changing benchmark scripts. Dependencies: none in Phase 01 (D-024); adding `swift-argument-parser` or anything else needs approval.
- Build/test with limited parallelism on the 16 GB host and check memory pressure first: `swift build -j 2`, `swift test -j 2 --parallel --num-workers 2`.
- External commands only through `KnownCommand` + `CommandRunner` (D-026); never `simctl bootstatus`.
- Keep `PolicyKit`, scheduler state machine and storage planner pure and unit-tested with recorded `simctl -j` fixtures.
- Memory = `phys_footprint`; never sum RSS.
- Distinguish logical / allocated / private / verified-reclaimed sizes; partial scan sums are never totals.
- Storage (Phase 03): fixed root allow-list only, no user-provided roots; open absolute paths with `O_NOFOLLOW_ANY` alone (with `O_NOFOLLOW` it is EINVAL on macOS 27.2); detailed scans only at normal pressure; plans are data with `executable: false`; no `storage apply/delete/purge`.
- Record every non-trivial decision in `docs/decision-log.md`; unresolved items in `docs/open-questions.md`.
- Label claims in docs as verified, assumption, proposal, or open.

## Useful read-only commands

```sh
xcrun simctl list devices -j
xcrun simctl list runtimes -j
xcrun simctl runtime list
sysctl kern.memorystatus_vm_pressure_level vm.swapusage
vm_stat
```
