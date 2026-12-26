# Security Model

Status: Phase 00-A revision (review finding R-005, also R-004 and R-010); §7 Phase 04 daemon threat model. Applies to every future phase.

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
| Simulator optimization (M9): an agent or another process triggers it, or it hits a leased or busy simulator | `optimization.*` only from the app or `loadvian optimize` next to the daemon, typed code on a terminal, not in MCP; hold with lease, power, activity and boot-state checks at reserve and begin; approval bound to the exact preview; argv only from catalog labels | Work started outside Loadvian after `begin` is not prevented; SimSlim itself runs with the user's rights |
| Storage cleanup (M10): an agent triggers it, the approved folder is swapped or changed, a build uses it, or an interruption hides what happened | `cleanup.*` only from the app or `loadvian cleanup` next to the daemon, typed code on a terminal, only a read-only plan in MCP; approval bound to identities, contents and Xcode build; build database lock, move before delete, sealed staging folder, comparison after the move, only listed entries taken by atomic rename; durable record; one release gate, open for build output (D-241–D-254, D-290, D-304); package caches have their own switches, next row | Start phase of a build that has not opened its database; a same-user process that works inside the sealed folder on purpose; processes of other users (`storage-cleanup.md` §10.2) |
| Package cache cleanup (M20): the release or approval of one tool opens another | One switch per tool, asked in the review, in the live adapter and on its own in the service; an approval names its tool and never opens a closed one. Open: Composer and SwiftPM (D-417). Closed: npm, pip, uv, Yarn 1 (D-410) | A changed binary of the same user can change any switch, as for every rule here |
| Package cache cleanup (M19): npm or `npx` starts while npm empties the cache, a race between the last check and the change (TOCTOU) | Before the start: no open file in the cache, no change in the last 10 minutes, contents equal to the approved digest, compared directly before the command; the result is the difference of two listings | **Not closed.** npm has no lock on its cache (uv has one). An install that starts between the last comparison and the end of the command can fail or lose what it just stored; repeating it downloads the packages again. Project files, lock files and `node_modules` are not touched by the command. The user is told to start no install meanwhile. A process that uses the cache without an open file at the moment of the check is not seen |
| Advisory MCP tools (M12): an agent uses them to read private data or to act | Fixed field selection without paths, file names or contents; arguments are only `view` and `limit`; the service gives `mcp` totals only (`ai_history.summary`), the history itself stays refused | Project names the user registered, program names and simulator names reach the agent and its provider |
| A replaced or manipulated SimSlim executable runs, or is swapped between approval and change (M9-R1) | Allow-list of exact digests; nothing else is executed; approval, record and execution carry the same identity; only a private copy runs, hashed directly before the start (D-220). Not covered: a process of the same user that rewrites Loadvian's own files in that last moment |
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

## 7. Phase 04 daemon threat model (for security review)

Scope: foreground `loadviand`, Unix socket IPC, SQLite store, `loadvian` diagnostic CLI. Out of scope: anything that mutates real simulators (none exists), MCP, app.

### 7.1 Assets

| Asset | Why it matters |
|---|---|
| Lease authority (who holds which device) | Double grants would let two agents fight over one simulator |
| Fence tokens and session tokens | Proof of holding a lease / being a session |
| Store integrity | Basis of every decision; silent corruption could grant twice |
| Daemon availability | Clients fall back to uncoordinated use if it is down |
| Host privacy | Daemon must not collect arguments, environments or file contents |

### 7.2 Trust boundary (unchanged from §2)

Other users are kept out (socket `0600` in a `0700` directory, peer euid check). **Same-user processes are cooperative peers**: they can connect, read the store, replay a token they can read, or edit the database. Peer pid, session tokens and file permissions are **attribution and accident prevention, not authentication**. No Phase 04 path can damage a real simulator, so the worst case of a same-user attacker is denial of service or wrong lease bookkeeping for synthetic devices.

### 7.3 Threats and controls (implemented)

| # | Threat | Control | Verification | Residual |
|---|---|---|---|---|
| T1 | Other local user connects | `0600` socket, `0700` dir, `getpeereid` == euid | fixture (peer policy rejection) | – |
| T2 | Attacker pre-creates socket/state dir or symlink | `SecureDirectory` refuses non-directory, symlink, foreign owner, group/other bits; never re-permissions; SQLite `NOFOLLOW` | fixture | same-user can still create a valid dir first (DoS only) |
| T3 | Stale-socket removal deletes something else | only under lock; directory fd checked (own, `0700`), `fstatat`/`unlinkat`, `S_ISSOCK` + euid, connect refused, device/inode re-checked right before removal; shutdown removes only the recorded node; socket created under `umask 077` (04-A, F-11) | fixture | a same-user process can still race between the last check and `unlinkat`; repeated stat checks do not remove every race |
| T4 | Second daemon / split brain | `flock`; second instance exits 75 and never signals the first | multi-process | – |
| T5 | Oversized / slow / malformed / flooding clients | 64 KiB request, 1 MiB response, frame 5 s, idle 30 s, write 5 s, 32 connections, 20 req/s burst 50 per connection; 04-A (F-09): 200 req/s global, 8 connections and 32 sessions per client process (pid + start time), 10 reconnects/s per process, 4 concurrent expensive reads (`server_busy`), non-blocking rejections | fixture | a same-user attacker with many processes is bounded, not excluded |
| T6 | Method injection / arbitrary execution | fixed 18-method enum (v2); no shell, no exec, no file paths in params; identifiers `[A-Za-z0-9._:-]{1,64}` | fixture | – |
| T7 | Stale holder acts after expiry, re-grant, restart or DB restore | fence `{namespace, authority instance, epoch, device, generation}` + lease and session match; lease phase checked at every request (grace never authorizes new work); DB uniqueness and monotonic triggers (04-A, F-01/F-06) | fixture + multi-process (forged fence refused) | only for calls through the daemon (cooperative, §6 of leasing) |
| T8 | Reconnect/resume restores ended authority | ended sessions/leases are terminal (triggers); resume only for active unbound sessions; restart ends all authority | fixture | – |
| T9 | Token theft | token returned once, only SHA-256 stored, constant-time compare; 04-A (F-07): never printed, never in argv/environment/logs, CLI keeps it in a private 0600 credential file (exclusive create, no symlinks, owner/mode checks), session lifetime ≤ 12 h | fixture + multi-process | a same-user process can read the credential file: **not** hostile same-user isolation |
| T10 | Replay of a mutating request | per-session `requestId` + params digest, recorded in the mutation's transaction; per-session sequence high-water mark refuses evicted requests; replay never returns usable authority for an ended/expired lease (04-A, F-03/F-04/F-15) | fixture | – |
| T11 | Direct DB tampering | triggers (I9, I10, fence/epoch monotonic, append-only evidence), invariant checker → recovery mode | fixture (bypass rejections) | determined same-user writer can drop triggers: detected at next check, not prevented |
| T12 | Corrupt / foreign / newer store | open probes, recovery mode, never deleted or rewritten | fixture | manual recovery for unreadable stores |
| T13 | Persistence failure mid-transaction | single `BEGIN IMMEDIATE` per operation, rollback, recovery on `FULL`/`IOERR` | fixture (fault injection) | – |
| T14 | Wall-clock manipulation extends a lease | monotonic in-memory deadlines; wall time informational | fixture | – |
| T15 | Real device captured by name match | default namespace has no managed devices; fixtures must be `synthetic-*` | fixture | – |
| T16 | Information disclosure | no argv, environment, paths of other processes stored or returned; errors are codes, not free text; diagnostics sanitized | review | peer pid is stored (attribution) |
| T17 | Uncertain workload treated as idle | production probe always `unknown` → quarantine | fixture | quarantine needs a future approved resolution surface (Q-016) |

### 7.4 Explicit non-goals in Phase 04

No authorization of destructive operations exists; TTY confirmation is not an approval (Q-016 open). `pool.resolve_quarantine` is test-namespace only. No LaunchAgent, TCP, XPC, telemetry, root, cloud.

### 7.5 Questions for the security reviewer

1. ~~Is per-connection rate limiting sufficient?~~ Addressed in 04-A (aggregate limits, T5).
2. Should unbound CLI sessions be allowed at all, given T9, or should acquire/renew/release require a long-lived bound client (future MCP/app)?
3. Should the daemon refuse to start when the store directory is on a network or removable volume?
4. Is storing peer pid in `clients` acceptable under the privacy rules, or should it be in memory only?

### 7.6 Phase 04-A boundaries (F-07, F-11, F-14)

- **Observation APIs (F-14).** `daemon.status`, `sessions.list`, `pool.list`, `leases.list`, `leases.inspect`, `resources.snapshot` and `daemon.hello` need no session and are open to every accepted same-user peer. They expose lease and session metadata (ids, states, devices, peer pid in sessions) but never tokens or token hashes. This is intentional: same-user peers are one trust domain (§2), and a permission system would not change that. Reviewed in 04-A; no new permission system.
- **Credentials (F-07).** Tokens are bearer secrets inside the same-user trust domain. The credential file reduces accidental exposure (terminal scrollback, CI logs, `ps`, environment dumps); it does not stop a hostile same-user process. Q-030 is constrained accordingly (open-questions).
- **Filesystem (F-11).** The `0700` runtime directory is the boundary; descriptor-relative checks and identity re-checks narrow but do not close races against a same-user process. The instance lock must be an own, private, single-link regular file.
- **Restore (F-06).** The authority instance id makes a token from an earlier daemon lifetime (or from before a database restore) invalid. It does not protect against arbitrary same-user modification of the database or the executable.
- **Lock hierarchy.** `DaemonServer.stateLock` and `RequestRouter.expensiveLock` are leaf locks; `LeaseAuthority.lock` → `StateStore.lock`; `SnapshotCache.lock` is independent and never held while a collector runs; probes run without the authority lock (F-10).

### 7.7 M4-B trusted approval surface

Agents request, users decide: `approval.decide` is accepted only from `SRMApp` or the interactive
`loadvian` approval commands next to `loadviand`, identified by uid, `LOCAL_PEERPID`, process start time and
executable path; the CLI also requires a TTY and a typed random code. Approvals are in memory, exact
(operation, target, scope, validity) and revoked on restart, stop or deactivation. Residual risk
(accepted, same-user): code running as the user can drive a terminal or the app; pid identity is
checked at decision time only. The daemon still never spawns or signals processes (D-081); real
builds and `simctl` power commands run in the client with fixed argv. Details:
docs/production-activation.md §2–5.

### 7.8 M21: reset, runtime removal and build output in projects (gates open since D-438)

| Threat | What stands against it | What remains |
|---|---|---|
| The approved simulator, runtime or folder is replaced before the command runs | digest of all read facts; everything is read again after the daemon holds; a difference stops | for `simctl`: the moment between the last reading and the command (same user) |
| `simctl runtime delete` shuts down a simulator in use | any booted simulator, lease or build refuses; the daemon counts again after the hold | another program boots one in that moment |
| An agent or script triggers a removal | approval in the app, or interactive terminal and typed code; the service accepts a hold only from the app and the CLI of its own installation; the operations do not exist in `loadvian mcp` | as §7.7 |
| A project's folder is taken for build output | recognition by the tool's own files, first level against a list, protected content, git, one hour of rest | a file that a person put deep into build output under a name that is not in the list of `docs/storage-cleanup.md` §11, for example `notes.txt` |
| A build starts during the removal | lock of the build database (Xcode), SwiftPM's own lock file; open file check twice | Next.js: atomic move, then its own lock, programs and open files are checked in the sealed folder; a custom server that shows the project nowhere is not seen |
| The git index is damaged or replaced so that a tracked folder looks untracked | SHA-1 mandatory, unknown parts refuse, the checksum is bound to the approval (D-436) | someone with the same user rights can write a valid index |
| An interruption leaves a hold or a half-deleted folder | settled from the durable record by the one reconciler; the rest only with a new approval | – |
| An irreversible operation leaves no trace, or a false one | the record is on the disk before the command, or nothing starts; the result is on the disk before the hold ends, or the hold stays (D-441) | someone with the same user rights can change or delete the records; they are evidence, no decision reads them |
| A reset runs beside an isolated service that does not know the leases of this Mac | the release gates count only beside the production service (D-438) | – |
| The trial options are misused | not in release builds; one exact object; never beside the installed service or inside a user's home as test home | – |
| A browser helper is wrongly taken for idle | signature and path only give a name; `work_below` still refuses | – |
