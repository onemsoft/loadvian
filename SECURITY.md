# Security Policy

## Supported versions

| Version | Supported |
|---|---|
| 1.0.x | Yes |
| < 1.0 (pre-release builds, `srm`/`srmd`) | No |

## Reporting a vulnerability

Please **do not open a public issue** for security problems. Report them privately through GitHub: **Security → Report a vulnerability** on this repository (private vulnerability reporting). If you cannot use GitHub, email info@onemsoft.com with the subject "Loadvian security" and we will arrange a private channel. Include the version (`loadvian version`), macOS version, steps to reproduce and the impact you observed.

We aim to acknowledge reports within 5 working days and to agree on a disclosure timeline with you. Loadvian is maintained by a small team; there is no bug bounty.

## Scope

Of particular interest:

- Ways for an MCP client or a local process to bypass admission, leasing or user authorization (for example approving its own request, or acting on a device or project that was not enrolled or authorized).
- Paths that could delete or modify files, simulators or processes Loadvian does not own.
- Unix socket or state-directory permission problems (`$TMPDIR/loadvian/`, `~/Library/Application Support/Loadvian/`).
- Leaks of session tokens into output, logs or configuration.

Out of scope: agents or builds that do not use Loadvian (coordination is cooperative by design), and denial of service by a process that already runs as the same user.

## Design notes

Loadvian runs entirely as the logged-in user: no root, no privileged helper, no network listener and no telemetry. Releases are signed with Developer ID and notarized by Apple; verify the published SHA-256 checksum before installing. See [docs/security-model.md](docs/security-model.md).
