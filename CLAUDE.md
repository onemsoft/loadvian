# CLAUDE.md

Guidance for Claude Code working in this repository.

## Project state

Phase 00 (CONDITIONAL GO) and Phase 00-A (APPROVED) are done. Phase 01 (read-only Swift foundation, `srm` developer harness) was ACCEPTED by the Product Owner on 2026-12-09. Phase 02 (Resource Intelligence & SimSlim, GO 2026-12-09) was **APPROVED WITH EXPLICIT LIMITATIONS** on 2026-12-09 (`docs/phases/phase-02-report.md`); SimSlim installation (Q-005) was approved the same day; Phase 03 is not started and needs its own brief; no push, no further installs, no simulator create/boot/optimize/restore without separate approval. **Do not start a new phase without Onur's explicit approval.** Each phase ends with a Turkish report in `docs/phases/phase-NN-report.md` and stops at its acceptance gate.

## Language

- Code, comments, technical docs, commit messages: **English**.
- Conversation with the developer and phase reports: **Turkish**.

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
- Distinguish logical / allocated / private / verified-reclaimed sizes.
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
