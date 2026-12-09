#!/bin/bash
# Phase 01 S-07: capture RAW read-only host outputs for later sanitization.
# Output goes to spikes/phase-01/out/raw/ (git-ignored). Raw files are NOT
# committed; only sanitized copies under benchmarks/tests/fixtures/recorded/ are.
# Read-only: no simulator state changes, no process signals, no recursive scans.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/out/raw"
mkdir -p "$out"
b() { perl -e '$t = shift; alarm $t; exec { $ARGV[0] } @ARGV or exit 127' "$@"; }

b 10 /usr/bin/vm_stat                         > "$out/vm_stat.txt"        2>/dev/null
b 10 /usr/sbin/sysctl vm.swapusage            > "$out/swapusage.txt"      2>/dev/null
b 10 /usr/sbin/sysctl kern.memorystatus_vm_pressure_level > "$out/pressure.txt" 2>/dev/null
b 15 /usr/sbin/iostat -c 2 -w 1               > "$out/iostat.txt"         2>/dev/null
b 15 /usr/bin/top -l 1 -n 15 -o mem -stats pid,mem > "$out/top_mem.txt"   2>/dev/null
b 10 /bin/ps -axo pid=,ppid=,rss=             > "$out/ps_pid_ppid_rss.txt" 2>/dev/null
b 30 /usr/bin/xcrun simctl list -j            > "$out/simctl_list.json"   2>/dev/null
b 10 /usr/bin/sw_vers                         > "$out/sw_vers.txt"        2>/dev/null
b 20 /usr/bin/xcodebuild -version             > "$out/xcodebuild_version.txt" 2>/dev/null
b 10 /usr/bin/xcode-select -p                 > "$out/xcode_select.txt"   2>/dev/null
b 10 /usr/sbin/sysctl hw.memsize hw.ncpu hw.physicalcpu hw.logicalcpu hw.perflevel0.physicalcpu hw.perflevel1.physicalcpu hw.machine hw.model > "$out/hw.txt" 2>/dev/null
b 10 /bin/df -k /                             > "$out/df_root.txt"        2>/dev/null
ls -la "$out" | awk '{print $5, $9}'
