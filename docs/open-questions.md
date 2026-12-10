# Open Questions

| ID | Question | Owner | Needed by |
|---|---|---|---|
| Q-001 | **Pending.** Permanent brand name (affects binary names `srm`/`srmd`, bundle IDs, Homebrew names). Check trademark/name collisions (e.g. "SRM" is generic) | Onur | Phase 01 start (bundle ID) |
| Q-002 | ~~Build new vs contribute~~ — answered: independent product, checkpoint at end of Phase 02 | — | Closed 2026-12-09 |
| Q-003 | ~~Minimum macOS / Xcode~~ — direction: macOS 26+ deployment target, Xcode 26/27 compatibility target (D-014) | — | Closed 2026-12-09 |
| Q-004 | ~~Apple silicon or Intel~~ — Apple silicon first (D-014) | — | Closed 2026-12-09 |
| Q-005 | ~~Approve installing SimSlim?~~ — **APPROVED** 2026-12-09 (bottle only, `HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install mobai-app/tap/simslim`; source build or Go needs separate approval). Result: simslim-integration §7 | — | Closed 2026-12-09 |
| Q-006 | Approve a low-load measurement window (B0 storage sizes; B1–B3 with disposable clones)? Under what app conditions (reboot, close browsers/Cursor)? | Onur | Benchmark step |
| Q-007 | (S-01: **passive only** — validate when the PO happens to have a simulator booted; no boot authorized in Phase 03) Exact mapping from simulator UDID to its `launchd_sim` process tree using public data only — implemented in Phase 02 with `partial` confidence (corroborated by SimSlim and Ramback sources) but still **not live-verified**: needs a moment when the PO has a simulator booted, or one approved disposable boot | Onur | Phase 03 |
| Q-008 | Is `kern.memorystatus_vm_pressure_level` stable on macOS 27 (S-05: readable, level 2, 27 µs); `DispatchSource` gives no initial event (D-027); behaviour under repeated transitions still unobserved | Spike | Phase 02 |
| Q-009 | Launchd socket activation for a Unix socket when installed via Homebrew (no app bundle) — S-06 desk evidence positive; prototype needs approval to load a LaunchAgent | Onur / spike | Phase 04 |
| Q-010 | Official Swift MCP SDK: license, transports, maturity (D-006) | Research | Phase 05/07 |
| Q-011 | Which neutral open-source sample app for public benchmarks? (Onemsoft projects only later, with approval — D-023) | Onur / engineering | Benchmark step |
| Q-012 | Code signing identity / Apple Developer account for notarization | Onur | Phase 10 |
| Q-013 | Scope of "Onemsoft HQ Integration" (Phase 11) | Onur | Phase 10 |
| Q-014 | ~~Surface non-simulator consumers?~~ — yes, Host-wide Resource Intelligence (D-022), observation only | — | Closed 2026-12-09 |
| Q-015 | How can macOS 26 be tested when the only host runs macOS 27? (second Mac, VM on Apple silicon, CI runner) | Onur | Before claiming macOS 26 support |
| Q-016 | Trusted approval surface: is a GUI confirmation enough? A TTY confirmation alone is **not approved** (Phase 01 brief). Destructive features stay disabled and no authorization tokens are implemented until decided (D-017). **Still unresolved after Phase 03**: Phase 03 only produces non-executable plans (D-044) | Onur | Before any cleanup execution (Phase 04+) |
| Q-017 | ~~Responsible application of helpers~~ — Phase 02 uses enclosing-bundle + verified ancestry (host-attribution §3); no private API needed. Reopen only if a helper escapes both | — | Closed 2026-12-09 |
| Q-018 | Exact reconciliation bound and quarantine resolution UX (how long to wait for leftover xcodebuild/XCTest before quarantining) | Engineering | Phase 04 |
| Q-019 | Thresholds (`swapWarn`, `swapCritical`, cooldown, snapshot age, max wait) — all unvalidated hypotheses | Benchmarks | Phase 02/05 |
| Q-020 | Approval and timing for mode A (controlled baseline: reboot, minimal apps) and mode B (real-world) measurement windows | Onur | Before any live benchmark |
| Q-021 | **Deferred** (Phase 03 brief: do not read process arguments; storage activity detection uses process names only, so any Xcode/xcodebuild activity protects all DerivedData). (More pressing after Phase 02: Ramback attributes agents via argv) May the tool read process arguments of same-user `node`/interpreter processes to attribute CLI agents (Claude Code, Codex CLI, MCP servers)? S-04: 27 `node` processes (≈2.15 GB) are unattributable by path. Alternative: ancestry only (parent app/terminal), lower confidence | Onur | Phase 02 |
| Q-022 | Add `swift-argument-parser` (D-002) or keep the hand-written parser (D-024)? Fetching it is an install | Onur | Phase 04 (CLI growth) |
| Q-023 | **Pending.** Repeat S-02 at **normal** pressure (×20) for a real median/p90; Phase 01 only got n=3 under WARN | Onur (low-load window) | Phase 02 |
| Q-024 | ~~Approve the revised positioning (D-035)?~~ — **APPROVED** 2026-12-09: CONTINUE WITH REVISED POSITIONING | — | Closed 2026-12-09 |
| Q-025 | **Pending.** Authorize the live benchmark package B4-lite and compatibility verification (benchmark-plan §8)? Requires Q-005 and a normal-pressure window | Onur | Phase 03 |
| Q-026 | Authorize a detailed real-host storage measurement window (`srm storage scan` / `storage plan` at **normal** pressure, read-only, bounded by `--max-duration`/`--max-entries`)? Phase 03 live verification was lightweight only because pressure stayed WARN | Onur | Phase 03 acceptance or later |
| Q-027 | Validate the DerivedData hash algorithm against Xcode 27 on more projects (Phase 03 live check covered only the projects present on the reference Mac) | Engineering | Phase 05 (DerivedData policy) |
| Q-028 | Should a future storage executor support permanent deletion at all, or only Trash moves plus `simctl delete` for product-owned devices? | Onur | With Q-016 |
| Q-029 | How should an **unreadable** authority store be handled? Phase 04 preserves it and documents a manual move-aside; should a future `srmd recover --archive` move it aside (never delete) with explicit confirmation? | Onur + security review | Phase 05 |
| Q-030 | **Constrained by Phase 04-A (D-067):** tokens are no longer accepted from the environment or argv and are never printed; the CLI keeps them in a private 0600 credential file; session lifetime is bounded (12 h). **PO preference (D-076): connection-bound sessions for future MCP clients**; final rule for the app and the CLI still open (backlog S-1404). A credential file is not a hostile same-user boundary | Security review (Codex) | Phase 05/07 |
| Q-031 | LaunchAgent installation / auto-start for `srmd` (excluded from Phase 04) — when and with which approval flow? | Onur | Before Phase 07 (MCP) |
| Q-032 | Retention for ended sessions/leases (audit is capped at 10,000; ended rows are kept). **Phase 04-A: strategy documented (state-store §7, proposal: keep 30 days and at least the last 100 rows per device, never rows referenced by a live lease/session/quarantine); no pruning implemented; implementation deferred to M5 by the PO (D-076)** | Onur + engineering | M5 (backlog S-1401) |
| Q-033 | Production quarantine resolution needs a trusted approval surface (depends on Q-016) — until then production devices can never leave quarantine | Onur | With Q-016 |
| Q-034 | S-01 (UDID → workload attribution on a booted device) is **still open** after Phase 04-A; the production workload probe stays `UnverifiedWorkloadProbe`, so production devices always quarantine after a lease. When is a booted-device window authorized? | Onur | Before real managed devices |
| Q-035 | Production activation of workload coordination (default namespace): needs Q-034 (S-01 attribution) for simulator work, Q-031 (LaunchAgent) for an always-on authority, and a decision on calibrated policy thresholds (M5 benchmarks B5/B6). Until then workload mutations stay test-namespace only (D-083) | Onur | Before M4 (MCP build slot) |
| Q-036 | Approval surface for `request_user_approval` (warning-pressure simulator work): which UI (M3 dashboard / menu bar) and what scope (single request, time-boxed)? Depends on Q-016 | Onur | M3 |
| Q-037 | First real execution adapter (`xcodebuild` with managed `-derivedDataPath`/leased `-destination`): which project may it be validated on, and with which approval? Real builds of Chessaro, HayırMatik or other projects remain unauthorized | Onur | M3/M4 |
