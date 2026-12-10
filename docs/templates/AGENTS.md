# Simulator Resource Manager (SRM) — agent rules for this project (AGENTS.md for Codex and other agents)

Copy this section into the project's `AGENTS.md` manually. SRM never edits project files or agent
configurations. Requires `srm mcp --enable-coordination` registered by the user and production
activation approved by the user (`srm production status`).

## Before heavy work (build, test, simulator)

1. Inspect: `get_host_status`, `get_production_status`, `list_simulators`.
2. Evaluate: `evaluate_workload {category: "build", project: "<ProjectName>"}`.
3. If the project is not authorized, call `request_approval {operation: "authorize_project", target:
   "<absolute .xcodeproj or .xcworkspace>", schemes: ["<Scheme>"], configurations: ["Debug"],
   actions: ["build"]}` and ask the user to approve it in the SRM app or with
   `srm approvals approve <id>`. Never try to approve it yourself.
4. Build through SRM only: `run_build {project_path, scheme, configuration, action}`.
   For simulator tests: `manage_lease acquire` an enrolled device, then `run_build` with the lease id
   and fence. Boot or shut down only with a user-approved `manage_device` approval.

## Respect SRM decisions

- `admitted`: proceed. `queued`/`wait`: poll with `run_build {workload_id}`; do not start your own build.
- `defer`: try later. `deny`: do not run it. `request_user_approval`: ask the user; do not bypass.
- Never run `xcodebuild`, `simctl boot/shutdown/erase/delete/create` directly while SRM coordination
  is used for this project, and never kill processes you did not start.
- Release leases and close the session when done. A build that may still be running stays accounted
  by SRM; do not report it as stopped.
