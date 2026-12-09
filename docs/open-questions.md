# Open Questions

| ID | Question | Owner | Needed by |
|---|---|---|---|
| Q-001 | Permanent brand name (affects binary names `srm`/`srmd`, bundle IDs, Homebrew names). Check trademark/name collisions (e.g. "SRM" is generic) | Onur | Phase 01 start (bundle ID) |
| Q-002 | ~~Build new vs contribute~~ — answered: independent product, checkpoint at end of Phase 02 | — | Closed 2026-12-09 |
| Q-003 | ~~Minimum macOS / Xcode~~ — direction: macOS 26+ deployment target, Xcode 26/27 compatibility target (D-014) | — | Closed 2026-12-09 |
| Q-004 | ~~Apple silicon or Intel~~ — Apple silicon first (D-014) | — | Closed 2026-12-09 |
| Q-005 | Approve installing SimSlim (Homebrew tap) on the reference Mac for Phase 02 measurements? | Onur | Phase 02 |
| Q-006 | Approve a low-load measurement window (B0 storage sizes; B1–B3 with disposable clones)? Under what app conditions (reboot, close browsers/Cursor)? | Onur | Benchmark step |
| Q-007 | Exact mapping from simulator UDID to its `launchd_sim` process tree using public data only | Engineering spike | Phase 01 |
| Q-008 | Is `kern.memorystatus_vm_pressure_level` stable on macOS 27; behaviour of `DispatchSource` memory pressure events under swap saturation | Spike | Phase 02 |
| Q-009 | Launchd socket activation for a Unix socket when installed via Homebrew (no app bundle) | Spike | Phase 04 |
| Q-010 | Official Swift MCP SDK: license, transports, maturity (D-006) | Research | Phase 05/07 |
| Q-011 | Which neutral open-source sample app for public benchmarks? (Onemsoft projects only later, with approval — D-023) | Onur / engineering | Benchmark step |
| Q-012 | Code signing identity / Apple Developer account for notarization | Onur | Phase 10 |
| Q-013 | Scope of "Onemsoft HQ Integration" (Phase 11) | Onur | Phase 10 |
| Q-014 | ~~Surface non-simulator consumers?~~ — yes, Host-wide Resource Intelligence (D-022), observation only | — | Closed 2026-12-09 |
| Q-015 | How can macOS 26 be tested when the only host runs macOS 27? (second Mac, VM on Apple silicon, CI runner) | Onur | Before claiming macOS 26 support |
| Q-016 | Trusted approval surface: is a GUI confirmation enough, or is a TTY prompt acceptable before Phase 06? Destructive features stay disabled until decided (D-017) | Onur | Phase 03 |
| Q-017 | Public, supported way to resolve the "responsible application" of helper processes (Chrome/Cursor helpers) on macOS 26/27 | Spike S-04 | Phase 02 |
| Q-018 | Exact reconciliation bound and quarantine resolution UX (how long to wait for leftover xcodebuild/XCTest before quarantining) | Engineering | Phase 04 |
| Q-019 | Thresholds (`swapWarn`, `swapCritical`, cooldown, snapshot age, max wait) — all unvalidated hypotheses | Benchmarks | Phase 02/05 |
| Q-020 | Approval and timing for mode A (controlled baseline: reboot, minimal apps) and mode B (real-world) measurement windows | Onur | Before any live benchmark |
