# Loadvian 1.2.0 — release notes (DRAFT, not published)

> Draft prepared in M8-F.1 (2026-12-11, D-201), corrected in M8-F.2A (D-204–D-207). This is not a release. There is no tag, GitHub Release, Homebrew change, website change or artifact.
>
> Before this text can be used:
> - the production store upgrade is enabled in the signed candidate (RB-F1-01, D-209) but not yet performed on a real installation (M8-F.2C);
> - the real-host verifications V-2107, V-2201, V-2301 and V-2401 must pass in M8-F.2C;
> - the Product Owner must approve the wording.
>
> Statements marked *(to confirm in M8-F.2)* are not yet verified on a real installation. "Verified" below means verified on the reference Mac or in isolated tests as stated; "partially verified" names what is still open.

**Build smarter. Run lighter.** Loadvian 1.2 adds **AI Workspace Intelligence**. It is a read-only view of the disk space used by the AI coding tools on your Mac: where that space is, what kind of data it is, and which parts would need your own review. Loadvian does not delete, move or change AI provider data. In 1.2 it offers **no AI cleanup**.

The last public release was 1.0.0. Version 1.1.0 was never published, so 1.2.0 also includes the 1.1 features (see "Also new since 1.0.0").

## What's new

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

| Provider | Variants detected | Validated versions (2026-12-11) |
|---|---|---|
| Claude | Claude Code (CLI), Claude Desktop | CLI 2.1.337 · Desktop 19.9903.1 |
| Cursor | Cursor (IDE) | 3.34.8 — *partially verified: full real-host inventory pending (V-2201)* |
| Codex | Codex CLI, Codex Desktop | CLI 0.177.0-alpha.2.1 · Desktop 26.1209.21633 — *partially verified: full real-host inventory pending (V-2201)* |

"Validated" means the storage layout was checked against that version on the reference Mac. It is not an endorsement or a partnership. Loadvian is not affiliated with Anthropic, Anysphere or OpenAI.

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

History is recorded **only when you save a scan** (the Save button, or `loadvian storage ai scan --save`). Nothing is scanned or saved automatically. The background Loadvian service keeps the saved snapshots in its local store: aggregate figures per provider family, at most 90 complete and 10 partial snapshots per family, never individual files. A first save shows "insufficient history"; growth appears after a second comparable complete scan, and scans that cannot be compared say why. Saved figures are measured by the app or CLI and checked by the service for format and limits; the service does not measure provider storage itself. You can reset the history at any time; this deletes only Loadvian's own saved measurements. *(Production behaviour to confirm in M8-F.2 after the store upgrade.)*

If the service is not running, or an older Loadvian service is running, the Growth and Projects views say so and nothing is shown or saved.

### Project attribution

You can register a project folder by name. The service stores only its identity (name and location) and checks that the folder exists; it never lists, scans or reports the folder's contents, and removing a registration deletes no files. Attribution of provider data to a project is **probable at most**, never verified: **probable does not mean verified**.

### Reviewing old artifacts

The Review view lists provider files older than a threshold you choose. The default is 90 days.

- In 1.2 the native rule catalog contains **no verified cleanup candidates**. Provider data is managed by the providers themselves, it can be shared by several writers, and its active use cannot be observed safely.
- Rows cannot be selected.
- The preview is never executable.
- **AI cleanup is not available in 1.2**, and Loadvian never deletes provider data automatically.

## Also new since 1.0.0 (from the unpublished 1.1.0)

- **Simulator intelligence.** Every simulator with its runtime, state and management status, plus disk usage measured on request. Includes search and filters.
- **Installed applications.** Read from each simulator's on-disk metadata without booting it.
- **Storage intelligence** by category, with "measured so far" labels.
- **Cleanup planning.** Analysis only: nothing is moved or deleted, and cleanup execution is not part of any release build.

## Privacy and safety

Loadvian never:
- reads the content of provider files, such as conversation transcripts, databases, credentials or configuration values;
- reads the command lines of running processes for AI Workspace. (Other Loadvian features that coordinate builds identify their own trusted command-line tool; see the documentation, TD-M8A-02.)

It displays locations as `~/…` and never shows session identifiers.

Everything stays on your Mac. There is no telemetry, no network request for AI Workspace data, and no remote rules.

Loadvian observes AI tools but never terminates, signals or reconfigures them.

## Upgrade and rollback

- **Upgrade the app as a whole.** It contains the app, the background service and the CLI. Quit Loadvian first and let builds and leases finish.
- On first start the service upgrades its local coordination store to schema 6 in one transaction:
  - from 1.0.0, it keeps the verified copy `authority.pre-v6-from-v3.sqlite3`;
  - from 1.1.0, it keeps `authority.pre-v6-from-v5.sqlite3`.
  
  If the copy cannot be made, nothing is upgraded. *(Production upgrade to be authorized and confirmed in M8-F.2.)*
- **Older versions refuse a 1.2 store safely and never change it.** To roll back, restore the kept copy. This discards everything recorded after the upgrade.
- Step-by-step procedure: [docs/upgrade-and-rollback.md](../../docs/upgrade-and-rollback.md) §6–§8.

## Compatibility

- Requires Apple silicon and macOS 26 or later.
- The service speaks IPC protocol 6, which adds AI history and project methods. Protocols 2–5 keep working, so 1.1 clients are unaffected. A 1.2 app connected to an older service shows history as unavailable; a 1.2 command-line tool needs the 1.2 service. Upgrade the app as a whole.
- The MCP tools are unchanged from 1.1. AI Workspace has no MCP tools.
- Agent compatibility is unchanged:
  - Claude Code is verified as an MCP client.
  - Cursor is partially verified.
  - Codex is not yet verified.

## Known limitations

- Provider layouts are validated for the versions above only. Claude is verified on the reference Mac; real-host inventory of Cursor and Codex is pending (V-2201).
- Scan admission is per macOS user. Loadvian 1.0 and 1.1 do not take part in it.
- The Review list shows at most 200 rows. Use filters to narrow it.
- Growth history needs the background service and is recorded only when you save a scan (see above).
- Some provider locations are not yet covered and are reported as such.
