# Loadvian 1.3.0 — release notes

> "Verified" below means verified on the reference Mac or in isolated tests, as stated per item.

**Build smarter. Run lighter.** Loadvian 1.3 shows what the simulators, the build output and the AI coding tools on your Mac cost, tells you what is worth doing about it, and lets the agents you connect read the same advice. Loadvian 1.3 deletes nothing.

The last public release was 1.0.0. Versions 1.1.0 and 1.2.0 were never published, so 1.3.0 contains their features too.

## Scope of this release

| Feature | In 1.3.0 |
|---|---|
| Resources, simulators, installed apps, storage | Yes, read-only |
| AI Workspace | Yes, read-only; no AI cleanup |
| Recommendations in the app, the CLI and MCP | Yes, advice only |
| Cleanup plan and preview | Yes, analysis only |
| Cleanup execution | **No.** A release build contains no code that deletes build output or any other file |
| Simulator optimization | Yes, for iOS 26.5 (23F73) iPhone simulators only, after your approval of a preview |
| Simulator optimization on iOS 27.x or on iPad | No; refused as not verified |
| Coordination (leases, workloads, approvals) | Yes, off until you activate it, as in 1.0.0 |

## What's new

### Recommendations

A **Recommendations** page, `loadvian recommendations` and the MCP tool `get_recommendations` show the same report from one engine: what is using memory and disk now, what could be freed, and what cannot be judged because a measurement is missing. Every item names its evidence and whether a value was measured, reported by a tool or unknown. A recommendation never changes anything and opens no approval by itself.

### Simulator optimization

Loadvian can stop background services of one **running** simulator that are not needed for testing, using the optional SimSlim tool. The change lasts until that simulator's next start and writes no setting; restoring is a restart of the simulator, which you do yourself. Each operation needs your approval of a preview in the app or in an interactive terminal; an agent can never start one.

- Verified on iOS 26.5 (23F73) iPhone simulators only. Every other system build and every iPad simulator is refused.
- Every stop command is tied to the start of the simulator you approved. If the simulator is restarted in between, the remaining commands are ended and nothing is stopped in the new start; Loadvian then asks you to check the result.
- A simulator whose last operation did not end is offered that check first, not another optimization.
- Known limit: tying a command to one start relies on behaviour of Xcode's `simctl`, checked with Xcode 27.3. With another Xcode version Loadvian still never reports an unconfirmed result as success, but the protection against a restart in between is not verified there.
- Memory gains differ per simulator and are shown only when Loadvian measured them.

### A redesigned app

One design language for every page, a command palette (⌘K), the service state in the toolbar, and approval and recovery sheets that say what will happen, what cannot be undone and what to do next. English and Turkish.

### Agents can read more, and still decide nothing

Four new read-only MCP tools: `plan_storage_recovery`, `get_recommendations`, `get_ai_workspace` and `get_optimization_eligibility`. No tool can approve, optimize, delete or restore anything.

### AI Workspace Intelligence

A new **AI Workspace** page in the sidebar, plus a summary card on Overview and a link from Storage. It has six views:

- **Overview** shows provider families, installed variants, logical size, reported allocated storage, private storage (where the file system reports it), protected storage and unknown storage.
- **Providers** shows each installed tool, how it was detected, its storage locations, and its coverage (complete, partial or unavailable).
- **Growth** shows growth between comparable complete scans you have saved (see "Growth history").
- **Projects** lets you register project folders and shows *probable* attribution of provider data to them.
- **Review** shows older provider data as review rows. Each row is an aggregated artifact scope (a category within one storage location) with observations, not an individual file. Each has a disposition (verified candidate, review required, protected or unknown) and the reason.
- **Compatibility** shows, per provider, the installed and validated versions, what each capability is based on, and its limitations.

The same engine is available in the command line: `loadvian storage ai providers | scan | review | plan | history | growth | projects`.

### Supported providers

| Provider | Variants detected | Validated versions (2026-12-12) |
|---|---|---|
| Claude | Claude Code (CLI), Claude Desktop | CLI 2.1.337 · Desktop 19.9903.1 with bundled Claude Code 2.1.341 and 2.1.345 |
| Cursor | Cursor (IDE) | 3.34.8 |
| Codex | Codex CLI, Codex Desktop | CLI 0.177.0-alpha.2.1 · Desktop 26.1209.21633 |

"Validated" means that the installed, signed Loadvian 1.2.0 completed one full metadata inventory of the **known storage locations** of exactly these versions on the reference Mac. That is what "verified" covers for metadata inventory, and nothing more:
- root discovery and artifact classification remain *partially verified*: a provider may also store data in locations Loadvian does not know;
- project attribution remains probable at most;
- cleanup planning and cleanup execution are not supported for AI data.

It is not an endorsement or a partnership. Loadvian is not affiliated with Anthropic, Anysphere or OpenAI.

**Other versions.** If an installed version differs from the validated one:
- discovery stays safe and read-only;
- every item stays protected;
- the difference is shown;
- coverage is reported as incomplete;
- no cleanup assumption carries over.

Versions are never promoted automatically. Compatibility rules ship inside the app and are never downloaded.

### Measurement and its limits

- For storage, Loadvian reads **file system metadata only**: names, sizes, dates and types. It never opens provider data files.
- To identify installed versions it reads small, bounded **version metadata** of the provider applications themselves: application `Info.plist` files and package manifests (for example `package.json`). These are not provider data.
- **Allocated is not reclaimable.** Reported allocated storage is what the file system assigns to the files. Deleting a file does not necessarily free that amount. Clones, snapshots and shared blocks can keep space in use.
- **Private storage** (the part not shared with clones) is shown only where the file system reports it. Otherwise it is marked as not available.
- A scan that stops early, for example at its time or entry limit or when a folder cannot be read, is labelled **partial**. A partial sum is never presented as a total.
- Scans are refused while the Mac is under memory pressure or another Loadvian scan is running. Loadvian explains the reason: memory pressure, host resources or the resource policy. It never retries silently.

### Growth history

Growth is computed only between **comparable complete** scans and is never extrapolated. "Old" means *not modified recently*. **Old does not mean unused**: modification time is not a record of last use.

History is recorded **only when you save a scan** (the Save button, or `loadvian storage ai scan --save`). Nothing is scanned or saved automatically. The background Loadvian service keeps the saved snapshots in its local store: aggregate figures per provider family, at most 90 complete and 10 partial snapshots per family, never individual files. A first save shows "insufficient history"; growth appears after a second comparable complete scan, and scans that cannot be compared say why. Saved figures are measured by the app or CLI and checked by the service for format and limits; the service does not measure provider storage itself. You can reset the history at any time; this deletes only Loadvian's own saved measurements. Verified on the reference Mac: saving through the installed service, the first-save baseline with "insufficient history", and persistence across an app and service restart. Measured growth on real data needs a later second comparable scan and is not claimed yet. The command line reports where the figures come from (`measurementOrigin` in JSON: measured by the client, structurally validated by the service, never re-measured).

If the service is not running, or an older Loadvian service is running, the Growth and Projects views say so and nothing is shown or saved.

### Project attribution

You can register a project folder by name. The service stores only its identity (name and location) and checks that the folder exists; it never lists, scans or reports the folder's contents, and removing a registration deletes no files. Attribution of provider data to a project is **probable at most**, never verified: **probable does not mean verified**.

### Reviewing old artifacts

The Review view lists provider files older than a threshold you choose. The default is 90 days.

- In 1.3 the native rule catalog contains **no verified cleanup candidates**. Provider data is managed by the providers themselves, it can be shared by several writers, and its active use cannot be observed safely.
- Rows cannot be selected.
- The preview is never executable.
- **AI cleanup is not available in 1.3**, and Loadvian never deletes provider data automatically.

## Also new since 1.0.0

- **Simulator intelligence.** Every simulator with its runtime, state and management status, plus disk usage measured on request. Includes search and filters.
- **Installed applications.** Read from each simulator's on-disk metadata without booting it.
- **Storage intelligence** by category, with "measured so far" labels.
- **Cleanup planning.** Analysis only: nothing is moved or deleted, and cleanup execution is not part of any release build. The plan lists build folders by class with the reasons and an upper bound of their size.

## Privacy and safety

Loadvian never:
- reads the content of provider files, such as conversation transcripts, databases, credentials or configuration values;
- reads the command lines of running processes for AI Workspace. (Other Loadvian features that coordinate builds identify their own trusted command-line tool; see the documentation, TD-M8A-02.)

It displays locations as `~/…` and never shows session identifiers.

Loadvian sends nothing over the network. There is no telemetry, no account and no remote rules.

**If you connect an AI agent.** `loadvian mcp` gives tool results to the MCP client you configured, and that client normally sends them to its model provider. Results can contain simulator names and identifiers, project names and build identities given to Loadvian, names and versions of installed developer and AI tools, storage sizes per category, and memory, CPU and disk figures. They never contain file contents, AI conversations, credentials, process arguments or full paths. If you do not want this, do not register the server with that client; the app and the command line work without it.

Loadvian observes AI tools but never terminates, signals or reconfigures them.

## Upgrade and rollback

- **Upgrade the app as a whole.** It contains the app, the background service and the CLI. Quit Loadvian first and let builds and leases finish.
- The store schema is 6, as in the unpublished 1.2.0. From 1.0.0 the service upgrades its local coordination store in one transaction on first start and keeps the verified copy `authority.pre-v6-from-v3.sqlite3`. If the copy cannot be made, nothing is upgraded.
- Verified in isolated tests with the released 1.0.0 store format, not on a physical 1.0.0 installation.
- **Older versions refuse a newer store safely and never change it.** To roll back, restore the kept copy. This discards everything recorded after the upgrade.
- Step-by-step procedure: [docs/upgrade-and-rollback.md](../../docs/upgrade-and-rollback.md).

## Download and verification

| Item | Value |
|---|---|
| File | `Loadvian-1.3.0.dmg` (20,048,687 bytes), signed with Developer ID, notarized by Apple and stapled |
| SHA-256 | `4478e91a8aae84140a2860916df74579ba7341efa248d19f7e8d4b082eb15b6b` |
| Built from | source commit `0510304b143842bb4a8e91a8bc0e7a2351cf2123` |
| Tag `v1.3.0` | commit `3663bdee06e5b2329a574d36d0617bfb2ca3b889`; it differs from the build commit in documents and packaging metadata only |

Check the download with `shasum -a 256 -c Loadvian-1.3.0.dmg.sha256`.

## Compatibility

- Requires Apple silicon and macOS 26 or later. Tested on macOS 27.3.1 with Xcode 27.3.
- The service speaks IPC protocol 8; protocols 2–7 keep working. An app connected to an older service shows the newer views as unavailable and says why. Upgrade the app as a whole.
- MCP clients:

| Client | Status |
|---|---|
| Claude Code | Verified (2.1.355): tools found and called from an agent session |
| Codex | Partially verified (0.180.0-alpha.5): tools found and called by the client; no agent session tested |
| Cursor | Not verified (3.36.4): an earlier version read the configuration; no tool call confirmed |

## Known limitations

- Simulator optimization: iOS 26.5 (23F73) iPhone simulators only. Tying a stop command to one start of the simulator relies on behaviour of Xcode's `simctl`, checked with Xcode 27.3 only; a result that cannot be confirmed is reported as uncertain, never as success.
- Cleanup execution is not part of this release.
- Not yet checked by hand in the installed app: VoiceOver and full keyboard use, the cleanup review screens in English, and agent sessions in Cursor.

- Provider layouts are validated for the versions above only, and only for their known storage locations.
- Figures from the reference Mac are examples of what Loadvian can measure, not a benchmark: duration and sizes depend on each Mac.
- Scan admission is per macOS user. Loadvian 1.0 does not take part in it.
- The Review list shows at most 200 rows. Use filters to narrow it.
- Growth history needs the background service and is recorded only when you save a scan (see above).
- Some provider locations are not yet covered and are reported as such.
