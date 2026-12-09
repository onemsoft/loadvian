# Decision Log

Format: ID · date · status (Proposed / Approved / Rejected / Superseded) · decision · evidence · alternatives.
Phase 00 entries were reviewed by Artlim (ChatGPT) on 2026-12-09; status updated in Phase 00-A. "Accepted (direction)" means the Product Owner set the direction; implementation details remain hypotheses until validated.

| ID | Date | Status | Decision | Evidence | Alternatives |
|---|---|---|---|---|---|
| D-001 | 2026-12-09 | Accepted (direction), checkpoint at end of Phase 02 | Build a new native product **conditionally**, but re-evaluate after Phase 02 against contributing to Voltline simlease (Swift, MIT) | Gaps in competitive-analysis §6; no project combines pressure-aware admission + storage + native GUI + MCP; SimLease (closest) has no license | Contribute only; fork manzanas (Apache-2.0, Go); stop |
| D-002 | 2026-12-09 | Accepted (direction) | Swift 6 + SPM, minimal deps (`swift-argument-parser` only) | Swift 6.4.2 on host [V]; Voltline proves dep-free Swift CLI feasible [V] | Go (ecosystem of peers), Rust |
| D-003 | 2026-12-09 | Superseded by D-013 | Per-user LaunchAgent daemon as single writer; SQLite WAL state; Unix socket JSON protocol; XPC for app | technical-feasibility §3; simvalet/SimLease use the same pattern [V] | SQLite-only no daemon; TCP/HTTP (rejected) |
| D-004 | 2026-12-09 | Proposed | Memory metric = `phys_footprint` via `proc_pid_rusage`; never RSS sums | SimSlim docs; host capture shows RSS undercounts [V] | `top` parsing, RSS |
| D-005 | 2026-12-09 | Superseded by D-015 | Admission on kernel pressure level + swap-out rate with hysteresis, not static budgets | resource-policy §4–5; host swap 95 % at idle CPU shows usage ≠ pressure [V] | Load-average gates (manzanas), static budget (Voltline) |
| D-006 | 2026-12-09 | Open | MCP: official Swift SDK vs in-house stdio JSON-RPC | Needs SDK license/maturity check | — |
| D-007 | 2026-12-09 | Accepted (direction) | SimSlim as optional external CLI provider with version gate; never `watch`; never on user-owned devices | simslim-integration §3–4 | Vendor SimSlim code; reimplement slimming |
| D-008 | 2026-12-09 | Open | Benchmark conditions on reference host (reboot + minimal apps vs current state) | host-environment §5 | — |
| D-009 | 2026-12-09 | Proposed | Pull a minimal MCP (lease/status) forward into Phase 05 | roadmap | Keep original order |
| D-010 | 2026-12-09 | Rejected by review (R-007), superseded by D-016 | Default DerivedData shared; isolation opt-in per lease | SimLease solo overhead 48.7 s vs 7.3 s [V: README] | Always isolate |
| D-011 | 2026-12-09 | Proposed | No SIGSTOP parking in v1 | RAM, not CPU, is the binding constraint on the 16 GB host [V] | Adopt manzanas-style parking |
| D-012 | 2026-12-09 | Superseded by D-017/D-018 | Cleanup executes Trash-first, plan-hash approval tokens, MCP cannot execute destructive ops | storage-safety, security-model | Direct delete |
| D-013 | 2026-12-09 | Proposed (direction from review R-009) | One versioned Unix domain socket transport for all initial clients (CLI, MCP, app, menu bar); protocol defined independently of transport; XPC deferred until a concrete requirement | architecture §6, technical-feasibility §3 | Unix socket + XPC |
| D-014 | 2026-12-09 | Proposed (direction from Product Owner) | Apple silicon first; deployment target macOS 26+; Xcode 26/27 as compatibility **target**; supported = tested combinations only | architecture §2 | Intel support; macOS 27-only |
| D-015 | 2026-12-09 | Proposed (R-003, R-014) | Admission by request kind; hard gates (health, validity, snapshot age/unknown pressure, device certainty, critical pressure, disk floor, hard limits) before reuse; kernel pressure primary, swap-out rate secondary, free memory and swap occupancy informational; no starvation-escape boots | resource-policy §2–7 | Phase 00 order (reuse first) |
| D-016 | 2026-12-09 | Proposed (R-007) | DerivedData per stable build identity (project/worktree + scheme + configuration class) in a managed root; exclusive per-identity build lock; per-agent isolation opt-in | resource-policy §10.1 | Shared default; always per-agent |
| D-017 | 2026-12-09 | Proposed (R-005) | Destructive operations only via single-use approval tokens from a trusted approval surface; never via MCP or non-interactive CLI; disabled until that surface exists | security-model §2 | Tokens obtainable by any same-user client |
| D-018 | 2026-12-09 | Proposed (R-008, R-010) | Five storage measurement fields; Trash never counted as reclaimed; the tool never empties Trash; simctl operations labelled irreversible | storage-safety §1–2 | — |
| D-019 | 2026-12-09 | Proposed (R-004) | Integrity failure → preserve files, degraded mode (observe-only, admission suspended), quarantine managed devices, explicit recovery; append-only ownership journal | architecture §5 | Auto-rebuild and resume |
| D-020 | 2026-12-09 | Proposed (R-013) | Lease lifecycle separate from device availability; `reconciling` and `quarantined` states; nothing reassigned/erased/shut down while workload uncertain | simulator-leasing §2 | Release on expiry |
| D-021 | 2026-12-09 | Proposed (R-001, R-012) | Benchmarks create fresh disposable devices from explicit device type + runtime; cloning only from approved templates; ownership by journal (exact UDID + attributes), never by name prefix | benchmark-plan §5 | Clone arbitrary devices |
| D-022 | 2026-12-09 | Proposed (scope) | Host-wide Resource Intelligence is an explicit capability; observe and attribute only, never terminate unrelated processes; attributed sums ≠ host usage | product-vision | Simulator-only scope |
| D-023 | 2026-12-09 | Proposed | Public benchmarks use a neutral sample app; Onemsoft projects only with explicit approval | benchmark-plan §2 | — |
