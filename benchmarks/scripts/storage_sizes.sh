#!/bin/bash
# Read-only developer-storage inventory -> TSV on stdout. Bash 3.2 compatible.
#
# Measurement semantics (R-008):
#   allocated_kib  = `du -skx` = ALLOCATED blocks on this volume (APFS clones counted in full for every
#                    reference; sparse files counted by allocated blocks). It is NOT logical size and
#                    NOT reclaimable space.
#   logical_kib    = not measured by this script -> NA (the product measures it via URLResourceValues).
#   private_kib    = not measured by this script -> NA (product: getattrlist ATTR_CMNEXT_PRIVATESIZE).
#   reclaimable    = never estimated here.
#
# Pressure safety (R-002): runs only while kernel memory pressure is "normal". Unknown or invalid
# readings are treated as unsafe. Pressure is re-checked before every category and by a watchdog
# during each `du`; on unsafe pressure the scan aborts, remaining rows are marked "skipped_pressure"
# and the exit code is 3. There is no override flag.
#
# Usage: ./storage_sizes.sh [per_category_timeout_seconds 10..600, default 120] > storage.tsv
set -u
SRM_SCRIPT_NAME=storage_sizes
. "$(cd "$(dirname "$0")" && pwd)/lib/common.sh"
DU_BIN=${SRM_BENCH_DU:-/usr/bin/du}; ROOT=${SRM_BENCH_HOME:-$HOME}
if [ "${SRM_BENCH_TEST_MODE:-0}" != "1" ]; then DU_BIN=/usr/bin/du; ROOT=$HOME; fi

TMO=${1:-120}
srm_require_uint per_category_timeout "$TMO" 10 600

p=$(srm_pressure)
[ "$p" = normal ] || { srm_log "memory pressure is '$p'; refusing to start (fail-safe)"; exit 3; }

H="$ROOT/Library"
printf 'category\tpath\tlogical_kib\tallocated_kib\tprivate_kib\tentries\tstatus\n'
aborted=0
for p in "$H/Developer/CoreSimulator/Devices" "$H/Developer/CoreSimulator/Caches" "$H/Developer/Xcode/DerivedData" \
         "$H/Developer/Xcode/Archives" "$H/Developer/Xcode/iOS DeviceSupport" "$H/Developer/XCTestDevices" \
         "$H/Developer/Xcode/UserData/Previews" "$H/Caches/org.swift.swiftpm" "$H/org.swift.swiftpm" "$H/Logs/CoreSimulator"; do
  name=$(basename "$p")
  if [ "$aborted" -eq 1 ]; then printf '%s\t%s\tNA\tNA\tNA\tNA\tskipped_pressure\n' "$name" "$p"; continue; fi
  if [ -L "$p" ]; then printf '%s\t%s\tNA\tNA\tNA\tNA\tsymlink_not_followed\n' "$name" "$p"; continue; fi
  if [ ! -d "$p" ]; then printf '%s\t%s\tNA\tNA\tNA\tNA\tabsent\n' "$name" "$p"; continue; fi
  pr=$(srm_pressure)
  if [ "$pr" != normal ]; then
    srm_log "pressure '$pr' before $name; aborting scan"; aborted=1
    printf '%s\t%s\tNA\tNA\tNA\tNA\tskipped_pressure\n' "$name" "$p"; continue
  fi
  n=$(ls -A "$p" 2>/dev/null | wc -l | tr -d ' '); [ -n "$n" ] || n=NA
  out="${TMPDIR:-/tmp}/srm_du.$$"; : > "$out"
  srm_bounded "$TMO" "$DU_BIN" -skx "$p" > "$out" 2>/dev/null &
  dpid=$!; status=ok
  while kill -0 "$dpid" 2>/dev/null; do
    pr=$(srm_pressure)
    if [ "$pr" != normal ]; then srm_log "pressure '$pr' during $name; stopping du"; kill "$dpid" 2>/dev/null; status=aborted_pressure; aborted=1; break; fi
    sleep 1
  done
  wait "$dpid"; rc=$?
  k=$(awk 'NR == 1 && $1 ~ /^[0-9]+$/ { print $1 }' "$out"); rm -f "$out"
  if [ "$status" = ok ]; then
    if [ "$rc" -eq 142 ]; then status=timeout; k=""; elif [ "$rc" -ne 0 ]; then status="partial_rc$rc"; fi
  else k=""; fi
  printf '%s\t%s\tNA\t%s\tNA\t%s\t%s\n' "$name" "$p" "${k:-NA}" "$n" "$status"
done
srm_log "NOTE: allocated_kib counts APFS clones fully for every reference; it is not reclaimable space."
[ "$aborted" -eq 1 ] && exit 3
exit 0
