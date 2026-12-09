# Developer CLI (`srm`, Phase 01–02)

`srm` is a temporary name (Q-001) for a **read-only development harness**. It is built with
`swift build` and run from `.build/`; it is not installed globally and starts no daemon.

## Commands

| Command | Reads | Notes |
|---|---|---|
| `srm --help`, `srm --version` | — | |
| `srm status [--json]` | sysctl, `xcode-select -p`, `xcodebuild -version`, `simctl list -j` | Host, Xcode, simulator counts by state, pressure, swap |
| `srm devices list [--json]` | `simctl list -j` | Sorted by runtime identifier, name, UDID |
| `srm runtimes list [--json]` | `simctl list -j` | Sorted by platform, numeric version |
| `srm resources snapshot [--json]` | sysctl, `host_statistics64`, volume resource values, `getloadavg` | Single shot; no "available memory" figure |
| `srm resources watch [--interval s] [--count n \| --duration s] [--attribution] [--json]` | host sample each tick; process table every 10 s with `--attribution` | Phase 02. Bounded (default 10 samples); NDJSON with `--json` (one envelope per tick, then a summary envelope); Ctrl-C exits 130 |
| `srm host top [--interval s] [--limit n] [--json]` | libproc (two scans), host snapshot | Phase 02. `data.host` (not attributed) and `data.attribution` (exclusive groups) are separate |
| `srm devices resources [--interval s] [--json]` | `simctl list -j`, libproc | Phase 02. Booted devices only; never boots anything |
| `srm providers list [--json]` | provider detection | Phase 02 |
| `srm providers simslim status [--catalog] [--json]` | `simslim --version` (+ `profiles --json`, `doctor --list --json` with `--catalog`) from fixed absolute locations | Phase 02. Not installed / incompatible are answers (exit 0), not failures |

Options are bounded numbers only (`--interval` 0.5–3600, `--count` 1–10000, `--duration` 1–86400, `--limit` 1–100) and are rejected on commands where they mean nothing. No provider mutation command exists. No command accepts a path, a command or a device identifier from the user; nothing typed on the
command line can become a subprocess argument.

## JSON envelope (`schemaVersion` 1, D-028)

```json
{
  "command": "devices list",
  "data": { "...": "command specific" },
  "errors": [ { "code": "partial_data", "message": "...", "context": {} } ],
  "generatedAt": "2026-12-09T15:30:00Z",
  "ok": true,
  "schemaVersion": 1,
  "tool": "srm",
  "toolVersion": "0.2.0-dev+phase02"
}
```

- Exactly one JSON document on stdout; keys sorted; no ANSI escapes. `data` is omitted on failure.
- Errors are also printed to stderr as `srm: error: <code>: <message>`.
- Every measurement is `{ "value", "unit", "source", "validity", "derivation", "detail"? }`;
  `value` is absent when `validity` is not `valid`. Unknown is never reported as zero.
- Unrecognized simctl states/codes are preserved verbatim (forward compatibility).

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Completed with partial data (see `errors` / `isPartial`) |
| 64 | Usage error |
| 65 | Malformed, empty or truncated source data |
| 69 | Xcode / simctl / CoreSimulator service unavailable |
| 70 | Internal error |
| 75 | Timed out (bounded command) |
| 130 | Cancelled (SIGINT) |

## Side effects to be aware of

`xcrun simctl list` talks to CoreSimulatorService; if the service is not running, launchd may start it
on demand. It does not boot any device. `simctl bootstatus` is deliberately never used (it can boot a
shutdown device).
