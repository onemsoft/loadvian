# v1.1.0 authority store fixtures (M8-F.1)

These stores were generated on 2026-12-11 by the **v1.1.0 StateStore code** at the integration commit
`cd0e66b`, the source of the notarized v1.1.0 DMG.

How they were made:
- `Sources/LeaseKit` and `Sources/StateStore` were exported with `git archive` into a scratch package
  (`package.swift.txt`).
- The scratch package ran `generator.swift.txt` as a test:
  `M8F1_FIXTURE_OUT=<dir> swift test --filter M8F1FixtureGenerator`.
- The generator follows the v1.0.0 generator. It adds two schema v5 cleanup-ledger rows: one bound to a
  filesystem identity and one `uncertain` row without one.
- Neither the generator nor the scratch package is part of v1.1.0 or of this package's sources.

Each store was closed normally: the WAL was checkpointed and the `-wal` file left empty. Only the main file is kept.
The fixtures use synthetic identifiers only.

Never edit these files. Tests copy them into temporary directories.

| File | Namespace | Content | SHA-256 |
|---|---|---|---|
| `default-v5.sqlite3` | default | Activation enabled (simulators, workloads); 3 user-enrolled devices in 2 pools (one quarantined); 3 active sessions; 2 active leases; 1 waiting request; 2 idempotency entries; 15 audit events; 2 cleanup-ledger rows | `508d7f6c14639b2954c76b3e44c4352e30174560e34505efcb96ee0c64e872f9` |
| `test-v5.sqlite3` | test | 2 synthetic fixture devices; 3 active sessions and 1 closed session; 2 active leases; 1 waiting request | `9038be26c6b5d7f67b2db432c8729be1a1073797fb87c41a171ccea0659a19c3` |

## Old-binary refusal check

`open-v6-check.swift.txt` was run in the same scratch package as the generator:
`M8F1_V6_STORE=<file> swift test --filter M8F1OpenV6Check`.

The input was a schema v6 test-namespace store, created by the v1.2 development CLI with
`loadvian storage ai projects list --test-namespace --state-dir <scratch>`.

Result on 2026-12-11: the v1.1.0 code reported `unsupportedSchema user_version=6 supported=5`. The file stayed
byte-for-byte unchanged, and no backup was written. The v6 store itself is not kept.
