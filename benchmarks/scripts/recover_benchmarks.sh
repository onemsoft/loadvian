#!/bin/bash
# Recovery for interrupted benchmark runs (R-001). Default is a read-only report.
# With --i-approve it shuts down and deletes ONLY devices whose journal `created` record matches
# simctl exactly (UDID, name, device type, runtime). `intent` rows without a UDID are resolved
# by exact unique name; if more than one device has that name, nothing is touched.
# Usage: ./recover_benchmarks.sh [--i-approve]
set -u
SRM_SCRIPT_NAME=recover_benchmarks
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/common.sh"
. "$HERE/lib/journal.sh"
APPLY=0; [ "${1:-}" = "--i-approve" ] && APPLY=1
[ -f "$SRM_JOURNAL" ] || { echo "no journal at $SRM_JOURNAL; nothing to recover"; exit 0; }

# 1) intent rows whose create may have succeeded without a `created` entry
awk -F'\t' '$2 == "intent" { i[$4] = $0 } $2 == "created" { c[$4] = 1 } END { for (n in i) if (!(n in c)) print i[n] }' "$SRM_JOURNAL" |
while IFS="$(printf '\t')" read -r ts ev udid name dt rt label pid note; do
  json=$(srm_bounded 30 "$SRM_XCRUN" simctl list devices -j 2>/dev/null) || { echo "simctl unavailable; stop"; exit 4; }
  matches=$(printf '%s' "$json" | /usr/bin/python3 -I -c '
import json, sys
n, dt, rt = sys.argv[1:4]
d = json.load(sys.stdin)["devices"]
m = [x["udid"] for r, v in d.items() for x in v if x.get("name") == n and x.get("deviceTypeIdentifier") == dt and r == rt]
print(" ".join(m))' "$name" "$dt" "$rt")
  set -- $matches
  if [ $# -eq 0 ]; then echo "intent '$name': no device exists (create never completed)"; [ "$APPLY" -eq 1 ] && srm_journal abandoned - "$name" "$dt" "$rt" "$label" "no_device"
  elif [ $# -gt 1 ]; then echo "intent '$name': $# devices share the name; NOT touching any"
  else
    echo "intent '$name': adopting $1 (exact name/type/runtime match)"
    [ "$APPLY" -eq 1 ] && srm_journal created "$1" "$name" "$dt" "$rt" "$label" "adopted_by_recovery"
  fi
done

# 2) created-but-not-deleted devices
srm_journal_open | while IFS="$(printf '\t')" read -r udid last; do
  srm_verify_owned "$udid"; v=$?
  rec=$(srm_journal_created "$udid"); name=$(printf '%s' "$rec" | cut -f1)
  if [ "$v" -eq 2 ]; then echo "$udid ($name): already gone"; [ "$APPLY" -eq 1 ] && srm_journal deleted "$udid" "$name" "$(printf '%s' "$rec" | cut -f2)" "$(printf '%s' "$rec" | cut -f3)" recovery "already_gone"; continue; fi
  if [ "$v" -ne 0 ]; then echo "$udid ($name): ownership NOT verified (last=$last); leaving untouched"; continue; fi
  if [ "$APPLY" -ne 1 ]; then echo "$udid ($name): owned, last=$last; would shut down and delete (re-run with --i-approve)"; continue; fi
  dt=$(printf '%s' "$rec" | cut -f2); rt=$(printf '%s' "$rec" | cut -f3)
  srm_bounded 90 "$SRM_XCRUN" simctl shutdown "$udid" >/dev/null 2>&1
  st=$(srm_sim_device "$udid" | cut -f1)
  [ "$st" = Shutdown ] || { echo "$udid: state '$st' after shutdown; not deleting"; srm_journal cleanup_failed "$udid" "$name" "$dt" "$rt" recovery "state_$st"; continue; }
  if srm_bounded 120 "$SRM_XCRUN" simctl delete "$udid" >/dev/null 2>&1; then
    echo "$udid ($name): deleted"; srm_journal deleted "$udid" "$name" "$dt" "$rt" recovery "recovered"
  else
    echo "$udid ($name): delete failed"; srm_journal cleanup_failed "$udid" "$name" "$dt" "$rt" recovery "delete_failed"
  fi
done
