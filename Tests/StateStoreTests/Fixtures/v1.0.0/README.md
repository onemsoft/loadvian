# v1.0.0 authority store fixtures (M7-D, D-162)

Generated on 2026-12-11 by the **published v1.0.0 StateStore code** (tag `v1.0.0`,
`1796018a9182c3d7629f26a2c2a636d7e2c14b24`, exported with `git archive`) running `generator.swift.txt` as a test
(`M7D_FIXTURE_OUT=<dir> swift test --filter M7DFixtureGenerator`). The generator is not part of v1.0.0 or of
this package's sources. Each store was closed normally (WAL checkpointed, empty `-wal`); only the main file is kept.
Synthetic identifiers only (fake UDIDs `00000000-0000-4000-8000-…`, `synthetic-*`). Never edit these files:
tests copy them into temporary directories.

| File | Namespace | Content | SHA-256 |
|---|---|---|---|
| `default-v3.sqlite3` | default | activation enabled (simulators, workloads); 3 user-enrolled devices in 2 pools (one quarantined); 3 active sessions, 2 active leases, 1 waiting request; 2 idempotency entries; 15 audit events | `85ae0956c38b6cfbf1f25b78b6cb0ca343f0cffb62a204d371d21991f1e416a4` |
| `test-v3.sqlite3` | test | 2 synthetic fixture devices; 3 active sessions + 1 closed; 2 active leases; 1 waiting request | `02a7bfcabd0607674624fd91bba9af177322cc402fb6c20ebc4520f15b969ad3` |
