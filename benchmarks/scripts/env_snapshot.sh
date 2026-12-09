#!/bin/bash
# Read-only environment record for benchmark runs. Excludes serial numbers, hardware UUIDs and
# provisioning identifiers. Every command is bounded; failures are reported, never hidden.
# Usage: ./env_snapshot.sh > env.txt
set -u
SRM_SCRIPT_NAME=env_snapshot
. "$(cd "$(dirname "$0")" && pwd)/lib/common.sh"
run() { local t=$1; shift; echo "## $*"; srm_bounded "$t" "$@" 2>&1 || echo "(failed or timed out: rc=$?)"; }
echo "captured_at_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "mono_s=$(srm_mono)"
run 10 /usr/bin/sw_vers
run 5 /usr/bin/uname -m
run 5 "$SRM_SYSCTL" -n machdep.cpu.brand_string hw.model hw.memsize hw.ncpu hw.perflevel0.physicalcpu hw.perflevel1.physicalcpu
run 10 /usr/bin/xcode-select -p
run 30 "$SRM_XCRUN" xcodebuild -version
run 60 "$SRM_XCRUN" simctl list runtimes
if [ -x /opt/homebrew/bin/simslim ]; then run 10 /opt/homebrew/bin/simslim --version; else echo "simslim=not-found-at-/opt/homebrew/bin"; fi
run 10 /usr/bin/pmset -g batt
run 10 /usr/bin/pmset -g
run 5 /usr/bin/uptime
echo "memory_pressure=$(srm_pressure)"
run 5 "$SRM_SYSCTL" vm.swapusage kern.memorystatus_level
run 30 /usr/bin/top -l 1 -n 15 -o mem -stats pid,command,cpu,mem
