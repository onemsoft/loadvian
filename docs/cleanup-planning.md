# Cleanup Planning (dry run)

Status: Phase 03. Implemented in `CleanupPlanner` and `loadvian storage plan`. **A plan is a data structure, not a command.** No cleanup executor exists in this phase.

## 1. Plan structure

| Field | Meaning |
|---|---|
| `schemaVersion` | 2 (Phase 03 acceptance: reason codes, no lower bound). Decoding any other version fails instead of misreading it |
| `planID` | `plan-` + FNV-1a-64 over snapshot, rules version, filter and entry dispositions (deterministic) |
| `rulesVersion` | `phase03-rules-2` |
| `inventorySnapshotID` | Snapshot the plan was derived from |
| `executable` | **Always `false`**: no initializer accepts another value and the decoder forces `false` [V: `testDecodedPlanCanNeverBecomeExecutable`] |
| `filter` | Requested categories (empty = all) |
| `entries[]` | itemID, category, label, `~/…` location, disposition, risk, `reasons` (`[{code, args}]`, R-016), protectionReasons, allocated bytes, reclaimable upper bound, `reversible: false`, `reversibility` code, recreation costs, `requiredAuthorization` code |
| `totals` | Candidate count, reclaimable **upper bound** (candidates only, saturating; no lower bound, R-015), review / protected / insufficient-evidence counts |
| `notes` | Codes: `preview_only`, `candidates_not_authorized`, `trash_does_not_reclaim`, `inventory_not_measured`, `activity_stale` |

Entries are sorted by (disposition, category, itemID) so the same inventory always gives byte-identical plans. [V: `testPlanIsDeterministic`]

## 2. Dispositions

Evaluated in order:

1. `protected` — item protection is `protected` (device data, runtimes, archives, CoreSimulator caches, SwiftPM configuration, active build/test/simulator).
2. `insufficient_evidence` — measurement not complete, or risk `unknown`.
3. `requires_manual_review` — protection `requires_review`, attribution `ambiguous`/`unknown`, or risk `high`.
4. `potential_candidate` — everything else. Only these contribute reclaimable ranges.

`potential_candidate` means "could be proposed later", not "safe to delete".

## 3. Risk baseline

| Risk | Categories |
|---|---|
| low | simulator logs, simulator temp, Xcode caches, DerivedData index, DerivedData logs, XCTest device clones, preview devices |
| medium | DerivedData products / intermediates / other / packages / shared caches, SwiftPM cache, XCTest results, device support |
| high | simulator device data |
| protected | runtimes, CoreSimulator caches (dyld shared cache), Xcode archives, SwiftPM configuration |
| unknown | unknown developer storage (e.g. `Xcode/Products`) |

Risk is raised by protection reasons (e.g. `possible_active_build`, `stale_observation`). `reversible` is always `false`: Trash is reversible only until emptied, and the tool will never empty Trash; simctl and unlink operations are irreversible.

## 4. Behaviour by pressure

- `normal` + explicit `storage plan`: detailed scan, then plan.
- `warning` / `critical` / `unknown`: the detailed scan is refused (`unsafe_conditions` in `errors`), the plan is still produced from the lightweight inventory, all sized entries become `insufficient_evidence`, candidate count 0, exit 1. [V: `Phase03CLITests.testPlanPreviewIsNonExecutable`]

## 5. What a future executor must do [P]

Not implemented; recorded for Phase 04+ and the approval-surface decision (Q-016):
- Accept only a plan whose `planID` it re-derives from a fresh inventory, plus a single-use approval token from a trusted surface (D-017). TTY confirmation alone is not sufficient.
- Re-validate every entry immediately before acting (`(dev, ino)`, not a symlink, same volume, still eligible, no activity); skip on drift.
- Prefer `simctl` for simulator artefacts; Trash-first for files; report "moved to Trash (no space reclaimed)" separately from observed free-space deltas.
- Append plan, approval and per-item results to the audit log.

## 6. Forbidden strings

Plans contain no shell commands. A test asserts the JSON never contains `rm -`, `simctl delete`, `simctl erase`, `runtime delete`, `unlink`, `trashItem`, `removeItem` or `sudo`. [V: `testPlanContainsNoDestructiveCommands`]

## 7. Language-independent reasons (R-016, D-047)

Every explanation in plan and inventory JSON is a `StorageReasonCode` (snake_case, stable, never renamed) with optional string arguments that are identifiers or counts, never prose or paths:

```json
{ "code": "measurement_incomplete", "args": { "reasons": "duration_budget" } }
{ "code": "category_baseline", "args": { "category": "derived-data-index" } }
```

English text is produced only by the CLI presentation layer (`StorageReasonText`, an exhaustive switch, so a new code cannot ship without English); Turkish arrives with CLI localization in Phase 07 (D-045). `Measured.detail` strings remain free-form diagnostics outside this contract (documented limitation). The DerivedData hash match adds `attribution_heuristic` (R-018): it explains attribution and authorizes nothing.
