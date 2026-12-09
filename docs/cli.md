# Developer CLI (`srm`, Phase 01)

`srm` is a temporary name (Q-001) for a **read-only development harness**. It is built with
`swift build` and run from `.build/`; it is not installed globally and starts no daemon.

## Commands

| Command | Reads | Notes |
|---|---|---|
| `srm --help`, `srm --version` | — | |
| `srm status [--json]` | sysctl, `xcode-select -p`, `xcodebuild -version`, `simctl list -j` | Host, Xcode, simulator counts by state, pressure, swap |
| `srm devices list [--json]` | `simctl list -j` | Sorted by runtime identifier, name, UDID |
| `srm runtimes list [--json]` | `simctl list -j` | Sorted by platform, numeric version |
| `srm resources snapshot [--json]` | sysctl, `host_statistics64`, volume resource values | Single shot; no "available memory" figure |

No command accepts a path, a command or a device identifier from the user; nothing typed on the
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
  "toolVersion": "0.1.0-dev+phase01"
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
