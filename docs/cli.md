# Developer CLI (`srm`, Phase 01–07)

`srm` is a temporary name (Q-001) for a **read-only development harness**. It is built with
`swift build` and run from `.build/`; it is not installed globally and never starts a daemon (Phase 04 commands talk to a foreground `srmd` you started yourself).

## Commands

| Command | Reads | Notes |
|---|---|---|
| `srm --help`, `srm --version` | — | |
| `srm status [--json]` | sysctl, `xcode-select -p`, `xcodebuild -version`, `simctl list -j` | Host, Xcode, simulator counts by state, pressure, swap |
| `srm devices list [--json]` | `simctl list -j` | Sorted by runtime identifier, name, UDID |
| `srm runtimes list [--json]` | `simctl list -j` | Sorted by platform, numeric version |
| `srm resources snapshot [--json]` | sysctl, `host_statistics64`, volume resource values, `getloadavg` | Single shot; no "available memory" figure |
| `srm resources watch [--interval s] [--count n \| --duration s] [--attribution] [--json]` | host sample each tick; process table every 10 s with `--attribution` | Phase 02. Bounded (default 10 samples); NDJSON with `--json` (one envelope per tick, then a summary envelope); Ctrl-C exits 130 |
| `srm host top [--interval s] [--limit n] [--json]` | libproc (two scans), host snapshot | Phase 02. `data.host` (not attributed) and `data.attribution` (exclusive groups) are separate |
| `srm devices resources [--interval s] [--json]` | `simctl list -j`, libproc | Phase 02. Booted devices only; never boots anything |
| `srm providers list [--json]` | provider detection | Phase 02 |
| `srm providers simslim status [--catalog] [--json]` | `simslim --version` (+ `profiles --json`, `doctor --list --json` with `--catalog`) from fixed absolute locations | Phase 02. Not installed / incompatible are answers (exit 0), not failures |
| `srm storage summary [--json]` | allow-listed roots (existence, top-level counts), `simctl list -j`, `simctl runtime list -j`, volume capacity, process names | Phase 03. Lightweight/minimal by pressure; never scans recursively |
| `srm storage scan [--category c]… [--max-duration s] [--max-entries n] [--json]` | bounded recursive scan of allow-listed roots | Phase 03. **Normal pressure only**, otherwise `unsafe_conditions` (exit 75); progress on stderr |
| `srm storage devices [--json]` | as summary | Phase 03. Per-device storage, protection, runtime |
| `srm storage runtimes [--json]` | as summary | Phase 03. Runtime images counted once, dependent devices, always protected |
| `srm storage plan [--category c]… [--max-duration s] [--max-entries n] [--json]` | as scan (normal pressure) or summary | Phase 03. Dry-run plan, `executable: false`; under non-normal pressure falls back to the lightweight inventory (exit 1) |
| `srm daemon status [--socket p] [--json]` | `srmd` over the Unix socket | Phase 04. Mode (normal/recovery), namespace, epoch, store statistics, connections, clock, process metrics. Daemon not running → exit 69 |
| `srm pool list [--socket p] [--json]` | `srmd` | Phase 04. Managed (synthetic) devices with effective availability; real devices as `unmanaged` observations |
| `srm sessions list [--state s] [--limit n] [--socket p] [--json]` | `srmd` | Phase 04. Never shows token hashes |
| `srm leases list [--state s] [--limit n] [--socket p] [--json]`, `srm leases inspect <lease-id>` | `srmd` | Phase 04. Lease, fence, audit trail |
| `srm leases acquire (--pool p \| --device id) --project x --session-file f [--ttl s] [--wait] [--wait-seconds s]`, `srm leases renew <lease-id> --fence f --session-file f [--ttl s]`, `srm leases release <lease-id> --fence f --session-file f` | `srmd` (**test namespace only**; `--production` targets the default namespace, refused unless the user activated the `simulators` scope, D-104) | Phase 04/04-A. The session credential lives in a private file (`--session-file`, created 0600 with exclusive create and no-follow on the first acquire; refused if not an own regular 0600 file, or if the parent is group/other-writable). The token is never printed and never read from argv or environment (D-067). Fence `ns:instance:epoch:generation:device` (protocol v2). Exit 2 refused, 75 retryable, 69 not test namespace / recovery, 64 invalid or unsafe credential file |
| `srm leases validate <lease-id> --fence f --session-file f` | `srmd` | Phase 04-A. Exit 0 only while the lease is ACTIVE and the fence belongs to the running authority instance; 2 otherwise (grace, expired, ended, stale fence) |
| `srm policy status [--json]`, `srm policy evaluate --category c --project x [--build-identity b] [--lease-id l --fence f] [--json]` | `srmd` (protocol v3) | Phase 05. Read-only; `evaluate` is a dry run that reserves nothing. Categories `build`, `test`, `simulator_dependent`, `simulator_independent` |
| `srm workloads list [--json]`, `srm workloads inspect <workload-id>` | `srmd` | Phase 05. State, queue position, last evaluation with reason codes |
| `srm queue status [--limit n] [--socket p] [--json]` | `srmd` (protocol v3) | M4-A. Read-only: queued workloads in FIFO admission order with positions and last reasons (`workloads.list` with state `queued`) |
| `srm mcp [--socket p] [--enable-coordination]`, `srm mcp --print-config claude-code\|codex\|cursor`, `srm mcp --list-tools` | stdio | M4-A. MCP server for AI agents, see [mcp.md](mcp.md) and [agent-integration.md](agent-integration.md); stdout carries only MCP messages; `--print-config` never edits client files |
| `srm workloads submit\|start\|complete\|cancel …`, `srm workloads run --category c --project x --fixture succeed\|fail\|sleep [--session-file f] [--wait-seconds s]` | `srmd` (**test namespace only**) | Phase 05. `run` = submit → wait → start → fixed fixture command → complete; no user command, path or argv is accepted. Without `--session-file` the session is bound to the connection. Exit 0 completed; 2 when refused, not admitted within the wait (the queued entry is cancelled) or the fixture failed; 75 retryable |

Options are bounded numbers only (`--interval` 0.5–3600, `--count` 1–10000, `--duration` 1–86400, `--limit` 1–100, `--max-duration` 1–600, `--max-entries` 1000–5000000) or validated category identifiers (`--category`, see `storage-intelligence.md`), and are rejected on commands where they mean nothing. No provider or storage mutation command exists (`storage apply/delete/purge/force-clean` are deliberately absent). No command accepts a path, a command or a device identifier from the user; nothing typed on the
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
  "tool": "srm",
  "toolVersion": "0.3.0-dev+phase03"
}
```

- Exactly one JSON document on stdout; keys sorted; no ANSI escapes. `data` is omitted on failure.
- Errors are also printed to stderr as `srm: error: <code>: <message>`.
- Every measurement is `{ "value", "unit", "source", "validity", "derivation", "detail"? }`;
  `value` is absent when `validity` is not `valid`. Unknown is never reported as zero.
- Unrecognized simctl states/codes are preserved verbatim (forward compatibility).

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Completed with partial data (see `errors` / `isPartial`) |
| 2 | Refused by the daemon (see the error code) |
| 3 | `srm build run`: xcodebuild failed (non-zero exit or signal); SRM acknowledged the completion |
| 4 | `srm build run`: SRM did not record the completion (coordination failure); the workload stays accounted |
| 64 | Usage error |
| 65 | Malformed, empty or truncated source data |
| 69 | Xcode / simctl / CoreSimulator service unavailable |
| 70 | Internal error |
| 75 | Timed out (bounded command), or `unsafe_conditions` (detailed storage scan refused because memory pressure is not normal); `srm build run`: completion pending (build or related processes still running or uncertain) |
| 130 | Cancelled (SIGINT) |

## Side effects to be aware of

`xcrun simctl list` talks to CoreSimulatorService; if the service is not running, launchd may start it
on demand. It does not boot any device. `simctl bootstatus` is deliberately never used (it can boot a
shutdown device).
