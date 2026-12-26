# Product Vision

Product: **Loadvian** — "The resource manager for AI-powered development." (provisionally selected 2026-12-10, D-111; formerly the working title Simulator Resource Manager; see [brand-identity.md](brand-identity.md)). Organization: Onemsoft Labs. License (proposed): MIT. Platform: macOS 26+, Apple silicon first.
Status: Phase 00-A revision (host-wide scope clarification).

## Problem (observed at Onemsoft)

Parallel iOS development with several AI coding agents (Claude Code, Codex, Cursor) on one Mac leads to too many booted iPhone/iPad simulators, overlapping `xcodebuild` runs, memory pressure, heavy swap and growing developer storage. On the reference MacBook Pro M4 / 16 GB the machine was already at memory-pressure WARN with 95 % swap used **before any simulator was booted** [V: `host-environment.md`]. In that snapshot the largest consumers were Electron/Chromium applications (Claude desktop, Cursor, Chrome, Brave), not simulators.

## Vision

A native, local-first resource orchestrator that lets several AI agents and humans share one Mac's memory, CPU, simulators and build capacity **predictably**. It shows honestly what is consuming the machine, admits new simulator and build work only when the machine can afford it, hands out simulators under exclusive leases, and explains developer storage with safe, previewed actions.

It is **not** another generic simulator leasing tool and not a cache cleaner.

## Product capabilities

| Capability | Summary |
|---|---|
| **Host-wide Resource Intelligence** | Observes the whole host: Claude Code and related processes, Codex, Cursor, Chrome, Brave, other high-memory applications, managed and unmanaged simulators, managed and unmanaged Xcode builds, XCTest clones, kernel memory pressure, compression and swap activity. Attributes memory/CPU to applications and simulators where reliable, with confidence levels |
| Resource-aware orchestration | Admission control (ALLOW / REUSE / WAIT / DEFER / DENY / REQUEST_USER_APPROVAL) driven primarily by kernel memory pressure and swap-out rate |
| Simulator coordination | Fenced exclusive leases, pools, reconciliation and quarantine, warm reuse |
| Build coordination | Managed build slots and per-project/worktree DerivedData identities for builds launched through the tool |
| Storage intelligence | Logical / allocated / APFS-private / estimated / observed measurements; previews; protected categories |
| Optimization provider | SimSlim as an optional external provider for lightweight dev profiles |
| Native integration | One daemon shared by CLI, MCP (Claude Code, Codex, Cursor), SwiftUI app and menu bar |

### Host-wide Resource Intelligence rules

- **Observe and attribute; never act on unrelated processes.** The product never terminates, suspends or signals browsers, editors, AI agents or any process it did not start.
- Per-application numbers are **attributed sums** of `phys_footprint`, labelled as such. They do not add up exactly to host memory usage (shared, compressed and swapped pages, GPU and kernel memory). Host totals come from host counters.
- Missing or unreadable attribution is shown as unknown, never as zero.
- The value for the user: understanding *why* admission says WAIT (for example "pressure is WARN; Chrome helpers account for 6.1 GB attributed; no managed simulators running").

## Languages (D-045, approved 2026-12-09)

The product speaks English and Turkish. English is the primary and fallback language; the app follows the macOS preferred language and offers System Default / English / Turkish. Machine interfaces (CLI commands and arguments, JSON keys, error codes, IPC and MCP schemas) stay English so scripts and agents behave the same in every locale. Public documentation ships in English and Turkish at release. No external translation service is used. Localized: UI labels, notifications, warnings, confirmation dialogs, accessibility labels, user-facing errors and CLI human-readable text; numbers, dates, durations and sizes follow the user's locale.

## Target users

1. Individual iOS developers running 2–6 AI agent sessions on a 16–36 GB Apple silicon Mac.
2. Small teams/agencies (like Onemsoft) with several concurrent app projects.
3. Agent tool builders who need a reliable, resource-aware "give me a simulator / build slot" primitive via CLI or MCP.

## Non-goals (initial product)

Android emulators, cloud/remote device farms, multi-Mac federation, UI automation (tap/stream), subscriptions or paid features, telemetry, root helpers, terminating user processes, controlling builds or simulators launched outside the integration boundary.

## Success criteria (to be measured, Phase 09)

- With the default policy, managed work never pushes a 16 GB Mac from normal into sustained critical pressure in the controlled benchmarks.
- Zero double grants and zero collisions among managed clients in a 4-agent benchmark.
- Tool overhead within the performance budget (`benchmark-plan.md` §1).
- Storage estimates bracket the observed free-space change for approved permanent deletions.

## Positioning and checkpoint

At least six open-source projects shipped simulator leasing for AI agents in late 2026 (`competitive-analysis.md`). Uniqueness is **not claimed**. The bet is that host-wide resource intelligence, pressure-driven admission and native coordination give measurable benefits. The Phase 02 differentiation checkpoint tests this with evidence; if the benefit is not measurable, contributing to an existing MIT project is the fallback (D-001).

## Positioning since 1.6.0 (D-443, 2026-12-26)

**Native macOS resource and simulator management for developers.** Named are only verified capabilities: simulator management and optimization, storage intelligence, safe developer cleanup, resource monitoring, AI workspace awareness. Not claimed: all-in-one, a guaranteed number of gigabytes, a general speed-up. The all-in-one positioning is postponed. Strategy after 1.6.0: first usability and reliability (1.6.1), then more real recovery of disk and memory (1.7.0); both are directions, not approvals.
