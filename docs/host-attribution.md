# Host Application Attribution

Status: Phase 02 implementation (`HostIntelKit`). Observation only: the tool never terminates, suspends, signals or otherwise controls any observed process (D-022).

## 1. Evidence collected per process

| Data | Source | Notes |
|---|---|---|
| PID, parent PID, UID, start time | `proc_pidinfo(PROC_PIDTBSDINFO)` | Identity = PID + start time (µs) |
| Executable path | `proc_pidpath` | Kept in memory for classification only; reports carry the basename |
| Footprint, resident size, CPU time | `proc_pid_rusage(RUSAGE_INFO_V4)` | Same-user processes only |
| Virtual size | `proc_pidinfo(PROC_PIDTASKINFO)` | Never summed |
| Bundle identifier | `Contents/Info.plist` of the enclosing `.app` | Read once per bundle path per run (cached) |
| Device UDID | `KERN_PROCARGS2` of `launchd_sim` **only** | Only the `argc` arguments are parsed, only UUID-shaped substrings are kept; the environment block is never decoded |

Not collected: full argument vectors of any other process, environment variables, open files, network connections, window titles, credentials. Q-021 (reading `node` arguments to identify agents) remains **unapproved**; without it, `node`/`python`/… processes are attributed only through verified ancestry.

## 2. Groups

`claude_code_cli`, `claude_desktop`, `codex`, `cursor`, `xcode`, `xcodebuild`, `xctest`, `simulator_app`, `core_simulator_services` (shared), `simulator_device:<UDID>`, `simulator_unresolved`, `chrome`, `brave`, `bundle:<bundle id>` (any other application), `macos_services`, `ambiguous_runtime`, `unattributed`, `other_users`.

## 3. Assignment precedence (exclusive: one group per process)

1. Other user's process → `other_users` (footprint not readable without privileges).
2. Inside a `launchd_sim` subtree (verified chain) → that device if the UDID resolves to exactly one booted device; `simulator_unresolved` otherwise.
3. Own identity:
   - executable name: `xcodebuild`, `xctest`, `claude`, `codex`, `cursor-agent` (name rules run **before** bundle rules, so `xcodebuild` inside Xcode.app is never "Xcode");
   - native Claude Code install path (`~/.local/share/claude/versions/<version>`, executable named by version);
   - CoreSimulator framework path → `core_simulator_services`;
   - main executable of a known bundle (innermost `.app`, by bundle id; the directory name is used only when Info.plist is unreadable): Simulator.app (nested in Xcode.app), Xcode, Claude Desktop, Cursor, Codex app (bundle id **assumed** `com.openai.codex`), Chrome, Brave.
4. Simulator runtime path (`RuntimeRoot`, CoreSimulator volumes) without a resolved device → `simulator_unresolved`.
5. Inherited: walk the parent chain (max depth 16) while each parent started no later than its child (guards against PID reuse/reparenting) and stop at launchd; the first ancestor whose own identity is an inheritable group (agents, Xcode, xcodebuild, xctest, Cursor, Claude Desktop) gives the group. Example: `swift-frontend` under `xcodebuild` → `xcodebuild`; `node` MCP server under Claude Code → `claude_code_cli`.
6. Enclosing bundle: helpers inside a known app (Chrome renderer, Cursor helper) → that app; unknown apps → `bundle:<id>` keyed by the outermost bundle.
7. Interpreter (`node`, `python3`, `bun`, …) with no known ancestor → `ambiguous_runtime`.
8. Same-user process from a system location (`/System/`, `/usr/libexec/`, `/usr/sbin/`, `/sbin/`, `/Library/Apple/`) → `macos_services` (added after the first live run showed 260 same-user processes / 7.3 GB "unattributed", led by system XPC services such as WebKit content processes and the Virtualization framework). Some of these work on behalf of an application; the responsible process is not resolved (that needs a private API).
9. Everything else → `unattributed`.

## 4. Edge cases

| Case | Handling |
|---|---|
| Process exits between listing and reading | counted in `exitedDuringScan`, not an error |
| Basic info denied | counted in `deniedBasicInfo` |
| PID reuse | identity includes start time; CPU deltas only for the same identity; a parent newer than its child breaks the chain |
| Reparenting to launchd | chain stops; enclosing bundle or interpreter rule applies |
| Parent cycle (race) | depth limit terminates |
| Shared helpers (CoreSimulator services) | own group, never divided among devices |
| Ambiguous launchd_sim (several booted UDIDs in arguments) | `simulator_unresolved`, device reported `ambiguous` |
| Inaccessible footprint | group total is a lower bound (`confidence: low`) |

## 5. Confidence

| Group confidence | Meaning |
|---|---|
| `high` | every member matched by its own identity and every footprint readable |
| `partial` | some members inherited/enclosed, or some footprints unreadable; all simulator device groups (S-01 not live-verified) |
| `ambiguous` | `ambiguous_runtime`, `simulator_unresolved` |
| `unknown` | `unattributed`, `other_users` |
| `high`/`partial` | `macos_services` (identity by system location; partial if footprints unreadable) |

CPU per group = sum over members of Δ(CPU time)/Δt between two scans, in % of one core (can exceed 100). First scan, new processes and reused PIDs have no delta (`insufficient_data`).

## 6. Simulator attribution

- Per booted device (from `simctl list`): `matched/partial` when exactly one `launchd_sim` resolves to it; `not_found` when none; `ambiguous` when a `launchd_sim` could not be resolved uniquely.
- S-01 (UDID in `launchd_sim` argv[1] path) is **not live-verified** on the reference host (no booted device in Phase 01/02 so far). It is corroborated by two independent open-source implementations (SimSlim `measure`, Ramback detectors), so it is implemented with `partial` confidence and fixture tests.
- Shared CoreSimulator services and Simulator.app are reported next to, never inside, device totals.
- No device is created, booted or shut down by any command.

## 7. Known limitations

- Agents running as `node` scripts (npm-installed Claude Code, MCP servers launched from a terminal) are `ambiguous_runtime` unless an agent ancestor exists (Q-021).
- Codex desktop bundle identifier is an assumption until observed on a host.
- Disk images double count in disk throughput (resource-measurement-methodology §5); unrelated to attribution.
- Footprint of other users' processes (WindowServer, kernel_task, system daemons) is not readable without privileges; root is never used.
