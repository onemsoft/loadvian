# Loadvian 1.1.0 — DRAFT (release candidate, not published)

> Draft for Product Owner review (M7-D, D-160). Not a public release: no tag, no GitHub Release, no Homebrew change. Checksum and notarization lines are filled in only for the accepted, notarized artifact.

**Build smarter. Run lighter.** Loadvian 1.1 makes simulators, the apps installed on them and developer storage visible, so you can see where memory and disk go before you decide anything. It still changes nothing on your Mac on its own.

## What's new

- **Simulator intelligence:** every simulator with its runtime, state, availability, management status and on-request disk usage; search, state segments, runtime and device-type filters and a "More Filters" menu; runtime sizes and which devices use them.
- **Installed applications:** apps installed on a simulator, read from the simulator's own on-disk metadata without booting it. Package and data sizes are measured only when you ask, and every value says whether it is reported, measured or unknown. Possible UI test runners are grouped apart.
- **Storage intelligence:** developer storage by category (simulator devices, DerivedData, test results, developer caches, Xcode archives) with "measured so far" labels when a folder could not be fully measured.
- **Cleanup planning (analysis only):** a review that lists cleanup opportunities with estimated sizes and why each one is or is not eligible. In 1.1 this is planning only: nothing is moved, deleted or changed, and no space is recovered.
- **Upgrade safety:** before the first 1.1 start upgrades the local coordination store, Loadvian keeps a verified copy of the previous store next to it (see Upgrade).

## Not in 1.1

- Cleanup execution (moving DerivedData to the Trash, deleting unavailable simulators) is not part of this version. It stays disabled in every release build and is deferred to a later version after further review.
- WidgetKit widgets remain a later candidate.

## Upgrade from 1.0.0

1. Quit Loadvian (this stops the background service it started). Check that no `loadviand` runs: `pgrep -fl loadviand`.
2. Install 1.1.0 over 1.0.0 and open it.
3. On first start the service upgrades its store (schema 3 → 5) in one transaction and keeps `authority.pre-v5-from-v3.sqlite3` (verified, owner-only) beside it. Active sessions, leases and queued requests from 1.0 end at the upgrade; enrolled simulators, activation and history are kept.

Rollback to 1.0.0 and mixed-version behaviour: [docs/upgrade-and-rollback.md](../../docs/upgrade-and-rollback.md). 1.0.0 refuses a 1.1 store safely and never changes it; restoring the kept copy discards everything recorded after the upgrade.

## Compatibility

- 1.0 app, CLI and MCP clients keep working against a 1.1 service.
- The 1.1 app can read a still-running 1.0 service; the 1.1 CLI and MCP server need the 1.1 service.
- Requirements unchanged: Apple silicon, macOS 26 or later.

## Agent compatibility

Unchanged from 1.0.0: Claude Code verified, Cursor partially verified, Codex not yet verified. The MCP server still has no cleanup or deletion tools.

## Known limitations

- Installed-app layout verified on iOS 26.5 simulators only.
- Sizes are estimates until measured; partial measurements are labelled and never presented as totals.
- Cleanup is planning only (see above).
- Coordination covers only participating agents configured to use Loadvian.

## Install

`Loadvian-1.1.0.dmg` — SHA-256: _to be filled for the notarized artifact_ · Signed with Developer ID · Notarization: _pending PO approval_.
