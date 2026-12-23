# MCP Server (`loadvian mcp`, M4-A / Phase 07)

Status: **M4-A completed** 2026-12-10 (D-093). Protocol behaviour verified by `SRMMCPTests`; real-client compatibility: see the matrix in [agent-integration.md](agent-integration.md). 17 read-only tools, 7 more with `--enable-coordination`.

`loadvian mcp` is a local [Model Context Protocol](https://modelcontextprotocol.io) server for AI coding agents. It is part of the `loadvian` binary: native Swift, no Node.js/Python runtime, no dependencies, no HTTP or other network listener, no telemetry, no root. It runs only while a client keeps its stdin open.

## 1. Architecture

```
agent (Claude Code / Codex / Cursor / …)
   │  stdio, newline-delimited JSON-RPC 2.0
   ▼
loadvian mcp ── read-only tools ──► existing CLI commands in-process (same code, same JSON as `loadvian … --json`)
   │                               │ host: sysctl/Mach, `simctl list -j`, storage summary (no recursive scan)
   │                               └ daemon reads: Unix socket (protocol v3)
   └── coordination tools ───► one persistent daemon connection with a connection-bound session
                                 │
                                 ▼
                               loadviand  (the only coordination authority: policy, admission, queue, leases)
```

- **No second authority** (D-091). The server keeps no coordination state; every decision, reservation and lease comes from `loadviand`. Host measurements are the existing CLI collectors; nothing new is measured or derived.
- **Concise by default.** Measurements are reduced to `{value, unit, validity}` (unknown stays unknown, never zero); timestamps to wall-clock strings; lists are bounded (`limit`). `verbose: true` adds secondary detail where offered. Results above 256 KiB are refused (`response_too_large`).
- **No inventories.** No tool returns process listings or file/directory listings; the storage tool reports category totals and counts only.

## 2. Protocol (verified against modelcontextprotocol.io, 2026-12-10)

| Aspect | Behaviour |
|---|---|
| Transport | stdio; one JSON-RPC message per line, UTF-8, no embedded newlines; stdout carries only MCP messages; the server exits on stdin EOF. Lines over 1 MiB are rejected unparsed (`-32600`). JSON-RPC batches are rejected (`-32600`) |
| **2026-07-28** (current) | Stateless: every request carries `_meta["io.modelcontextprotocol/protocolVersion"]` and `_meta["io.modelcontextprotocol/clientCapabilities"]`. `server/discover` returns `supportedVersions`, `capabilities`, `instructions`, `ttlMs`, `cacheScope`. Results carry `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]`; `tools/list` carries `ttlMs` (300 000) and `cacheScope: "private"` |
| Handshake (2025-11-25, 2025-06-18, 2025-03-26) | `initialize` echoes a supported version or answers `2025-11-25`; `notifications/initialized` is accepted; afterwards requests without `_meta` are served; `ping` answers `{}` |
| Capabilities | `tools` only (`listChanged: false`). No resources, prompts, sampling, elicitation, logging or tasks |
| Errors | parse `-32700`; invalid request/batch `-32600`; unknown method `-32601`; unknown tool, missing `_meta`, bad cursor or bad `params` `-32602`; unsupported `_meta` version `-32022` with `data.supported` and `data.requested` |
| Tool errors | `isError: true` with `structuredContent.error = {code, message, retryable, hint?, context?}` (arguments are validated before any handler runs; unknown arguments are rejected) |
| Results | `structuredContent` (object, `ok: true/false`) plus the same JSON as one text block |

## 3. Tools

Read-only tools (always listed; annotations `readOnlyHint: true`, `destructiveHint: false`, `openWorldHint: false`):

| Tool | Source | Arguments |
|---|---|---|
| `get_host_status` | `loadvian status` + `resources snapshot` (+ 1 s `resources watch` for rates) | `include_rates` (default true), `verbose` |
| `get_storage_summary` | `loadvian storage summary` (lightweight; category totals and counts only) | `verbose` |
| `plan_storage_recovery` | `loadvian cleanup plan` (bounded DerivedData scan, refused under memory pressure): class, reasons and upper bounds per folder, no paths. No tool can approve or remove anything (M10, D-246) | `limit` |
| `get_provider_status` | `loadvian providers list` | – |
| `get_recommendations` | `loadvian recommendations` (M12): the same report as the app; starts no scan | – |
| `get_ai_workspace` | The AI Workspace engine (M12). `tools`: installed AI tools and storage compatibility; `storage` and `cleanup`: one bounded metadata scan (≤ 40 s, normal pressure only, reused for 10 minutes); `growth` and `projects`: totals of the saved measurements from the service (`ai_history.summary`). No paths, file names or contents; `executable` is always `false` | `view`*, `limit` (1–100, 20) |
| `get_optimization_eligibility` | `loadvian optimize eligibility` (M12): obstacles per simulator; runs nothing in a simulator | `limit` (1–200, 50) |
| `list_simulators` | `loadvian devices list` (+ `runtimes list`) | `state`, `runtime`, `limit` (1–200, 50), `include_runtimes` |
| `get_daemon_status` | `loadvian daemon status` + this server's own session state | – |
| `list_managed_devices` | `loadvian pool list` | – |
| `list_leases` | `loadvian leases list` (+ `sessions list`) | `state`, `device_id`, `limit` (1–100, 20), `include_sessions` |
| `get_policy_status` | `loadvian policy status` | `verbose` |
| `evaluate_workload` | `loadvian policy evaluate` (dry run, reserves nothing) | `category`*, `project`*, `build_identity` |
| `list_workloads` | `loadvian workloads list` / `inspect` | `workload_id`, `state`, `limit` |
| `get_queue_status` | `loadvian queue status` | `limit` |
| `get_production_status` | `production.status` (M4-B) | – |
| `list_approvals` | `approval.list` (M4-B) | `state`, `limit` |

Memory pressure, swap occupancy/activity and CPU utilization are consolidated into `get_host_status` (D-092).

Coordination tools (listed only with `loadvian mcp --enable-coordination`; against a `--test-namespace` daemon, or since M4-B against the default namespace **only when the user activated production**, docs/production-activation.md):

| Tool | Daemon methods | Notes |
|---|---|---|
| `manage_session` (`open`/`status`/`close`) | `daemon.hello`, `session.open` (bound), `session.close` | Refused with `production_mutations_disabled` unless the daemon runs `--test-namespace`; one session per server process |
| `submit_workload` | `workload.submit` | Atomic evaluate + reserve (`admitted`), queue (`wait_seconds` > 0) or `rejected`; result carries `guidance` |
| `update_workload` (`start`/`complete`/`cancel`) | `workload.start/complete/cancel` | `complete` needs `outcome` |
| `manage_lease` (`acquire`/`renew`/`release`/`validate`) | `lease.*` | Synthetic or user-enrolled devices; returns the compact `fenceToken`; decide on `current.authorized` |
| `request_approval` (M4-B) | `approval.request` | Creates a **pending** request only (`authorize_project`, `admit_workload`, `boot_device`, `shutdown_device`, `enroll_device`, `resolve_quarantine`); the user decides in the app or the interactive CLI. There is no decide tool |
| `manage_device` (M4-B) | `device.power` | `boot`/`shutdown` of a leased, enrolled device with a granted single-use approval; runs `xcrun simctl boot|shutdown <UDID>` (argv) and reports the result |
| `run_build` (M4-B) | `workload.submit/start/attach/complete` | Coordinated `xcodebuild` of an authorized project (fixed argv, managed DerivedData); `workload_id` continues a queued build; completion is reported in the background, and an unreported build stays accounted by the daemon |

**Sessions and credentials.** The session is opened with `bindToConnection: true` on the server's own daemon connection. The token returned by `session.open` is dropped immediately: it is never stored, logged, printed or returned (a bound session needs no resume). A heartbeat every ≤ 10 s keeps the connection inside the daemon's 30 s idle limit. If the agent exits, stdin closes and the server closes the session; if the process or the daemon dies, the daemon ends the session (`holder_lost`) and releases its reservations and leases. A broken connection is reported as `session_lost`, never silently replaced.

**Error codes of the service states (M12).** `daemon_not_running`, `service_outdated` (an older Loadvian; nothing was sent to it), `service_refused_client` (not the `loadvian` next to the running service), `service_unavailable` (recovery or store problem). Each carries a `hint`.

## 4. Safety boundaries

The advisory tools (`get_recommendations`, `get_ai_workspace`, `get_optimization_eligibility`) can only read. Removing something, optimizing a simulator or approving either is possible only for the user, in the app or an interactive terminal.

No tool runs an arbitrary command or script; only `run_build` (fixed `xcodebuild` argv for an authorized project) and `manage_device` (`simctl boot|shutdown` of an approved UDID) execute anything, and only `run_build` accepts a path (an absolute `.xcodeproj`/`.xcworkspace`, validated by the daemon); identifiers are constrained to `[A-Za-z0-9._:-]{1,64}`; nothing erases, deletes, clones or creates simulators; boot/shutdown needs a user approval; nothing deletes files; nothing signals processes; production-namespace mutations are refused unless the user activated the matching scope (`production_not_activated`); no tool can approve anything; policy admission cannot be bypassed (the server only forwards to `loadviand`). Unmanaged agents are not controlled: only clients that call these tools take part in coordination.

## 5. What a tool result contains

`loadvian mcp` has no network access: it talks to its client over stdio and to the local service over a Unix socket. What happens to a result afterwards is decided by the client. An MCP client passes tool results to its language model, which for Claude Code, Codex and Cursor normally runs at the client's provider. Treat every tool result as data that leaves the Mac through the client.

| A result can contain | Tools |
|---|---|
| Simulator names, UDIDs, runtime names, states | `list_simulators`, `list_managed_devices`, `list_leases`, `get_optimization_eligibility` |
| Project names and build identities that a client or the user gave to Loadvian | `list_workloads`, `get_queue_status`, `list_approvals`, `get_ai_workspace` (`projects`) |
| Names and versions of installed developer and AI tools | `get_provider_status`, `get_ai_workspace` (`tools`), `get_recommendations` |
| Sizes and counts of storage categories; classes and upper bounds of build folders | `get_storage_summary`, `plan_storage_recovery`, `get_ai_workspace` |
| Memory, pressure, swap, CPU and disk figures of the Mac | `get_host_status`, `get_policy_status`, `get_recommendations` |

No result contains file contents, AI conversations, provider databases, credentials, environment variables, process arguments, session tokens or full paths (`plan_storage_recovery` and `get_ai_workspace` name no path and no file). Names are sanitized and bounded. A user who does not want this information to reach a model provider should not register the server with that client; the app and the CLI work without it.

## 6. Options

```
loadvian mcp [--socket <path>] [--enable-coordination]
loadvian mcp --print-config claude-code|codex|cursor     # example config text; never edits client files
loadvian mcp --list-tools [--enable-coordination]
```
