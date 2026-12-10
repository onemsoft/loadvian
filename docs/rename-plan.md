# Controlled Rename Plan: Simulator Resource Manager → Loadvian

Status: **R1 + R2 implemented as one package** (D-115, 2026-12-10), awaiting the M5-A implementation acceptance. Original plan: D-112. Repository rename, Homebrew, DMG and website stay deferred. Inventory below was taken read-only from commit `5e1c156`.

## 1. Principles

1. **User-facing first, internal last.** Users see Loadvian; internal module names (`SRM*`) do not leak to users and are not renamed for cosmetics.
2. **Safety surfaces stay stable.** IPC protocol semantics and version, JSON keys, error codes, MCP tool names and schemas, the SQLite schema, lease/fence semantics, filesystem safety rules and the security model do not change in a rename.
3. **No automatic migration of authority state.** The daemon never moves, copies or deletes the old state directory. A rename starts a fresh authority; the old directory is left untouched and reported.
4. **No client configuration edits.** Claude Code, Codex and Cursor configurations are never changed by the tool; the user re-adds the server with the new `--print-config` output.
5. **History is not rewritten.** Phase reports, decision-log entries and reviews keep the names that were true at the time.
6. **One step at a time, targeted verification only** (D-074): build, the tests affected by changed identifiers, and one app bundle launch check.

## 2. Current identity inventory (verified, read-only)

| Surface | Current value | Location |
|---|---|---|
| Product name constant | `Simulator Resource Manager` | `Sources/SRMCore/Identity.swift` (`SRMIdentity.productName`) |
| CLI executable | `srm` | `Package.swift`, `SRMIdentity.cliName`, docs |
| Daemon executable | `srmd` | `Package.swift`, app launcher, docs, localized strings |
| App executable / type | `SRMApp`, `SimulatorResourceManagerApp` | `Package.swift`, `Sources/SRMApp/SRMApp.swift` |
| App bundle | `build/Simulator Resource Manager.app` | `scripts/build-app.sh` |
| Bundle identifier | `com.onemsoft.labs.simulator-resource-manager` | `scripts/build-app.sh` |
| `CFBundleName` / `CFBundleDisplayName` | `Simulator Resource Manager` | `scripts/build-app.sh` |
| MCP server name / title | `srm` / `Simulator Resource Manager` | `Sources/SRMMCP/MCPProtocol.swift`, `AgentConfig.swift` (`[mcp_servers.srm]`) |
| State directory | `~/Library/Application Support/SimulatorResourceManager/authority` | `SRMPaths.defaultStateDirectory()` |
| Runtime / socket | `$TMPDIR/srm/srmd.sock`, `srmd.lock` | `SRMPaths` |
| Demo / log dirs | `$TMPDIR/srm-demo`, `$TMPDIR/srm-app` | `DaemonLauncher.swift` |
| UserDefaults keys | `srm.*` | `AppPreferences.swift` |
| Notification ids | `srm.<category>.<subject>`, `srm.test` | `NotificationEngine.swift`, `Notifications.swift` |
| Session labels / client kinds | `srm-cli`, `srm-mcp`, `srm-app-demo` | CLI, MCP, demo scenario |
| Swift package | `SimulatorResourceManager` | `Package.swift` |
| Swift modules | `SRMCore`, `SRMCLI`, `SRMMCP`, `SRMDaemon`, `SRMApp`, `SRMAppCore` + kits | `Package.swift` |
| Localized strings with product name | 2 keys (notification title, test notification) | `Localizable.xcstrings` |
| Docs | 10 occurrences of the old name in 7 files before M5-A (README, `app.md`, `product-vision.md`, templates, decision log, phase-06 report); plus `srm`/`srmd` command examples throughout | `docs/`, `README.md` |
| Repository | `github.com/onemsoft/simulator-resource-manager` (private) | git remote |
| Version | `0.7.0-beta.dev+phase07` | `SRMIdentity.version` |

## 3. Target identity (proposal)

| Surface | Target | Notes |
|---|---|---|
| Product / display name | **Loadvian** | |
| App bundle | `Loadvian.app` | Executable inside stays `Contents/MacOS/SRMApp`: `Loadvian` and `loadvian` would be the same file in one build directory on case-insensitive APFS |
| Bundle identifier | `com.onemsoft.labs.loadvian` (PO decision, D-115) | Permanent once signed and shipped (TCC, notifications, defaults domain) |
| Future daemon LaunchAgent label | `com.onemsoft.labs.loadvian.daemon` | Only relevant when Q-031 is approved |
| CLI | `loadvian` | Approved (D-115). `srm` is generic and historically the name of macOS's secure-remove tool, a poor public command name |
| Daemon | `loadviand` | Approved (D-115) |
| MCP server name / title | `loadvian` / `Loadvian` | Tool names unchanged |
| State directory | `~/Library/Application Support/Loadvian/authority` | Fresh authority, see §6 |
| Runtime / socket | `$TMPDIR/loadvian/loadviand.sock` (+ `.lock`) | ~75 bytes with a typical `$TMPDIR`, under the 104-byte `sun_path` limit; re-check in the existing path-length guard |
| Demo / log dirs | `$TMPDIR/loadvian-demo`, `$TMPDIR/loadvian-app` | |
| Session labels | `loadvian-cli`, `loadvian-mcp`, `loadvian-app-demo` | Labels are informational only |
| Repository | `github.com/onemsoft/loadvian` | GitHub keeps redirects from the old name |
| Homebrew | cask `loadvian` (app), formula `loadvian` (CLI + daemon) | Availability checked at release (Phase 10) |
| Website | `loadvian.com` | |

## 4. Classification

### 4.1 Rename now: step R1, user-facing display identity (low risk)

Candidate for the first implementation step after this plan is approved.

- `SRMIdentity.productName` → `Loadvian`.
- App bundle name, `CFBundleName`, `CFBundleDisplayName` in `scripts/build-app.sh` → `Loadvian`, output `build/Loadvian.app`.
- MCP `serverTitle` → `Loadvian` (title only, `serverName` unchanged in R1).
- The two localized strings that contain the product name (EN/TR).
- About window, menu bar accessibility label, window titles that print the product name.
- README title and intro, `docs/product-vision.md` header, `docs/app.md`/`docs/mcp.md` headings; old name noted once as "formerly".
- Comments that say "working product name, Q-001" updated.

Not touched in R1: executables, bundle id, paths, defaults keys, protocol. Verification: build, EN/TR localization completeness test, identity/MCP handshake tests that assert the title, one bundle launch.

### 4.2 Rename next: step R2, technical identifiers (coordinated, approval required)

Changes things the reference Mac depends on; do it in one step so there is no mixed state.

- Executables `srm` → `loadvian`, `srmd` → `loadviand` (`Package.swift` products, launcher lookup of the bundled daemon, docs, localized strings mentioning `srmd`).
- Compatibility: dev builds may provide `srm`/`srmd` symlinks for one Beta iteration; **no `srm` alias is shipped** in Homebrew or the DMG.
- Bundle id → final value from Q-040. Consequences (accepted, Beta only): new defaults domain (preferences reset), notification permission and menu bar placement asked again.
- MCP `serverName` → `loadvian`; `--print-config` emits the new name; user re-adds the server manually.
- State, runtime, demo and log paths per §3; fresh authority per §6.
- UserDefaults key prefix and notification id prefix → `loadvian.` (the defaults domain changes anyway, so no key migration code).
- Session label strings.

Verification: build; tests that assert paths, executable names, print-config output and identifiers; one manual daemon start/stop through the app in the default namespace (observe only, no activation).

### 4.3 Defer

| Item | When | Why |
|---|---|---|
| GitHub repository rename | Phase 10, right before the visibility change; PO action | Redirects work, but doing it once together with the public launch avoids two announcements; local folder rename is the PO's choice |
| Swift package name `SimulatorResourceManager` → `Loadvian` | With R2 or later | Changes `.build` paths only; low value |
| Homebrew tap/cask/formula, DMG name, notarization | Phase 10 (S-1602, Q-012) | Needs signing identity |
| Website, social preview, screenshots | M5 release prep | Needs final icon |
| Launch at login (`SMAppService`), LaunchAgent label | With S-1803 / Q-031 | Separate approval |
| Copyright headers / LICENSE file | Phase 10 with MIT license file | No headers exist today; see release checklist |

### 4.4 Keep stable (safety)

- Swift module and type names (`SRMCore`, `SRMDaemon`, `SRMPaths`, `SRMIdentity`, …): internal, never user-visible; renaming would touch every file and every test for no user value. Revisit only if a public library API is planned.
- IPC: protocol version (v4), method names, framing, `daemon.hello` negotiation, error codes, JSON keys and `jsonSchemaVersion`.
- MCP tool names, input/output schemas and the approval model.
- SQLite schema (v3), WAL, single-writer authority, instance lock semantics.
- Lease, fence, quarantine and reconciliation semantics; production activation default-off.
- Filesystem safety (`O_NOFOLLOW_ANY`, allow-listed roots, private 0700 folders, 0600 credential files).
- Historical documents (phase reports, decision log, reviews).

## 5. Backward compatibility

There are no public users. The only installation is the PO's reference Mac:

| Dependency on the reference Mac | Impact of R2 | Handling |
|---|---|---|
| Claude Code MCP entry named `srm` pointing at the old binary | Stops working when the binary is renamed or moved | User removes and re-adds with `loadvian mcp --print-config claude-code`; documented in the R2 report; tool never edits it |
| Old state directory `SimulatorResourceManager/authority` | Not read by the new daemon | Left untouched; production activation is already disabled and the pilot device was unenrolled (D-104), so a fresh authority loses no live state |
| App preferences, notification permission | Reset by the new bundle id | Accepted for Beta |
| Scripts or notes calling `srm` | Break | Optional dev-only symlinks for one iteration |

## 6. Authority state

- The new daemon creates `Loadvian/authority` as it does today (0700, leaf only).
- No automatic copy/move of `SimulatorResourceManager/authority`. If the old directory exists, `loadviand run` logs "legacy state directory present, not used and not modified" with its path (implemented, D-115; a CLI status field was not added). Deleting it stays a manual user action (hard safety rule: the tool never deletes).
- An explicit import command is **not** planned; reconsider only if a real need appears (would need its own approval and tests).

## 7. Sequence and gates

| Step | Content | Gate |
|---|---|---|
| M5-A (this package) | Brand records, identity spec, this plan, release checklist | **M5-A review gate** |
| R1 | Display identity (§4.1) | PO approval; targeted tests; commit approval |
| R2 | Technical identifiers (§4.2) after Q-039/Q-040 answered | PO approval; targeted tests; manual reference-Mac steps documented |
| Icon & menu bar glyph | Design per brand spec §5 (S-1611) | PO design review |
| Release assets | Per `docs/release-identity-checklist.md` | Phase 10 release checklist |

## 8. Implementation record (D-115)

- Done: everything in §4.1 and §4.2 except as noted; executable targets `Sources/loadvian`, `Sources/loadviand`; user-facing strings (CLI, MCP descriptions and guidance, app EN/TR catalog) say Loadvian; dispatch queue labels and temporary file prefixes follow the new name.
- Kept: `SRMApp` executable and target, `SimulatorResourceManagerApp` type, package `SimulatorResourceManager` (resource bundle name `SimulatorResourceManager_SRMApp.bundle`), `SRM_BUILD_JOBS` variable.
- Added (safety): `LegacyPaths`, `LegacyAuthorityProbe` (IPCKit); legacy folders in `NamespaceIsolation.ProductionPaths.system.additionalDirectories`; default-namespace start refusal while a legacy daemon runs; startup log line when legacy state is present. Upgrade steps for users: `agent-integration.md#upgrading-from-srm`.
