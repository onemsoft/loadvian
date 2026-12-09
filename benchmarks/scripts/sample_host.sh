#!/bin/bash
# Read-only host sampler -> CSV on stdout. Bash 3.2 compatible.
# Each row records wall-clock UTC, a monotonic timestamp, the actual interval since the previous
# row, kernel memory pressure, swap, vm_stat counters (cumulative; rates are derived later by
# summarize.py), CPU split and disk throughput from iostat. Missing values are "NA", never 0.
# A failed sub-measurement sets the row's `status` to "partial" and lists what failed.
#
# Usage: ./sample_host.sh <duration_seconds 1..86400> [interval_seconds 1..60] > host.csv
# Units: *_pages = pages (see page_size_bytes), *_mb = MiB, cpu_* = percent, disk_mb_s = MB/s.
set -u
SRM_SCRIPT_NAME=sample_host
. "$(cd "$(dirname "$0")" && pwd)/lib/common.sh"

DUR=${1:-}; INT=${2:-1}
srm_require_uint duration "$DUR" 1 86400
srm_require_uint interval "$INT" 1 60

VMSTAT=${SRM_BENCH_VMSTAT:-/usr/bin/vm_stat}
IOSTAT=${SRM_BENCH_IOSTAT:-/usr/sbin/iostat}
if [ "${SRM_BENCH_TEST_MODE:-0}" != "1" ]; then VMSTAT=/usr/bin/vm_stat; IOSTAT=/usr/sbin/iostat; fi

COLS="ts_utc,mono_s,interval_s,status,failed,pressure,swap_used_mb,swap_total_mb,page_size_bytes,free_pages,active_pages,inactive_pages,speculative_pages,wired_pages,purgeable_pages,compressor_occupied_pages,swapins_total,swapouts_total,pageins_total,pageouts_total,cpu_user_pct,cpu_sys_pct,cpu_idle_pct,disk_mb_s,disk_tps,disk_count,load1"
echo "$COLS"

kv() { printf '%s\n' "$1" | awk -F= -v k="$2" '$1 == k { print $2; f = 1 } END { if (!f) print "NA" }'; }

start=$(srm_mono); prev=""
end=$(awk -v s="$start" -v d="$DUR" 'BEGIN { printf "%.6f", s + d }')
while :; do
  now=$(srm_mono)
  awk -v n="$now" -v e="$end" 'BEGIN { exit !(n >= e) }' && break
  failed=""
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  pressure=$(srm_pressure); [ "$pressure" = unknown ] && failed="${failed}pressure;"
  sw=$(srm_bounded 5 "$SRM_SYSCTL" -n vm.swapusage 2>/dev/null | awk -f "$SRM_LIB_DIR/parse_swapusage.awk") || sw=""
  [ -n "$sw" ] || { sw=$(printf '' | awk -f "$SRM_LIB_DIR/parse_swapusage.awk"); failed="${failed}swap;"; }
  vm=$(srm_bounded 5 "$VMSTAT" 2>/dev/null | awk -f "$SRM_LIB_DIR/parse_vm_stat.awk") || vm=""
  [ -n "$vm" ] || { vm=$(printf '' | awk -f "$SRM_LIB_DIR/parse_vm_stat.awk"); failed="${failed}vm_stat;"; }
  # iostat takes ~INT seconds (two reports, the second covers the interval); it also paces the loop.
  io=$(srm_bounded $((INT + 10)) "$IOSTAT" -c 2 -w "$INT" 2>/dev/null | awk -f "$SRM_LIB_DIR/parse_iostat.awk") || io=""
  [ -n "$io" ] || { io=$(printf '' | awk -f "$SRM_LIB_DIR/parse_iostat.awk"); failed="${failed}iostat;"; sleep "$INT"; }
  case "$vm" in *=NA*) failed="${failed}vm_stat_fields;" ;; esac
  case "$io" in *=NA*) failed="${failed}iostat_fields;" ;; esac
  case "$sw" in *=NA*) failed="${failed}swap_fields;" ;; esac
  load=$(srm_bounded 5 "$SRM_SYSCTL" -n vm.loadavg 2>/dev/null | awk '{ v = $2; if (v ~ /^[0-9.]+$/) print v; else print "NA" }')
  [ -n "$load" ] || { load=NA; failed="${failed}loadavg;"; }
  mono=$(srm_mono)
  if [ -z "$prev" ]; then interval=NA; else interval=$(awk -v a="$mono" -v b="$prev" 'BEGIN { printf "%.3f", a - b }'); fi
  prev=$mono
  status=ok; [ -n "$failed" ] && status=partial
  printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
    "$ts" "$mono" "$interval" "$status" "${failed%;}" "$pressure" \
    "$(kv "$sw" swap_used_mb)" "$(kv "$sw" swap_total_mb)" \
    "$(kv "$vm" page_size_bytes)" "$(kv "$vm" free_pages)" "$(kv "$vm" active_pages)" "$(kv "$vm" inactive_pages)" \
    "$(kv "$vm" speculative_pages)" "$(kv "$vm" wired_pages)" "$(kv "$vm" purgeable_pages)" "$(kv "$vm" compressor_occupied_pages)" \
    "$(kv "$vm" swapins_total)" "$(kv "$vm" swapouts_total)" "$(kv "$vm" pageins_total)" "$(kv "$vm" pageouts_total)" \
    "$(kv "$io" cpu_user_pct)" "$(kv "$io" cpu_sys_pct)" "$(kv "$io" cpu_idle_pct)" \
    "$(kv "$io" disk_mb_s)" "$(kv "$io" disk_tps)" "$(kv "$io" disk_count)" "$load"
done
