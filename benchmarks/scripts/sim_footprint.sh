#!/bin/bash
# Read-only: attribute processes to one simulator UDID and sum their phys_footprint (top MEM column).
# Output CSV row: ts_utc,mono_s,udid,attribution,confidence,root_pid,process_count,footprint_mb,unparsed_count
#   attribution: matched | not_found | ambiguous | error
#   confidence:  high   = exactly one launchd_sim whose argv contains ".../Devices/<UDID>/" (or a set path ending in /<UDID>/)
#                partial= tree found but some processes had no parseable footprint; footprint_mb is a LOWER BOUND
#                none   = attribution failed; footprint_mb is NA (never 0)
# HYPOTHESIS (Phase 01 spike S-01, R-006): launchd_sim argv contains the device data path. Not yet verified.
# Usage: ./sim_footprint.sh <UDID> [--header]
set -u
SRM_SCRIPT_NAME=sim_footprint
. "$(cd "$(dirname "$0")" && pwd)/lib/common.sh"
PS_BIN=${SRM_BENCH_PS:-/bin/ps}; TOP_BIN=${SRM_BENCH_TOP:-/usr/bin/top}
if [ "${SRM_BENCH_TEST_MODE:-0}" != "1" ]; then PS_BIN=/bin/ps; TOP_BIN=/usr/bin/top; fi

UDID=${1:-}
srm_is_udid "$UDID" || srm_die "invalid UDID (expected uppercase 8-4-4-4-12 hex)" 2
[ "${2:-}" = "--header" ] && echo "ts_utc,mono_s,udid,attribution,confidence,root_pid,process_count,footprint_mb,unparsed_count"

ts=$(date -u +%Y-%m-%dT%H:%M:%SZ); mono=$(srm_mono)
row() { printf '%s,%s,%s,%s,%s,%s,%s,%s,%s\n' "$ts" "$mono" "$UDID" "$1" "$2" "$3" "$4" "$5" "$6"; }

table=$(srm_bounded 10 "$PS_BIN" -Ao pid=,ppid=,command= 2>/dev/null) || { row error none NA NA NA NA; exit 0; }
roots=$(printf '%s\n' "$table" | awk -v u="/$UDID/" '
  { pid = $1; cmd = $0; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, "", cmd)
    split(cmd, a, " "); n = split(a[1], p, "/"); if (p[n] == "launchd_sim" && index(cmd, u) > 0) print pid }')
count=$(printf '%s' "$roots" | grep -c . || true)
if [ "$count" -eq 0 ]; then row not_found none NA NA NA NA; exit 0; fi
if [ "$count" -gt 1 ]; then row ambiguous none NA NA NA NA; exit 0; fi
root=$roots

pids=$(printf '%s\n' "$table" | awk -v r="$root" '
  { parent[$1] = $2; all[++n] = $1 }
  END { print r; for (i = 1; i <= n; i++) { x = all[i]; depth = 0
          while (x != "" && x != "0" && x != "1" && depth < 64) { x = parent[x]; depth++; if (x == r) { print all[i]; break } } } }' | sort -u)

mem=$(srm_bounded 30 "$TOP_BIN" -l 1 -stats pid,mem 2>/dev/null | awk -f "$SRM_LIB_DIR/parse_top_mem.awk") || { row error none "$root" NA NA NA; exit 0; }
printf '%s\n' "$pids" > "${TMPDIR:-/tmp}/srm_pids.$$"
result=$(printf '%s\n' "$mem" | awk -F'\t' -v list="${TMPDIR:-/tmp}/srm_pids.$$" '
  BEGIN { while ((getline l < list) > 0) want[l] = 1; nw = 0; for (k in want) nw++ }
  ($1 in want) { seen[$1] = 1; if ($2 == "NA") bad++; else s += $2 }
  END { c = 0; for (k in seen) c++; missing = nw - c
        if (c == 0) printf "NA NA %d\n", nw; else printf "%d %.1f %d\n", c, s, bad + missing }')
rm -f "${TMPDIR:-/tmp}/srm_pids.$$"
set -- $result
if [ "$1" = NA ]; then row error none "$root" NA NA "$3"; elif [ "$3" -gt 0 ]; then row matched partial "$root" "$1" "$2" "$3"; else row matched high "$root" "$1" "$2" "$3"; fi
