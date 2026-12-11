# Loadvian 1.1.0 — final release candidate (not published)

> Final candidate for Product Owner installation acceptance (M7-D, D-160, D-165). Not a public release: no tag, no GitHub Release, no Homebrew change, no website change.

**Build smarter. Run lighter.** Loadvian 1.1 makes simulators, the apps installed on them and developer storage visible, so you can see where memory and disk go before you decide anything. Storage Intelligence and Cleanup Planning do not move or delete developer files; active management (enrolled simulators, authorized builds) stays off until you turn it on, as in 1.0.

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

1. Let active builds, tests and workloads finish and release simulator leases. Then quit Loadvian (this stops the background service it started). Check that no `loadviand` runs: `pgrep -fl loadviand`.
2. Install 1.1.0 over 1.0.0 and open it.
3. On first start the service upgrades its store (schema 3 → 5) in one transaction and keeps `authority.pre-v5-from-v3.sqlite3` (verified, owner-only) beside it. Active sessions, leases and queued requests from 1.0 end at the upgrade; enrolled simulators, activation and history are kept.

Rollback to 1.0.0 and mixed-version behaviour: [docs/upgrade-and-rollback.md](../../docs/upgrade-and-rollback.md). 1.0.0 refuses a 1.1 store safely and never changes it; restoring the kept copy discards everything recorded after the upgrade.

## Compatibility

- Upgrade the app and the service together. Verified: the 1.0 CLI and the 1.0 MCP server (read-only tools) work against a 1.1 service; the 1.1 CLI and MCP server are refused by a 1.0 service without changes. The 1.0 app against a 1.1 service was not tested. Full matrix: [docs/upgrade-and-rollback.md §3](../../docs/upgrade-and-rollback.md).
- Requirements unchanged: Apple silicon, macOS 26 or later.

## Agent compatibility

Unchanged from 1.0.0: Claude Code verified, Cursor partially verified, Codex not yet verified. The MCP server still has no cleanup or deletion tools.

## Known limitations

- Installed-app layout verified on iOS 26.5 simulators only.
- Sizes are estimates until measured; partial measurements are labelled and never presented as totals.
- Cleanup is planning only (see above).
- Coordination covers only participating agents configured to use Loadvian.
- No new performance benchmark was run for 1.1; the 1.0.0 overhead figures are not restated for this version.
- Cleanup execution, irreversible simulator deletion and WidgetKit are deferred.

## Install

1. Download `Loadvian-1.1.0.dmg` and `Loadvian-1.1.0.dmg.sha256`.
2. Verify: `shasum -a 256 -c Loadvian-1.1.0.dmg.sha256` → `Loadvian-1.1.0.dmg: OK`
3. Follow "Upgrade from 1.0.0" above.

SHA-256: `0d2983a269690c7c68c1210c199793d7dbbf5b60012c5e1efc2d4d5bfe4b11a0` · Size: 12,071,262 bytes · Signed with Developer ID, notarized and stapled. Source commit `cd0e66b`.
