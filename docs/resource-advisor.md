# Resource Advisor (M11, D-259–D-263)

Answers, from data Loadvian already has: what slows this Mac down, what uses its space, what can be optimized, what could be cleaned up, and what can be done now. It is local and deterministic: no model, network, telemetry, new service or background scan. A recommendation carries no authority; approval, holds and the execution gates stay in the workflow it opens.

## Parts

| Part | Role |
|---|---|
| `AdvisorKit` | Pure engine: `AdvisorEngine.evaluate(AdvisorInput) -> AdvisorReport`. No I/O, no clock, no state |
| `AdvisorFacts.swift` | Small facts with their observation time, reduced once from existing results (inventory, review, AI report) |
| `SRMCLI/Recommendations.swift` | Maps service answers to facts; `loadvian recommendations` |
| `SRMApp/AppModel+Advisor.swift` | Feeds the engine from the app's own readings; Recommendations page and Overview summary |

MCP serves the same report as `get_recommendations` (M12, D-270). Saved AI storage measurements reach every surface as `AIHistorySummary` (D-269).

## Recommendation

`id` (`<rule>` or `<rule>:<scope>`, stable), `rule`, `category`, `priority`, `confidence`, `observedAt`, `evidence`, `benefit`, `limitations`, `action`, `subjects` (at most 5, with the real `subjectCount`), `includes`.

- **Evidence kinds:** `measured`, `reported` (by simctl), `estimate`, `unknown`. Unknown is never 0.
- **Benefit:** a number only as the upper bound of a scan. No memory or speed gain is ever predicted; there is no health score.
- **Action availability:** `available`, `review_only` (can be opened, Loadvian does not carry it out) or `blocked`, with reasons. The app disables blocked actions.

## Rules

| Category | Rules |
|---|---|
| memory, cpu | pressure warning/critical; lasting swap-out; lasting CPU load; one app that keeps a core busy for 5 minutes (D-451) |
| workloads | service recovery, waiting work with its reason, open approvals, locked devices |
| simulators | several running, seems idle, optimization possible (verified runtime, not reserved), interrupted optimization, unavailable, not started for 90 days, runtime without a simulator |
| storage, cleanup | low disk (leads to the dated plan when there is no fresh scan, D-445), the place that grew most since an older map, large DerivedData, old items, cleanup candidates (`potentiallyEligible` of the existing review only), unfinished cleanup |
| ai_storage | size, project share, growth between comparable measurements, old artifacts: never a cleanup action. Temporary work of Claude Code: leads to the search for build output (D-450) |
| compatibility | AI tool versions, runtimes of running simulators (only when SimSlim is installed) |

Pressure, swap, CPU and free-disk limits are those of `PolicyConfiguration`. The others (10 GB large, 1 GB notable, 90 days, 3 readings over 10 s) only decide what is worth mentioning; they are chosen, not calibrated.

## Freshness, duplicates, bounds

- Limits: host 90 s, service 120 s, volume and processes 5 min, simulators 15 min, storage scan 6 h, AI measurement 7 days. Older or future-dated data becomes a **gap**, never a recommendation. Without a current host reading or a known pressure the report is `insufficient`, never `healthy`.
- **Partial service data:** a request to the service that fails leaves only its own part unknown (`service_partial`); it is never an empty list or zero, and an older answer is not used instead. Without reservations, managed devices and running work it is unknown whether a simulator can be optimized (`optimization_unknown`), an available cleanup action is blocked, and old or unavailable simulators are not proposed. The app and the CLI use the same mapping.
- **Limited lists:** a full page of workloads or leases is not a complete inventory. Active and waiting work come from the policy status, which counts all of it; without that count and with a full page they are unknown. A full page of active leases is unknown too. Open requests come from the count in `production.status`.
- **Unused runtimes** must be confirmed by the current, complete device list: still installed and not used by any simulator in it. A simulator without a named runtime, or an incomplete or old list, gives no runtime recommendation.
- One recommendation per cause (memory, CPU, disk, AI size): the most urgent stays, takes over the evidence and limits of the others and names them in `includes`.
- At most 20 recommendations; the rest is counted in `omitted`.
- The app evaluates at most every 5 s and only while the Overview or Recommendations page is visible. Scan results are reduced once per scan.

## Seems idle (S-3109)

`simulators.seems_idle` names a running simulator only when all of this is known and true: no reservation, no running work, not managed, not pinned, at least 3 gap-free process readings of the same start over at least 2 minutes, each below 5 % of one core, and no `xcodebuild` or XCTest process on the Mac during any of them (the app's scan does not read which simulator such a run uses, so any run starts the series over). The readings come from the process list that the Resources and Recommendations pages take anyway; a gap above 90 s, a restart or a reading without a value starts over. An open app that waits for the user looks the same, so the text never says "unused", and Loadvian does not shut anything down. The limits are chosen, not calibrated. The CLI takes too few readings and never shows it.

## Known limits

- The CLI takes two readings one second apart, so a CPU or swap statement there has low confidence. It does not know the app's pinned simulators.
- Whether a simulator can be optimized is confirmed only by the optimization workflow itself; before that the confidence is medium.
- The order of programs by memory is called "among measurable processes" as soon as the memory of one process could not be read or assigned; without special rights that is the normal case.
- The largest program is measured while the Resources or Recommendations page is open, and by the CLI only when memory pressure is not normal. The Overview summary may not know it yet.
