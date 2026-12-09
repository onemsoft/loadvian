# AGENTS.md

Instructions for any AI coding agent (Codex, Cursor, Claude Code, others) working in this repository. `CLAUDE.md` contains the same rules; if they ever differ, the stricter rule applies.

1. **Phase gates.** The project is developed in approved phases (`docs/roadmap.md`). Work only within the currently approved phase. Phase 01 was accepted on 2026-12-09; Phase 02 (Resource Intelligence & SimSlim, read-only measurement foundation) was APPROVED WITH EXPLICIT LIMITATIONS on 2026-12-09; Phase 03 (Storage Intelligence & Safe Cleanup, read-only) was APPROVED WITH EXPLICIT LIMITATIONS on 2026-12-09; Phase 04 (Simulator Pool & Exclusive Leasing) is implemented and awaits acceptance: foreground `srmd` only (no LaunchAgent), lease mutations only in the test namespace with `synthetic-` fixtures, no simulator mutations, no cleanup executor, no push without approval. Do not start Phase 05 without approval.
2. **Languages.** English for code and documentation; Turkish for developer-facing reports. Product localization (D-045): English + Turkish; keep user-facing text in presentation layers; never localize CLI commands, JSON keys, error codes, IPC/MCP schemas.
3. **Safety.** No sudo; no dependency installs without approval; no deletion of files, simulators, runtimes or caches; no process termination; no extra simulators without approval; no edits outside this repository.
4. **Shell safety.** No `sh -c` with interpolated input. Validate UDIDs (`^[0-9A-F-]{36}$`) and bundle IDs before use.
5. **Evidence.** Do not invent benchmark numbers. Mark statements as verified / assumption / proposal / open.
6. **Simulators in tests.** Unit tests must not boot simulators. Integration tests that do are opt-in and use disposable devices named `SRM-Bench-*` or `SRM-Test-*`.
7. **When using simulators on this machine while the product is not yet available:** pick one device, pass `-destination 'id=<UDID>'` explicitly, shut down only devices you booted, and keep at most one simulator booted on the 16 GB reference Mac.
8. **Unrelated processes.** Never terminate, suspend or signal browsers, editors, AI agents or any process you did not start.
9. **Benchmark scripts.** Run `benchmarks/tests/run_tests.sh` after changes. Never run `scenario_single_sim.sh` or `recover_benchmarks.sh --i-approve` without explicit approval.
