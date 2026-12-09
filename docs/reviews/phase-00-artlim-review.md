# Phase 00 Review — Artlim (ChatGPT)

Date: 2026-12-09 · Reviewer: Artlim (ChatGPT), product strategy and architecture review · Verdict: **CONDITIONAL GO**
Direction: continue an independent native macOS product under Onemsoft Labs; focus on host-wide resource intelligence, resource-aware orchestration, storage intelligence, safety and native integration; competitive differentiation checkpoint at the end of Phase 02.

Severity scale (assigned by the engineering response; the review did not assign severities): **High** = could cause data loss, wrong device handling or unsafe actions; **Medium** = wrong decisions or misleading data; **Low** = documentation or design clarity.

Verification methods used in Phase 00-A: **FT** = fixture test in `benchmarks/tests/run_tests.sh` (fake binaries, no real simulator calls), **SC** = syntax check (`bash -n`, `py_compile`), **DR** = documentation review. No live simulator, build or cleanup was executed.

## Findings

### R-001 — Benchmark execution safety
- **Finding:** `scenario_single_sim.sh` lacked bounded boot/bootstatus, continuous pressure protection, robust signal handling, idempotent cleanup, ownership verification and recovery.
- **Severity:** High.
- **Resolution:** Rewritten. Validated numeric parameters with ranges; strict uppercase UDID; preflight (runtime, device type, no other booted devices, disk floor, 5 consecutive normal pressure reads); `intent`/`created` ownership journal; bounded create/boot/bootstatus/shutdown/delete/list; pressure watchdog aborting on critical or 3 consecutive unknown reads; INT/TERM/HUP/EXIT traps with long waits backgrounded so traps fire immediately; idempotent cleanup that deletes only after ownership re-verification and confirmed shutdown; `recover_benchmarks.sh` (dry-run default). User devices are never touched.
- **Verification:** FT (refuse without approval, invalid parameters, preflight warn/unknown pressure, other booted device, dry-run, full fake run with exact journal sequence, critical pressure mid-run → abort + cleanup, ownership mismatch → no delete, recovery dry-run and apply), SC.
- **Remaining risk:** Not yet exercised against real `simctl` (timing, exit codes, output format). A device created in the window between `simctl create` returning and the `created` journal write is recoverable only through the `intent` row by exact unique name. A SIGKILL of the script cannot run cleanup (recovery script covers it).
- **Phase:** 00-A (done in scripts); live validation in the approved benchmark step.

### R-002 — Unknown pressure handling
- **Finding:** `storage_sizes.sh` treated an unreadable pressure sysctl as normal and offered `--force-under-pressure`.
- **Severity:** High.
- **Resolution:** Unknown or invalid readings → `unknown` → refuse (exit 3). Override flag removed. Pressure re-checked before every category and every second during `du`; unsafe pressure stops `du`, marks remaining rows `skipped_pressure`/`aborted_pressure`, exit 3. Same fail-safe rule in the product design (`resource-policy.md` §5 step 3).
- **Verification:** FT (unknown → refuse without any `du` call; warn → refuse; force flag rejected; pressure rising mid-scan → abort), SC.
- **Remaining risk:** Coarse 1 s check interval; `du` may run up to 1 s after pressure changes.
- **Phase:** 00-A.

### R-003 — Policy evaluation order
- **Finding:** REUSE was evaluated before critical pressure and other hard gates; automatic starvation-escape boots existed.
- **Severity:** High.
- **Resolution:** Request kinds (`CONTINUE`, `REUSE_IDLE`, `START_ON_BOOTED`, `BOOT_NEW`, `BUILD`). New order: engine health → validity → snapshot validity/unknown pressure → device certainty → critical pressure → disk floor → hard limits → warn pressure → cooldown → prefer reuse → allow. Under critical pressure only `CONTINUE` passes and may not expand scope. Starvation-escape boots removed; starvation is reported instead. Thresholds remain hypotheses.
- **Verification:** DR (`resource-policy.md` §2–8). Property tests planned for Phase 05.
- **Remaining risk:** Thresholds unvalidated; `REQUEST_USER_APPROVAL` under warn depends on a trusted approval surface.
- **Phase:** Design 00-A; implementation 05.

### R-004 — State corruption and recovery
- **Finding:** Phase 00 proposed renaming a corrupted DB and rebuilding from `simctl`, resuming normal admission.
- **Severity:** High.
- **Resolution:** Operating modes `normal` / `degraded` / `recovery`. Corruption → preserve files with checksums, observe-only, admission suspended, all managed devices quarantined, explicit user-initiated recovery reconciling against an append-only ownership journal. Uncertain devices are never granted.
- **Verification:** DR (`architecture.md` §5, `security-model.md` §4). Fault-injection tests planned for Phase 04.
- **Remaining risk:** Same-user processes can still tamper with both DB and journal (detected, not prevented).
- **Phase:** Design 00-A; implementation 04.

### R-005 — Local authorization boundary
- **Finding:** Same-UID socket checks were presented as if they isolated agents; MCP clients could gain destructive authority via reconnect or CLI.
- **Severity:** High.
- **Resolution:** Threat model rewritten: same-user processes cannot be isolated by socket permissions. Evaluated peer UID/PID/audit token, code-signing checks, session binding, message size/rate/time limits, replay protection, approval token binding and trusted approval surfaces. Rules: destructive operations never via MCP or non-interactive CLI; single-use approval tokens from a trusted surface; no inherited rights on reconnect; **destructive functionality disabled until a trusted approval surface exists**.
- **Verification:** DR (`security-model.md` §2–3).
- **Remaining risk:** A malicious same-user process with accessibility or terminal control can still drive the GUI/TTY; documented as out of reach.
- **Phase:** Design 00-A; protocol limits 04; approval surface 06 (or approved TTY flow, Q-016).

### R-006 — Simulator process attribution
- **Finding:** UDID → `launchd_sim` mapping was an unvalidated assumption; missing attribution could appear as zero.
- **Severity:** Medium.
- **Resolution:** Spike S-01 defined (`roadmap.md`). Attribution states `matched/high`, `matched/partial`, `not_found`, `ambiguous`, `error`; footprint `NA` unless matched. `sim_footprint.sh` implements this contract.
- **Verification:** FT (matched/partial with lower bound, not found → NA, ambiguous, malicious UDID rejected).
- **Remaining risk:** The argv-path hypothesis may be wrong on macOS 27; needs an already booted or approved disposable device.
- **Phase:** 01 (spike).

### R-007 — DerivedData isolation
- **Finding:** Default "shared DerivedData" could let different projects/worktrees write the same build directories.
- **Severity:** Medium.
- **Resolution:** Stable build identity (project/worktree + scheme + configuration class) in a managed root; exclusive per-identity lock; per-agent isolation opt-in; conflicting configurations get separate identities; Xcode's default DerivedData and projects are never modified.
- **Verification:** DR (`resource-policy.md` §10.1). Spike S-08 (read-only identity derivation).
- **Remaining risk:** First build per identity is cold; cost measured in B5.
- **Phase:** Design 00-A; implementation 05.

### R-008 — Storage measurement semantics
- **Finding:** `du -skx` output was labelled as logical size.
- **Severity:** Medium.
- **Resolution:** Labels corrected everywhere; five separate fields (logical, allocated, APFS private, estimated reclaimable range, observed free-space delta); unknown stays unknown; private size is not exact reclaimable space. Script outputs `logical_kib=NA`, `allocated_kib` from `du`, `private_kib=NA`.
- **Verification:** FT (header fields, allocated from `du`, logical NA, absent dirs NA), DR.
- **Remaining risk:** None for labels; correctness of Swift measurement to be validated in Phase 03.
- **Phase:** 00-A (docs/scripts); 03 (implementation).

### R-009 — IPC simplification
- **Finding:** Two transports (Unix socket + XPC) without a concrete requirement.
- **Severity:** Low.
- **Resolution:** One versioned Unix socket transport for all initial clients; transport-independent protocol; XPC deferred (D-013).
- **Verification:** DR (`architecture.md` §6).
- **Remaining risk:** launchd socket activation for Homebrew installs unverified (spike S-06).
- **Phase:** Design 00-A; implementation 04.

### R-010 — Trash and disk reclamation
- **Finding:** Trash operations could be reported as reclaimed space; simctl irreversibility not distinguished.
- **Severity:** Medium.
- **Resolution:** Trash is reversible and usually reclaims nothing on the same volume; never reported as reclaimed; the tool never empties Trash; `simctl delete/erase/runtime delete` labelled irreversible. Path traversal/TOCTOU protections reviewed (fd-relative walks, `O_NOFOLLOW`, inode re-check, same-volume, hard-link handling).
- **Verification:** DR (`storage-safety.md` §2, §4).
- **Remaining risk:** `O_NOFOLLOW_ANY` availability on macOS 26 unverified; residual race windows documented per operation.
- **Phase:** Design 00-A; implementation 03.

### R-011 — Benchmark measurement quality
- **Finding:** Scripts lacked CPU, swap rates, disk I/O, actual intervals, monotonic durations, failed-sample tracking, attribution confidence and units; missing values could become zero.
- **Severity:** Medium.
- **Resolution:** `sample_host.sh` records monotonic time, actual interval, status + failed list, pressure, swap, all `vm_stat` counters, CPU split and disk throughput (`iostat`), load; `summarize.py` derives rates from monotonic deltas, counts missing values, reports interval quality and attribution confidence; parsers moved to testable awk files.
- **Verification:** FT (parsers on fixtures incl. empty/garbage input, NA propagation, partial rows on iostat failure, rate computation, invalid duration), SC.
- **Remaining risk:** Parser fixtures are synthetic; recorded host fixtures planned (S-07). Per-process CPU/disk I/O deferred to the Swift sampler.
- **Phase:** 00-A; S-07 in 01.

### R-012 — Disposable benchmark devices
- **Finding:** The script cloned an arbitrary user device and trusted a name prefix.
- **Severity:** High.
- **Resolution:** Fresh device from explicit device type + installed runtime; cloning only from UDIDs in `approved-templates.txt` (empty by default); ownership by journal match on exact UDID + name + type + runtime.
- **Verification:** FT (unapproved template rejected with no clone call; journal entry pointing at a user device is not trusted by recovery; only the created UDID is deleted).
- **Remaining risk:** Journal file is writable by any same-user process.
- **Phase:** 00-A.

### R-013 — Lease expiration and quarantine
- **Finding:** Lease expiry was treated as device availability.
- **Severity:** High.
- **Resolution:** Lease lifecycle separated from device availability (`available`, `leased`, `reconciling`, `quarantined`, `resetting`, `unmanaged`); leftover xcodebuild/XCTest/simctl activity keeps the device out of the pool; never automatically released, erased, deleted, shut down or reassigned while uncertain. Cooperative enforcement boundary documented: fence tokens protect only managed operations.
- **Verification:** DR (`simulator-leasing.md` §2, §6).
- **Remaining risk:** Detection of leftover workload depends on S-01 attribution quality.
- **Phase:** Design 00-A; implementation 04.

### R-014 — Resource estimation
- **Finding:** Free memory and swap occupancy were used too directly; "available memory" estimates could double-count; absence of simulators could be read as spare capacity.
- **Severity:** Medium.
- **Resolution:** Kernel pressure is the primary signal, swap-out rate dynamic secondary, free memory and swap occupancy informational, available-memory estimates not used for admission, attribution possibly incomplete. Startup and stale-snapshot handling defined for validation (S-05).
- **Verification:** DR (`resource-policy.md` §3, §6).
- **Remaining risk:** Signal behaviour under swap saturation not yet observed with the product.
- **Phase:** Design 00-A; validation 01–02.

## Summary matrix

| ID | Severity | Status | Verification | Phase |
|---|---|---|---|---|
| R-001 | High | Resolved in scripts | FT, SC | 00-A (live validation later) |
| R-002 | High | Resolved | FT, SC | 00-A |
| R-003 | High | Resolved in design | DR | 05 |
| R-004 | High | Resolved in design | DR | 04 |
| R-005 | High | Resolved in design; destructive features disabled | DR | 04/06 |
| R-006 | Medium | Contract in script; spike defined | FT | 01 |
| R-007 | Medium | Resolved in design | DR | 05 |
| R-008 | Medium | Resolved | FT, DR | 00-A / 03 |
| R-009 | Low | Resolved in design | DR | 04 |
| R-010 | Medium | Resolved in design | DR | 03 |
| R-011 | Medium | Resolved in scripts; recorded fixtures pending | FT, SC | 00-A / 01 |
| R-012 | High | Resolved | FT | 00-A |
| R-013 | High | Resolved in design | DR | 04 |
| R-014 | Medium | Resolved in design | DR | 01–02 |
