# Developer CLI (`loadvian`, Phase 01–07)

`loadvian` (formerly `srm`, renamed by D-115) is the Loadvian command-line interface, today a **development harness**. It is built with
`swift build` and run from `.build/`; it is not installed globally and never starts a daemon (Phase 04 commands talk to a foreground `loadviand` you started yourself).

## Commands

| Command | Reads | Notes |
|---|---|---|
| `loadvian --help`, `loadvian --version` | — | |
| `loadvian status [--json]` | sysctl, `xcode-select -p`, `xcodebuild -version`, `simctl list -j` | Host, Xcode, simulator counts by state, pressure, swap |
| `loadvian recommendations [--socket path] [--json]` | two host samples, volume, one process scan when memory pressure is not normal, `simctl list -j`, runtime images, saved storage scan, AI tool versions, read-only service requests | M11. Recommendations with evidence and gaps (`resource-advisor.md`). Never starts a scan or changes anything; works without the service |
| `loadvian devices list [--json]` | `simctl list -j` | Sorted by runtime identifier, name, UDID |
| `loadvian runtimes list [--json]` | `simctl list -j` | Sorted by platform, numeric version |
| `loadvian resources snapshot [--json]` | sysctl, `host_statistics64`, volume resource values, `getloadavg` | Single shot; no "available memory" figure |
| `loadvian resources watch [--interval s] [--count n \| --duration s] [--attribution] [--json]` | host sample each tick; process table every 10 s with `--attribution` | Phase 02. Bounded (default 10 samples); NDJSON with `--json` (one envelope per tick, then a summary envelope); Ctrl-C exits 130 |
| `loadvian host top [--interval s] [--limit n] [--json]` | libproc (two scans), host snapshot | Phase 02. `data.host` (not attributed) and `data.attribution` (exclusive groups) are separate |
| `loadvian devices resources [--interval s] [--json]` | `simctl list -j`, libproc | Phase 02. Booted devices only; never boots anything |
| `loadvian providers list [--json]` | provider detection | Phase 02 |
| `loadvian providers simslim status [--catalog] [--json]` | `simslim --version` (+ `profiles --json`, `doctor --list --json` with `--catalog`) from fixed absolute locations | Phase 02. Not installed / incompatible are answers (exit 0), not failures |
| `loadvian storage summary [--json]` | allow-listed roots (existence, top-level counts), `simctl list -j`, `simctl runtime list -j`, volume capacity, process names | Phase 03. Lightweight/minimal by pressure; never scans recursively |
| `loadvian storage scan [--category c]… [--max-duration s] [--max-entries n] [--json]` | bounded recursive scan of allow-listed roots | Phase 03. **Normal pressure only**, otherwise `unsafe_conditions` (exit 75); progress on stderr |
| `loadvian storage devices [--json]` | as summary | Phase 03. Per-device storage, protection, runtime |
| `loadvian storage runtimes [--json]` | as summary | Phase 03. Runtime images counted once, dependent devices, always protected |
| `loadvian storage plan [--category c]… [--max-duration s] [--max-entries n] [--json]` | as scan (normal pressure) or summary | Phase 03. Dry-run plan, `executable: false`; under non-normal pressure falls back to the lightweight inventory (exit 1) |
| `loadvian storage ai providers\|scan [--provider p]… [--save [--socket path \| --test-namespace --state-dir d]]` | normal pressure (scan) | M8-B/M8-C. Metadata-only AI storage inventory; every item protected; see `docs/ai-workspace-intelligence.md` §12–13 |
| `loadvian storage ai review [--provider p]… [--older-than N] [--max-duration s] [--max-entries n] [--json]` | normal pressure, one scan per host (D-190) | M8-D. Read-only review: per-scope disposition (`verified_cleanup_candidate`, `review_required`, `protected`, `unknown`), exact age threshold (default 90, 1–3650), runtime builds, provider presence, workspace findings. Changes nothing (§14) |
| `loadvian storage ai plan [same options] [--json]` | normal pressure | M8-D. Non-executable preview of verified candidates only (`executable: false`, `executionCapability: disabled`, 15-min expiry). No apply/force command exists. Optional `--test-namespace --state-dir` only loads the project registry |
| `loadvian storage ai history\|growth\|age\|projects list\|register\|unregister`, `history reset --confirm` (without `--confirm` it only prints how many measurements would be deleted and what stays) | — | M8-C/M8-F.2A (D-204). By default through the running service (protocol 6, `--socket path` to override); `--test-namespace --state-dir d` uses an isolated store offline instead. Explicit "service not running" / "incompatible service" errors; registered roots are never printed. JSON of `history`, `growth` and `age` carries `measurementOrigin` (`provenance` `client_reported_validated` from the service, absent offline; `measuredBy: client`; `serviceMeasured: false`, D-212). |
| `loadvian daemon status [--socket p] [--json]` | `loadviand` over the Unix socket | Phase 04. Mode (normal/recovery), namespace, epoch, store statistics, connections, clock, process metrics. Daemon not running → exit 69 |
| `loadvian pool list [--socket p] [--json]` | `loadviand` | Phase 04. Managed (synthetic) devices with effective availability; real devices as `unmanaged` observations |
| `loadvian sessions list [--state s] [--limit n] [--socket p] [--json]` | `loadviand` | Phase 04. Never shows token hashes |
| `loadvian leases list [--state s] [--limit n] [--socket p] [--json]`, `loadvian leases inspect <lease-id>` | `loadviand` | Phase 04. Lease, fence, audit trail |
| `loadvian leases acquire (--pool p \| --device id) --project x --session-file f [--ttl s] [--wait] [--wait-seconds s]`, `loadvian leases renew <lease-id> --fence f --session-file f [--ttl s]`, `loadvian leases release <lease-id> --fence f --session-file f` | `loadviand` (**test namespace only**; `--production` targets the default namespace, refused unless the user activated the `simulators` scope, D-104) | Phase 04/04-A. The session credential lives in a private file (`--session-file`, created 0600 with exclusive create and no-follow on the first acquire; refused if not an own regular 0600 file, or if the parent is group/other-writable). The token is never printed and never read from argv or environment (D-067). Fence `ns:instance:epoch:generation:device` (protocol v2). Exit 2 refused, 75 retryable, 69 not test namespace / recovery, 64 invalid or unsafe credential file |
| `loadvian leases validate <lease-id> --fence f --session-file f` | `loadviand` | Phase 04-A. Exit 0 only while the lease is ACTIVE and the fence belongs to the running authority instance; 2 otherwise (grace, expired, ended, stale fence) |
| `loadvian policy status [--json]`, `loadvian policy evaluate --category c --project x [--build-identity b] [--lease-id l --fence f] [--json]` | `loadviand` (protocol v3) | Phase 05. Read-only; `evaluate` is a dry run that reserves nothing. Categories `build`, `test`, `simulator_dependent`, `simulator_independent` |
| `loadvian workloads list [--json]`, `loadvian workloads inspect <workload-id>` | `loadviand` | Phase 05. State, queue position, last evaluation with reason codes |
| `loadvian queue status [--limit n] [--socket p] [--json]` | `loadviand` (protocol v3) | M4-A. Read-only: queued workloads in FIFO admission order with positions and last reasons (`workloads.list` with state `queued`) |
| `loadvian optimize profiles\|status <UDID>\|preview <UDID> --profile balanced\|maximum [--keep id,…]` `[--socket p] [--json]` | `loadviand` (protocol v7) for status and preview | M9. Read-only; see [simslim-integration.md](simslim-integration.md) §10 |
| `loadvian optimize eligibility` `[--socket p] [--json]` | `xcrun simctl list`, `loadviand` | M12. Read-only; for which simulators a preview is possible, and why not for the others |
| `loadvian optimize downgrade-check` `[--json]` | `loadviand` (protocol v7) | M9-R1. Read-only; what must be recovered or restored before an older version is used. Non-zero exit status when something is open |
| `loadvian optimize apply <UDID> --profile … [--keep id,…]`, `loadvian optimize restore <UDID>`, `loadvian optimize recover <UDID>` | `loadviand` (protocol v7), `xcrun simctl` | M9. `apply` stops services until the next restart of one simulator, `restore` waits up to 10 minutes for the user to restart it and verifies the new start, each after a typed code on an interactive terminal (no `--yes`); `recover` changes no simulator. Exit 0 verified, 1 partial/uncertain, 2 refused or not applied, 75 try later |
| `loadvian cleanup inventory\|plan\|preview <folder>\|history\|verify <id>` `[--test-home d] [--socket p] [--json]` | normal pressure for the first three, `loadviand` for running builds | M10. Read-only; see [storage-cleanup.md](storage-cleanup.md) §10 |
| `loadvian cleanup goal <size>\|recommended` `[--test-home d] [--socket p] [--json]` | as above | D-295. Smart Optimize plan for a size such as `10GB` or `500MB` (decimal): picks with reason and cost, and why the rest stays. Read-only |
| `loadvian cleanup run <folder>`, `finish <id>`, `acknowledge <id>`, `recover` | the running `loadviand` of the same installation (D-304); with `--test-home d --socket p` an isolated one, development build | M10. Permanently deletes one project's build output, or what an interruption left, after a typed code on an interactive terminal; `recover` deletes nothing. Exit 0 only for a complete, recorded and confirmed result |
| `… --test-home d --pilot-folder <folder>` with `preview`, `run`, `history`, `verify`, `recover`, `finish` | isolated `loadviand` of the test home, development build | D-296. Exactly one folder of the user's own DerivedData; everything else is refused. Changes need the installed service to be stopped: `production_service_running`, `production_service_unknown` (D-297). A real folder needs the PO's approval |
| `… --test-home d --pilot-cache <swiftpm\|npm\|yarn\|composer\|pip\|uv>` with `preview`, `run`, `history`, `verify`, `recover` | as above | D-407 (M19). Exactly one package cache of the user's own home; only this cache is read. Development builds only |
| `loadvian cleanup prune [--all]` | as above | D-292. Removes Loadvian's lists of approved files that no open cleanup needs, with `--all` the history too, after a typed code. Never touches the user's files |
| `loadvian cleanup plan\|preview\|run <swiftpm\|npm\|yarn\|composer\|pip\|uv>` | as `cleanup preview` and `cleanup run` | D-401 (M19). A package cache instead of a project folder. On the user's own files `run` works for `composer` and `swiftpm` (D-417); the other tools are refused with `not_eligible` (`awaiting_validation`) outside a marked test home |
| `loadvian discover <folder>… [--duplicates] [--json]` | normal pressure | D-403 (M19). Dependency folders, large files, old packages, unused projects and build data without a project in the named folders. `--duplicates` also reads file contents. Changes nothing |
| `loadvian map [folder…] [--last] [--goal <size>] [--json]` | normal pressure, `xcrun simctl`; `--last` works at any pressure | D-426, D-427 (M21), D-445. `--last` shows the last look with its date and starts no scan. What the volume is used for, with what was not measured as its own rows, and with `--goal` the recovery plan. Changes nothing |
| `loadvian artifacts <folder>… [--json]` | normal pressure | D-430, D-431 (M21). Build output inside projects with what speaks against removing it, git worktrees with what speaks against giving them back and git's own command (D-449), marked build copies. Changes nothing |
| `loadvian artifacts --remove <folder>`, `--finish <id>`, `--leftovers` `[--socket p] [--test-home d] [--json]` | `loadviand`, normal pressure | D-436 (M21). Deletes one approved folder, or what an interrupted removal left, after a typed confirmation. Kinds: SwiftPM, Xcode (D-438, D-439); another kind answers `not_released`. `--leftovers` only reads. Development builds also know `--trial-project <folder>` |
| `loadvian maintenance shut-down <UDID>` | `xcrun simctl`, `loadviand` | D-448, D-457. Without `--execute` it only shows what speaks against it; with it, one idle simulator after a typed code |
| `loadvian maintenance reset <UDID>`, `loadvian maintenance remove-runtime <image id>` `[--execute] [--socket p] [--json]` | `xcrun simctl`, `loadviand` | D-429 (M21). Shows what would happen and what speaks against it. `--execute` does it after a typed confirmation (D-438), only beside the production service; with an isolated one a development build accepts only its disposable objects |
| `loadvian mcp [--socket p] [--enable-coordination]`, `loadvian mcp --print-config claude-code\|codex\|cursor`, `loadvian mcp --list-tools` | stdio | M4-A. MCP server for AI agents, see [mcp.md](mcp.md) and [agent-integration.md](agent-integration.md); stdout carries only MCP messages; `--print-config` never edits client files |
| `loadvian workloads submit\|start\|complete\|cancel …`, `loadvian workloads run --category c --project x --fixture succeed\|fail\|sleep [--session-file f] [--wait-seconds s]` | `loadviand` (**test namespace only**) | Phase 05. `submit --until-admitted --wait-seconds s` returns only when the work is admitted (exit 0) or the wait is over (exit 2, the queued entry is cancelled); without it `submit` answers at once with a place in the queue (V-4017). `run` = submit → wait → start → fixed fixture command → complete; no user command, path or argv is accepted. Without `--session-file` the session is bound to the connection. Exit 0 completed; 2 when refused, not admitted within the wait (the queued entry is cancelled) or the fixture failed; 75 retryable |

Options are bounded numbers only (`--interval` 0.5–3600, `--count` 1–10000, `--duration` 1–86400, `--limit` 1–100, `--max-duration` 1–600, `--max-entries` 1000–5000000) or validated category identifiers (`--category`, see `storage-intelligence.md`), and are rejected on commands where they mean nothing. Detailed scans (`storage scan|plan`, `storage ai scan|review|plan`) and the app share one per-user scan admission lock (M8-E, D-190): while another Loadvian process scans, the command is refused with `unsafe_conditions` (context reason `scan_busy_other_process`, exit 75) and never waits. No provider or storage mutation command exists (`storage apply/delete/purge/force-clean` are deliberately absent). No command accepts a path, a command or a device identifier from the user; nothing typed on the
command line can become a subprocess argument.

## JSON envelope (`schemaVersion` 1, D-028)

```json
{
  "command": "devices list",
  "data": { "...": "command specific" },
  "errors": [ { "code": "partial_data", "message": "...", "context": {} } ],
  "generatedAt": "2026-12-09T15:30:00Z",
  "ok": true,
  "schemaVersion": 1,
  "tool": "loadvian",
  "toolVersion": "0.3.0-dev+phase03"
}
```

- Exactly one JSON document on stdout; keys sorted; no ANSI escapes. `data` is omitted on failure.
- Errors are also printed to stderr as `loadvian: error: <code>: <message>`.
- Every measurement is `{ "value", "unit", "source", "validity", "derivation", "detail"? }`;
  `value` is absent when `validity` is not `valid`. Unknown is never reported as zero.
- Unrecognized simctl states/codes are preserved verbatim (forward compatibility).

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Completed with partial data (see `errors` / `isPartial`) |
| 2 | Refused by the daemon (see the error code) |
| 3 | `loadvian build run`: xcodebuild failed (non-zero exit or signal); Loadvian acknowledged the completion |
| 4 | `loadvian build run`: Loadvian did not record the completion (coordination failure); the workload stays accounted |
| 64 | Usage error |
| 65 | Malformed, empty or truncated source data |
| 69 | Xcode / simctl / CoreSimulator service unavailable |
| 70 | Internal error |
| 75 | Timed out (bounded command), or `unsafe_conditions` (detailed storage scan refused because memory pressure is not normal or another Loadvian process is scanning, D-190); `loadvian build run`: completion pending (build or related processes still running or uncertain) |
| 130 | Cancelled (SIGINT) |

## Side effects to be aware of

`xcrun simctl list` talks to CoreSimulatorService; if the service is not running, launchd may start it
on demand. It does not boot any device. `simctl bootstatus` is deliberately never used (it can boot a
shutdown device).
