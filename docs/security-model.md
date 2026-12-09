# Security Model

Status: Phase 00-A revision (review finding R-005, also R-004 and R-010). Applies to every future phase.

## 1. Principles → controls

| Principle | Control |
|---|---|
| Local-first, no mandatory cloud | No network code in core modules; check that core targets do not link `Network`/`URLSession` |
| No API keys, no accounts | None required |
| No root | No privileged helper, no SMJobBless, no sudo; LaunchAgent in the user domain only |
| No telemetry | None. Logs stay local (`os_log` + rotating file) |
| No silent destructive actions | Plan → trusted approval → re-validation → execution → audit (`storage-safety.md`) |
| No uncontrolled process termination | The tool never signals processes it did not start. Simulator shutdown only via `simctl shutdown` on managed devices in a known-idle state |
| No unsafe traversal | Allowlisted roots, no symlink following, single volume, bounded scans |
| No shell injection | `Process` with `executableURL` + `arguments` only; strict validation of UDIDs, bundle IDs, profile names. ios-simulator-mcp's fixed command-injection bugs are the cautionary example [V] |
| No automatic project modification | Never edits `.xcodeproj`, schemes, `Package.swift`, `.mcp.json`, CLAUDE.md; helpers print snippets |
| Fail-safe | Unknown pressure, stale snapshot, untrusted state, parse failures → no new consumption, no destructive action |

## 2. What the local boundary can and cannot do (R-005)

**Fact:** every process running as the same macOS user can read and write the same files, connect to the same `0600` Unix socket, read the SQLite file, run the CLI, and send signals to the user's processes. Unix socket permissions plus a same-UID check (`LOCAL_PEERCRED`) keep **other users** out; they do **not** isolate one same-user process (for example a prompt-injected AI agent) from another.

Consequences:
- An MCP client is just a same-user process. Whatever the CLI can do without a human, an agent can do too — by calling the CLI, by connecting to the socket directly, or by editing state files.
- Therefore **destructive authority must not exist on any path that completes without a trusted human confirmation.**

### 2.1 Evaluated mechanisms

| Mechanism | What it gives | Limit |
|---|---|---|
| Peer UID (`LOCAL_PEERCRED`) | Blocks other users | No intra-user isolation |
| Peer PID + start time (`LOCAL_PEERPID` + `proc_pidinfo`) | Attribution of requests to a process, used for audit and lease binding | Not authentication: a malicious process is still a legitimate peer |
| Peer code signature (audit token → `SecCode`) | Could restrict some methods to our signed GUI binary | Needs a stable signing identity (Phase 10); a same-user attacker can still drive the GUI via accessibility/automation APIs or inject input. Strengthens, does not guarantee |
| Session-bound authorization | Each client session receives a session id; lease/fence operations must match it; a reconnect gets a new session with no inherited rights | Prevents accidental cross-session misuse, not a determined attacker |
| Message size limit (hypothesis: 256 KiB), request timeout (10 s read), per-session rate limit (hypothesis: 20 req/s, burst 50), max concurrent connections (hypothesis: 64) | DoS resistance, parser safety | — |
| Replay protection | Request ids are unique per session; approval tokens are single-use, bound to plan hash, device/path set, session id, expiry (≤ 10 min) | — |
| Trusted user approval surface | Confirmation dialog rendered by the native app (or a TTY prompt that reads from `/dev/tty`, not stdin) showing the exact plan | GUI/TTY can still be automated by a same-user process with accessibility or terminal control; this is a speed bump, not isolation |

### 2.2 Resulting rules

1. **MCP and non-interactive CLI calls can never execute destructive operations.** They can create plans and requests only.
2. Destructive execution requires an approval token minted by the trusted approval surface, bound to session + plan hash + expiry, single use.
3. Reconnecting to the daemon, starting a new MCP process, or invoking the CLI does not inherit any approval.
4. **Until a trusted approval surface exists and is validated (Phase 06 GUI or a documented TTY flow), destructive functionality stays disabled** — including storage cleanup execution and `erase`/`delete` of non-disposable devices. Exception for later evaluation: deleting a disposable device whose creation the tool durably recorded (`simulator-leasing.md` §3).
5. The documentation will state plainly: the product protects against mistakes and cooperative misuse; it cannot isolate a malicious process running as the same user.

## 3. Threat model (local)

| Threat | Mitigation | Residual risk |
|---|---|---|
| Confused/prompt-injected agent requests destructive action via MCP | Not available over MCP; plans only | Agent can still run `rm`/`simctl` itself, outside our control |
| Agent bypasses MCP and calls the CLI | Non-interactive CLI cannot execute destructive ops | Same as above |
| Agent edits the SQLite file directly | Integrity checks; daemon is the only writer; anomalies → degraded mode | A same-user process can corrupt state; we detect, not prevent |
| Other local user | Socket `0600` in `0700` dir, UID check | — |
| Browser/web page reaching localhost | No TCP listener at all | — |
| PID reuse | pid + start time | — |
| Stale lease holder | Fence tokens on the managed API | Direct `simctl` use (cooperative boundary) |
| Path traversal / symlink race (TOCTOU) | `openat` + `O_NOFOLLOW`, re-validation of device/inode at execution, same-volume check (`storage-safety.md` §4) | Residual race windows documented per operation |
| Untrusted `PATH` resolving fake `xcrun`/`simslim` | Absolute paths from `xcode-select -p` / configured provider path | — |
| Oversized or malformed protocol messages | Size limits, strict decoding, timeouts | — |

## 4. State corruption (R-004)

Never silently discard lease or ownership state. On integrity failure: preserve the corrupted files for diagnostics, enter degraded mode (observation only, admission suspended), quarantine all managed devices, and require an explicit recovery procedure. Details in `architecture.md` §5.

## 5. MCP-specific rules

- Tools are read-only or lease-scoped. No destructive tools in v1.
- Outputs never include environment variables, file contents or credentials.
- Per-session rate limits.

## 6. Supply chain

- Minimal dependencies (target: `swift-argument-parser` only; MCP SDK decision pending).
- Pinned versions, `Package.resolved` committed, licenses in `THIRD_PARTY_NOTICES`.
- No code from unlicensed repositories (e.g. SimLease) and no GPL code (e.g. DevCleaner) in the MIT core.
- Signed and notarized releases (Phase 10).
