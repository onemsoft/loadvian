# Recorded fixtures (Phase 01, spike S-07)

Captured read-only on the reference host (MacBook Pro M4, Mac16,1, 16 GB, macOS 27.2.1 build 26B131,
Xcode 27.2 build 27B52) on 2026-12-09 by `spikes/phase-01/capture_fixtures.sh`, while kernel memory
pressure was WARN (level 2) and swap was ~92 % occupied. They are a single point-in-time sample, not a
baseline.

| File | Command | Sanitization |
|---|---|---|
| `vm_stat.txt` | `vm_stat` | none needed (counters only) |
| `swapusage.txt` | `sysctl vm.swapusage` | none needed |
| `iostat.txt` | `iostat -c 2 -w 1` | none needed (3 disks: exercises the multi-disk path) |
| `top_mem.txt` | `top -l 1 -n 15 -o mem -stats pid,mem` | none needed (PIDs and sizes only, no process names) |
| `ps_pid_ppid_rss.txt` | `ps -axo pid=,ppid=,rss=` | none needed (numbers only, no names or arguments) |

The simulator inventory capture (`xcrun simctl list -j`) is stored as
`Tests/SimulatorKitTests/Fixtures/recorded-simctl-list.json`, sanitized by
`spikes/phase-01/tools/sanitize_simctl.py` (all UDIDs replaced by deterministic fake UDIDs
`FA4E0000-0000-4000-8000-0000000000NN`; `/Users/<name>` replaced by `/Users/USER`).

Raw, unsanitized captures stay in `spikes/phase-01/out/` which is git-ignored.
