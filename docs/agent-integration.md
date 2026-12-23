# Agent Integration (M4-A / Phase 07)

How cooperating AI coding agents use the resource coordination engine through `loadvian` (CLI) and `loadvian mcp` (MCP server). Nothing in this repository installs or enables an integration or edits a client configuration; the steps below are for the user to apply.

Protocol behaviour is verified by `SRMMCPTests`. What was checked with real clients:

| Client | Observed version | Status | Verified capabilities | Last check | Setup |
|---|---|---|---|---|---|
| Claude Code | 2.1.355 | **Verified** | Reads the configuration, finds the 17 read-only tools, calls them from an agent session (`get_recommendations`, `get_ai_workspace`, `get_optimization_eligibility`) | 2026-12-23 | §2, `loadvian mcp --print-config claude-code` |
| Codex | CLI 0.180.0-alpha.5 (bundled with ChatGPT 26.1218.42203) | **Partial** | Reads `config.toml`, finds the 17 tools, calls them through its own MCP connection (`app-server`); no agent session was tested | 2026-12-23 | §2, `loadvian mcp --print-config codex` |
| Cursor | 3.36.4 | **Unverified** | None with this version. 3.33.38 read `.cursor/mcp.json` and registered the server; no tool call was ever observed | 2026-12-10 (configuration only) | §2, `loadvian mcp --print-config cursor` |

Method: an isolated `--test-namespace` service, temporary client configuration outside the user's folders, read-only tools. *Verified* needs a tool call from an agent session, *partial* a tool call by the client itself. A newer version inherits nothing. This is about MCP clients; whether Loadvian can read the *storage* of the same tools is a different question (AI Workspace → Compatibility, `get_ai_workspace` with `view=tools`).

## 1. Installation

With the installed app (v1.0.0, [installation.md](installation.md)) the CLI is `/Applications/Loadvian.app/Contents/Helpers/loadvian`; the Homebrew cask also links it as `loadvian`. From a source checkout, build it and use absolute paths:

```sh
swift build -j 2 -c release --product loadvian --product loadviand
.build/release/loadvian mcp --list-tools            # read-only tool names
.build/release/loadvian mcp --print-config claude-code   # prints the snippets below with the real path
```

The coordination daemon is optional for host, simulator and storage tools. Start it explicitly when coordination tools are wanted: `loadviand run` (default namespace: observation only in M4-A), or for isolated trials `loadviand run --test-namespace --state-dir <dir> --runtime-dir <dir> --fixture <pool.json>`, then point the server at that socket with `loadvian mcp --socket <dir>/loadviand.sock`.

## 2. Client configuration

Replace `/ABSOLUTE/PATH/TO/loadvian` with the CLI inside the installed app, `/Applications/Loadvian.app/Contents/Helpers/loadvian` (M5-C), or a locally built binary. Add `"--enable-coordination"` to `args` only for test-namespace trials. No environment variables, tokens or secrets are needed.

### Claude Code (client verified)

```sh
claude mcp add --transport stdio --scope local loadvian -- /ABSOLUTE/PATH/TO/loadvian mcp
claude mcp list        # shows Connected / Failed to connect; /mcp inside a session
```

Project scope (`.mcp.json` at the project root, requires approval in Claude Code):

```json
{ "mcpServers": { "loadvian": { "command": "/ABSOLUTE/PATH/TO/loadvian", "args": ["mcp"] } } }
```

Claude Code's current runtime requests protocol 2026-07-28 from stdio servers; `loadvian mcp` also accepts the older `initialize` handshake.

### OpenAI Codex (client partially verified)

```sh
codex mcp add loadvian -- /ABSOLUTE/PATH/TO/loadvian mcp
```

or in `config.toml` (the documented file; usually `~/.codex/config.toml`):

```toml
[mcp_servers.loadvian]
command = "/ABSOLUTE/PATH/TO/loadvian"
args = ["mcp"]
startup_timeout_sec = 10
tool_timeout_sec = 60
```

### Cursor (client unverified)

Cursor 3.33.38 read a project-level `.cursor/mcp.json` in an isolated folder and registered the `loadvian` server (2026-12-10). Project servers may need to be enabled in Cursor's MCP settings before use. The format is `.cursor/mcp.json` (project) or `~/.cursor/mcp.json` (global):

```json
{ "mcpServers": { "loadvian": { "command": "/ABSOLUTE/PATH/TO/loadvian", "args": ["mcp"] } } }
```

### Other MCP clients

Any client that launches a stdio server with a command and arguments works: protocol 2026-07-28 (`_meta` per request, `server/discover`) or the 2025-11-25 / 2025-06-18 / 2025-03-26 handshake.

## 3. Available tools

See [mcp.md](mcp.md) §3. Read-only: `get_recommendations`, `get_ai_workspace`, `get_optimization_eligibility`, `plan_storage_recovery`, `get_host_status`, `get_storage_summary`, `get_provider_status`, `list_simulators`, `get_daemon_status`, `list_managed_devices`, `list_leases`, `get_policy_status`, `evaluate_workload`, `list_workloads`, `get_queue_status`. With `--enable-coordination` (test namespace only in M4-A): `manage_session`, `submit_workload`, `update_workload`, `manage_lease`.

CLI equivalents for scripts and agents without MCP: `loadvian status`, `loadvian resources snapshot|watch`, `loadvian storage summary`, `loadvian devices list`, `loadvian providers list`, `loadvian daemon status`, `loadvian pool list`, `loadvian sessions list`, `loadvian leases list`, `loadvian policy status|evaluate`, `loadvian workloads list|inspect`, `loadvian queue status` — all with `--json` (envelope and exit codes in [cli.md](cli.md)).

## 4. Resource policy evaluation

`evaluate_workload` is a dry run. Decisions: `allow` / `reuse` (proceed), `wait` (pressure, swap-out, CPU or slot limits; retry after re-evaluating), `defer` (a prerequisite such as a lease is missing), `deny` (never admissible as requested), `request_user_approval` (behaves like `wait` until an approval surface exists, Q-036). Each decision carries reason codes; missing or stale observations always mean `wait`.

## 5. Coordination workflow (example)

1. `get_host_status` — current pressure, swap activity, CPU and disk.
2. `evaluate_workload {category: "build", project: "MyApp"}` — dry run.
3. If simulator work: `list_managed_devices`, then `manage_lease {action: "acquire", pool: "…", project: "MyApp"}` (test namespace in M4-A).
4. `manage_session {action: "open"}` then `submit_workload {category, project, wait_seconds: 120}` — request admission.
5. Respect the answer: `admitted` → `update_workload start`, do the work; `queued` → poll `list_workloads {workload_id}` until `admitted`; `rejected` with `wait`/`defer` → retry later, with `deny` → do not run it.
6. `update_workload {action: "complete", outcome: "succeeded"}` (or `cancel`), then `manage_lease release` and `manage_session close`. If the agent exits first, the daemon releases everything the bound session held.

## 6. Safety boundaries and unavailable actions

- Production coordination is disabled until the user activates it (`loadvian production activate` or the app's Production page); before that, coordination tools work only against a `--test-namespace` daemon.
- Not available to agents: deciding approvals, simulator erase/delete/clone/create/optimize, cleanup or deletion, provider optimizations, process termination, arbitrary commands, executables or `xcodebuild` arguments. Builds run only through `run_build` for a user-authorized project; boot/shutdown only with a user-approved single-use approval.
- Session tokens never appear in tool output, logs or configuration.
- A tool result is given to the client, which normally sends it to its model provider. What a result can and cannot contain: `docs/mcp.md` §5.
- Coordination is cooperative: agents that do not call these tools, and builds started outside them, are only visible through host pressure; they are not controlled.
- The native app's Sessions page shows sessions opened over MCP with client kind `mcp` (evidence from the daemon); no client is shown as connected otherwise.

## 7. Real orchestration workflow (M4-B)

Prerequisites set by the user, never by an agent: production activated with the needed scopes,
devices enrolled (`loadvian managed enroll <UDID> --pool <name>`), project authorized
(`loadvian managed authorize-project …` or an approved `request_approval`).

1. **Inspect** — `get_host_status`, `get_production_status`, `list_simulators`, `list_managed_devices`.
2. **Evaluate** — `evaluate_workload {category, project}` (dry run).
3. **Request admission** — `run_build {project_path, scheme, configuration, action}` submits; if the
   project is not authorized, `request_approval {operation: "authorize_project", …}` and ask the user.
4. **Acquire or reuse a simulator** (tests only) — `manage_lease acquire` an enrolled device; boot
   only with a user-approved `boot_device` through `manage_device`.
5. **Start through the adapter** — `run_build` (with `lease_id` and `fence` for a leased destination).
   `queued` → call `run_build {workload_id}` again; `wait`/`defer` → later; `deny` → do not run;
   `request_user_approval` → `request_approval {operation: "admit_workload"}` and ask the user.
6. **Maintain validity** — the MCP server keeps the session alive; renew the lease while testing.
7. **Report** — completion is recorded only after the process is observed gone; a build that may
   still be running is reported as running/orphaned, never as stopped.
8. **Release** — `manage_lease release`, `manage_session close`.

Templates for project rules: `docs/templates/CLAUDE.md` and `docs/templates/AGENTS.md`. Copy them
manually; Loadvian never edits other projects or global agent configurations and needs no
provider-specific hooks. Agents and commands that bypass Loadvian are not controlled.

## Upgrading from srm

M5-A renamed the product to Loadvian (D-115): `srm` → `loadvian`, `srmd` → `loadviand`, MCP server name `srm` → `loadvian`. MCP tool names, input and output schemas and the approval model are unchanged. Loadvian never edits client configurations; update them yourself:

1. Stop any running `srmd` (Ctrl-C in its terminal, or quit the old app if it started it). `loadviand` refuses to start in the default namespace while a legacy `srmd` holds its lock or socket.
2. Remove the old entry: Claude Code `claude mcp remove srm` (add `-s <scope>` if you used another scope); Codex: delete the `[mcp_servers.srm]` table from `~/.codex/config.toml`; Cursor: delete the `"srm"` entry from its `mcp.json`.
3. Print and add the new entry: `loadvian mcp --print-config claude-code|codex|cursor` (add `--enable-coordination` only if you want coordination tools).
4. Verify: `claude mcp list` (or `/mcp` in a session) shows `loadvian`.

State: the new daemon uses `~/Library/Application Support/Loadvian/authority` and `$TMPDIR/loadvian/loadviand.sock`. The old `~/Library/Application Support/SimulatorResourceManager` folder is not read, migrated, modified or deleted; `loadviand run` logs that it is present. Production activation starts disabled in the new authority; managed devices and project authorizations must be set up again only if and when you decide to. Delete the old folder yourself once you no longer need it. Old build products (`build/Simulator Resource Manager.app`, `.build/*/srm`, `.build/*/srmd`) are not removed automatically.
