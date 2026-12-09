#!/bin/bash
# Shared helpers for benchmark scripts. Bash 3.2 compatible (stock macOS). Source, do not execute.
# Fail-safe conventions:
#   - unknown values are printed as "NA", never as 0
#   - unknown memory pressure is treated as unsafe
#   - every external command is bounded by a timeout

SRM_XCRUN=${SRM_BENCH_XCRUN:-/usr/bin/xcrun}
SRM_SYSCTL=${SRM_BENCH_SYSCTL:-/usr/sbin/sysctl}
SRM_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# Test hooks are honoured only in explicit test mode, so a stray environment variable
# cannot redirect a real run to a different binary.
if [ "${SRM_BENCH_TEST_MODE:-0}" != "1" ]; then
  SRM_XCRUN=/usr/bin/xcrun
  SRM_SYSCTL=/usr/sbin/sysctl
fi

srm_log() { printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${SRM_SCRIPT_NAME:-bench}" "$*" >&2; }
srm_die() { srm_log "ERROR: $*"; exit "${2:-1}"; }

# Monotonic clock in seconds with microsecond resolution (not affected by wall-clock changes).
srm_mono() { perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e 'printf "%.6f\n", clock_gettime(CLOCK_MONOTONIC)'; }

# srm_bounded <seconds> <cmd> [args...]: run a command with a hard timeout (SIGALRM -> exit 142).
srm_bounded() {
  local secs=$1; shift
  srm_is_uint "$secs" || srm_die "srm_bounded: invalid timeout '$secs'" 2
  perl -e '$t = shift; alarm $t; exec { $ARGV[0] } @ARGV or exit 127' "$secs" "$@"
}

srm_is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; *) [ ${#1} -le 9 ] ;; esac; }

# srm_require_uint <name> <value> <min> <max>
srm_require_uint() {
  srm_is_uint "$2" || srm_die "$1 must be an unsigned integer (got '$2')" 2
  [ "$2" -ge "$3" ] && [ "$2" -le "$4" ] || srm_die "$1 must be between $3 and $4 (got $2)" 2
}

# Strict CoreSimulator UDID: canonical 8-4-4-4-12 uppercase hex.
srm_is_udid() { printf '%s' "$1" | grep -Eq '^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'; }

srm_is_label() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_-]{1,40}$'; }

# Kernel memory pressure: prints normal|warn|critical|unknown. Never guesses.
srm_pressure() {
  local raw
  raw=$(srm_bounded 5 "$SRM_SYSCTL" -n kern.memorystatus_vm_pressure_level 2>/dev/null) || { echo unknown; return 0; }
  case "$raw" in
    1) echo normal ;;
    2) echo warn ;;
    4) echo critical ;;
    *) echo unknown ;;
  esac
}

# srm_require_stable_normal <reads> <spacing_seconds>: all reads must be "normal".
srm_require_stable_normal() {
  local n=$1 gap=$2 i=0 p
  while [ "$i" -lt "$n" ]; do
    p=$(srm_pressure)
    [ "$p" = normal ] || { srm_log "preflight: memory pressure is '$p' (read $((i+1))/$n); refusing"; return 1; }
    i=$((i+1))
    [ "$i" -lt "$n" ] && sleep "$gap"
  done
  return 0
}
