# Agent Integration (M4-A / Phase 07)

How cooperating AI coding agents use the resource coordination engine through `srm` (CLI) and `srm mcp` (MCP server). Nothing in this repository installs or enables an integration or edits a client configuration; the steps below are for the user to apply.

> Status: protocol behaviour verified (`SRMMCPTests`). Real-client compatibility: **Claude Code verified** (2.1.337, 2026-12-10: tool discovery and structured results from `get_host_status`, `list_simulators`, `evaluate_workload`); **Codex and Cursor unverified** until tested. Configuration formats were checked against official docs on 2026-12-10 where marked.

## 1. Installation

Until M5 packaging (Homebrew, signed DMG), build from the repository and use absolute paths:

```sh
swift build -j 2 -c release --product srm --product srmd
.build/release/srm mcp --list-tools            # read-only tool names
.build/release/srm mcp --print-config claude-code   # prints the snippets below with the real path
```

The coordination daemon is optional for host, simulator and storage tools. Start it explicitly when coordination tools are wanted: `srmd run` (default namespace: observation only in M4-A), or for isolated trials `srmd run --test-namespace --state-dir <dir> --runtime-dir <dir> --fixture <pool.json>`, then point the server at that socket with `srm mcp --socket <dir>/srmd.sock`.

## 2. Client configuration

Replace `/ABSOLUTE/PATH/TO/srm` with the built binary. Add `"--enable-coordination"` to `args` only for test-namespace trials. No environment variables, tokens or secrets are needed.

### Claude Code (format verified: code.claude.com/docs/en/mcp; client verified)

```sh
claude mcp add --transport stdio --scope local srm -- /ABSOLUTE/PATH/TO/srm mcp
claude mcp list        # shows Connected / Failed to connect; /mcp inside a session
```

Project scope (`.mcp.json` at the project root, requires approval in Claude Code):

```json
{ "mcpServers": { "srm": { "command": "/ABSOLUTE/PATH/TO/srm", "args": ["mcp"] } } }
```

Claude Code's current runtime requests protocol 2026-07-28 from stdio servers; `srm mcp` also accepts the older `initialize` handshake.

### OpenAI Codex (format verified: Codex MCP documentation; client unverified)

```sh
codex mcp add srm -- /ABSOLUTE/PATH/TO/srm mcp
```

or in `config.toml` (the documented file; usually `~/.codex/config.toml`):

```toml
[mcp_servers.srm]
command = "/ABSOLUTE/PATH/TO/srm"
args = ["mcp"]
startup_timeout_sec = 10
tool_timeout_sec = 60
```

### Cursor (unverified)

Cursor's official MCP documentation could not be retrieved on 2026-12-10 (its documentation URLs redirected off cursor.com). The commonly used format, to be confirmed before relying on it, is `.cursor/mcp.json` (project) or `~/.cursor/mcp.json` (global):

```json
{ "mcpServers": { "srm": { "command": "/ABSOLUTE/PATH/TO/srm", "args": ["mcp"] } } }
```

### Other MCP clients

Any client that launches a stdio server with a command and arguments works: protocol 2026-07-28 (`_meta` per request, `server/discover`) or the 2025-11-25 / 2025-06-18 / 2025-03-26 handshake.

## 3. Available tools

See [mcp.md](mcp.md) §3. Read-only: `get_host_status`, `get_storage_summary`, `get_provider_status`, `list_simulators`, `get_daemon_status`, `list_managed_devices`, `list_leases`, `get_policy_status`, `evaluate_workload`, `list_workloads`, `get_queue_status`. With `--enable-coordination` (test namespace only in M4-A): `manage_session`, `submit_workload`, `update_workload`, `manage_lease`.

CLI equivalents for scripts and agents without MCP: `srm status`, `srm resources snapshot|watch`, `srm storage summary`, `srm devices list`, `srm providers list`, `srm daemon status`, `srm pool list`, `srm sessions list`, `srm leases list`, `srm policy status|evaluate`, `srm workloads list|inspect`, `srm queue status` — all with `--json` (envelope and exit codes in [cli.md](cli.md)).

## 4. Resource policy evaluation

`evaluate_workload` is a dry run. Decisions: `allow` / `reuse` (proceed), `wait` (pressure, swap-out, CPU or slot limits; retry after re-evaluating), `defer` (a prerequisite such as a lease is missing), `deny` (never admissible as requested), `request_user_approval` (behaves like `wait` until an approval surface exists, Q-036). Each decision carries reason codes; missing or stale observations always mean `wait`.

## 5. Coordination workflow (example)

1. `get_host_status` — current pressure, swap activity, CPU and disk.
2. `evaluate_workload {category: "build", project: "MyApp"}` — dry run.
3. If simulator work: `list_managed_devices`, then `manage_lease {action: "acquire", pool: "…", project: "MyApp"}` (test namespace in M4-A).
4. `manage_session {action: "open"}` then `submit_workload {category, project, wait_seconds: 120}` — request admission.
5. Respect the answer: `admitted` → `update_workload start`, do the work; `queued` → poll `list_workloads {workload_id}` until `admitted`; `rejected` with `wait`/`defer` → retry later, with `deny` → do not run it.
6. `update_workload {action: "complete", outcome: "succeeded"}` (or `cancel`), then `manage_lease release` and `manage_session close`. If the agent exits first, the daemon releases everything the bound session held.

## 6. Safety boundaries and unavailable actions (M4-A)

- Production mutations are disabled: coordination tools refuse unless the daemon runs `--test-namespace` (`production_mutations_disabled`, daemon `not_test_namespace`).
- Not available: real builds or test runs, simulator boot/shutdown/erase/create, cleanup or deletion, provider optimizations, process termination, arbitrary commands or paths, approvals. Real simulator and build activation belong to M4-B.
- Session tokens never appear in tool output, logs or configuration.
- Coordination is cooperative: agents that do not call these tools, and builds started outside them, are only visible through host pressure; they are not controlled.
- The native app's Sessions page shows sessions opened over MCP with client kind `mcp` (evidence from the daemon); no client is shown as connected otherwise.
