# Roadmap

This is the public roadmap. It describes direction, not commitments or dates.

## v1.0.0 — first public release

Released December 10, 2026: [GitHub Release](https://github.com/onemsoft/loadvian/releases/tag/v1.0.0) · [loadvian.com](https://loadvian.com/).

Native app and menu bar, background coordination service, CLI, local MCP server, admission policy, exclusive simulator leases, user-authorized builds, read-only storage summary. See [CHANGELOG.md](CHANGELOG.md).

## Next (v1.x candidates)

- End-to-end verification with Codex and completed verification with Cursor.
- Lower idle CPU use of the background service.
- Native macOS widgets (WidgetKit).
- Read-only per-process disk I/O and swap activity.
- Deeper storage insight: AI workspace and runtime storage, simulator and storage growth over time.
- Broader measurements: more Macs, normal memory pressure, repeated runs.

## Later (under consideration)

- Approval-gated cache cleanup with before/after results (Trash-first, never silent).

## Not planned for v1

Android emulators, cloud or remote device farms, accounts, subscriptions, telemetry.

Ideas and feedback: open a [feature request](https://github.com/onemsoft/loadvian/issues/new/choose).
