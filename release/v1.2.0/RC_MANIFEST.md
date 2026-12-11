# Loadvian 1.2.0 — local release candidate manifest (M8-F.2D, 2026-12-12)

Not published. Installed locally on the reference Mac.

| Item | rc2 (current) | rc1 (superseded, preserved) |
|---|---|---|
| Source | `be978f57e62bbf3737bc2377dca6e9facfeef6b4` | `c3dbe8c3aab6cac888c9ca6c5ca4047e3f350b87` |
| Artifact | `build/release/v1.2.0/rc2-be978f5/Loadvian-1.2.0.dmg` | `build/release/v1.2.0/rc1-c3dbe8c/Loadvian-1.2.0.dmg` |
| Size | 16,747,176 bytes | 16,738,645 bytes |
| SHA-256 | `c35f0183439025cfb0e42d83a203e4c96a8b8e2e60efd51c4d94e5b53fbb96a1` | `3b9e43466328d2a18cbd819f104e644d6b7186e20dcbdf8514c8c82bb085488c` |
| Notarization | `e5b720b6-9048-470a-aab2-e1ebf2b972c0`, Accepted, stapled | `b1538589-4978-4c1a-ac83-0af17304eba2`, Accepted, stapled |
| Evidence | `docs/release-signing.md` §8 | `docs/release-signing.md` §7 |

Common: Developer ID (V8UM4MK8DB), Hardened Runtime, app/CLI/service 1.2.0, IPC 6, schema 6, arm64, macOS 26.0+, AI cleanup execution not in the build.

Production validation (M8-F.2C, D-211/D-212): V-2107, V-2201, V-2301 passed; V-2401 passed (production scope). V-2402 (real growth) is a time-dependent follow-up. Release notes draft: `RELEASE_NOTES.md` (PO wording approval pending). Install/rollback: `docs/upgrade-and-rollback.md` §7–§8.
