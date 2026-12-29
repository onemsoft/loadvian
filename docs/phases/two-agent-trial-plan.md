# Trial with two real agents (V-4017, D-452)

Status: **run on 2026-12-29, benefit not proven** (`docs/phases/v1.6.0-sprint-validation-report.md` §1). Differences from the plan: Claude Code ran as a subagent and used the CLI, because its command was signed out; every run started only when the policy was no longer constrained. It starts two AI agents on this Mac, uses their quota and lets them talk to a Loadvian service, so it needs the Product Owner's approval. Synthetic clients do not count as this trial.

## Question

Does Loadvian make two agents that build at the same time finish with less memory pressure, without costing more time than it saves? If not, the integration is not extended.

## Setup

| Part | Choice |
|---|---|
| Agents | Claude Code (`claude -p`, 2.1.358 is installed). Second agent: Codex. The `codex` command is not on the path of the reference Mac (checked 2026-12-26); if the PO does not provide it, a second separate Claude Code session is used and the report says "two sessions of one agent", not "two agents" |
| Project | Two copies of one Swift package in an own folder of the trial, no private project |
| Task | Same for both: a small change, then a clean build and the tests of one module |
| Service | `loadviand` from this source with `--test-namespace --state-dir <trial folder>`. The installed service and its data are not used |
| Connection | MCP configuration given for the one session on the command line. No client configuration is changed |
| Rights | Only build, test and edit inside its own copy. No cleanup, simulator or approval tool |

## Runs

A: both agents at once, without Loadvian. B: both at once, with the rules of `docs/templates/`. Three pairs in the order A B, B A, A B, with a pause until pressure is normal and the swap rate is zero. About 10 minutes for a run, about 1.5 hours in all. Other work on the Mac stays as it is and is written down.

## Measured

| Value | Source |
|---|---|
| Seconds in which both builds run | start and end of the compiler processes, sampled every second |
| Seconds at pressure warning and critical | `benchmarks/scripts/sample_host.sh` |
| Memory written to swap | swap-out counter of the same file |
| Time until both are done | wall clock |
| Failed builds | exit codes |
| Builds that bypass the queue | compiler processes without an admitted workload in `list_workloads` at that time |
| Proof of use | workload records of the isolated service, one for each build |

## Result

- **Proven benefit:** in B no overlap of admitted builds in all three runs, less time under pressure in at least two pairs, total time at most 15 % longer, no additional failed build.
- **Not proven:** everything else, also a single run without a record of its use. A bypassed build is counted and named, never explained away.
- Three pairs on one Mac are a check for this Mac, not a general statement.

## Stop

Critical pressure for more than 60 seconds, less than 20 GB of free space, any action outside the two copies, or the PO's word. Only processes that the trial started are ended.
