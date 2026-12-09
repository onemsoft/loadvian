# Phase 02 Competitive Differentiation Checkpoint (D-001)

Date: 2026-12-09 · Inputs: `competitive-analysis.md` §9, Phase 02 implementation and test results, phase-02 report.
Rule applied: compare **implemented** capabilities only; planned features are listed separately and carry no weight.

## 1. Question

Does an independent native product still have a defensible reason to exist after Phase 02, or should we continue with revised positioning, pivot (for example contribute upstream), or stop?

## 2. Evidence

| Finding | Source | Weight |
|---|---|---|
| Ramback (MIT, Swift, CLI + MCP + closed menu bar app) already ships host-wide dev-stack attribution incl. coding agents and simulators, phys_footprint, one row per process, pressure/swap display, and stop/free actions | ramback-cli `7c9861f` README + Detectors.swift [V] | High: removes "host-wide attribution" as a differentiator |
| Mac Memory Monitor pauses idle Claude Code to save RAM | announcement only [R] | Low–medium: market signal that agent RAM is a felt pain |
| No verified project combines pressure-**dynamics** admission (swap-out rate, transitions, validity-aware) with simulator/build coordination for parallel agents, and refuses to terminate user processes | competitive-analysis §6, §9.3 | Medium-high: still the open gap |
| Leasing projects use static budgets (Voltline), load average (manzanas) or pressure level (SimLease, no license) | Phase 00 verification [V] | Medium |
| Our implemented layer is measurably stricter: explicit validity/confidence, missing ≠ 0, rate discontinuities, PID-reuse-safe CPU deltas, shared services separated | Phase 02 tests | Medium: quality, not a product by itself |
| Our agent attribution is weaker than Ramback's without reading `node` argv (Q-021) | host-attribution §7 | Medium (fixable with PO decision) |
| SimSlim remains the only daemon-slimming tool; integrating it as an optional, read-only-by-default provider adds value without duplication | simslim-integration §6 | Medium |

## 3. Options

| Option | For | Against |
|---|---|---|
| CONTINUE (unchanged positioning) | Work so far is solid | Headline "host-wide resource intelligence" now collides with Ramback |
| **CONTINUE WITH REVISED POSITIONING** | Keeps the unoccupied gap (admission/coordination), reuses Phase 01–02 foundation, honest about overlap | Value is still unproven until admission + leasing exist (Phase 03–05) |
| PIVOT (contribute to Voltline simlease or Ramback) | Lower effort, faster reach | Voltline: static budget design, no measurement layer; Ramback: reactive stop/free philosophy conflicts with "never terminate"; both would need deep redesign upstream |
| NO-GO | Saves effort | Discards a still-open gap that matches the PO's own daily pain (WARN pressure, 90 %+ swap all day) |

## 4. Verdict: **CONTINUE WITH REVISED POSITIONING**

Revised positioning (proposal for PO approval):

> A local, native **admission and coordination layer** for AI-assisted iOS development: it decides *whether and when* agents may boot simulators and start builds, based on trustworthy, validity-aware memory-pressure dynamics, and never kills the developer's processes. Host attribution is supporting evidence, not the product.

Consequences:

1. De-emphasize "host-wide resource intelligence" as a headline; keep it as an internal capability and as explanation ("why was this request deferred?").
2. Prioritize Phase 03+ work on admission decisions (dry-run mode first), simulator leasing and build slots; measurement work only where admission needs it (validated thresholds, Q-019/Q-023).
3. Keep "observe, never terminate" as an explicit safety differentiator versus Ramback-style tools.
4. Decide Q-021 (read `node` argv for agent attribution) — needed to attribute requests to agents with high confidence.
5. Re-check at the end of Phase 05 with the same implemented-only rule; a PIVOT is reconsidered if admission does not show a measurable benefit in the approved benchmark (B6).

## 5. Planned features (not weighed)

Admission controller, fenced leases, build slots/DerivedData policy, storage intelligence, MCP, SwiftUI dashboard/menu bar.
