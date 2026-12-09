#!/bin/bash
# Benchmark device ownership journal (R-001, R-012). Source after common.sh.
# Append-only TSV; one line per state transition:
#   mono_utc  event  udid  name  device_type  runtime  label  owner_pid  note
# Events: intent (before create) | created | booted | shutdown | deleted | cleanup_failed | abandoned
#         | uncertain (recovery saw an intent-matching device without a `created` record; NOT ownership)
# A device is "owned" only if the journal has a `created` event for its exact UDID with the exact
# name, device type and runtime that simctl reports now. A name prefix alone is never sufficient.
SRM_JOURNAL=$(cd "$SRM_LIB_DIR/../.." && pwd)/state/benchmark-journal.tsv
[ "${SRM_BENCH_TEST_MODE:-0}" = "1" ] && [ -n "${SRM_BENCH_JOURNAL:-}" ] && SRM_JOURNAL=$SRM_BENCH_JOURNAL

srm_journal() {   # srm_journal <event> <udid|-> <name> <device_type> <runtime> <label> [note]
  mkdir -p "$(dirname "$SRM_JOURNAL")" && chmod 700 "$(dirname "$SRM_JOURNAL")" 2>/dev/null
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" "$4" "$5" "$6" "$$" "${7:-}" >> "$SRM_JOURNAL"
}

# Last journal event for a UDID (empty if none).
srm_journal_last() { [ -f "$SRM_JOURNAL" ] && awk -F'\t' -v u="$1" '$3 == u { e = $2 } END { print e }' "$SRM_JOURNAL"; }

# Journal record fields for the `created` event: name<TAB>device_type<TAB>runtime
srm_journal_created() { [ -f "$SRM_JOURNAL" ] && awk -F'\t' -v u="$1" '$3 == u && $2 == "created" { r = $4 "\t" $5 "\t" $6 } END { print r }' "$SRM_JOURNAL"; }

# UDIDs that were created but never reached `deleted`.
srm_journal_open() { [ -f "$SRM_JOURNAL" ] && awk -F'\t' '$3 != "-" { last[$3] = $2 } $2 == "created" { c[$3] = 1 } END { for (u in c) if (last[u] != "deleted") print u "\t" last[u] }' "$SRM_JOURNAL"; }

# simctl view of one device: state<TAB>name<TAB>device_type<TAB>runtime ; "missing" if absent; "error" on failure.
srm_sim_device() {
  local json
  json=$(srm_bounded 30 "$SRM_XCRUN" simctl list devices -j 2>/dev/null) || { echo error; return 0; }
  printf '%s' "$json" | /usr/bin/python3 -I -c '
import json, sys
u = sys.argv[1]
try:
    d = json.load(sys.stdin)["devices"]
except Exception:
    print("error"); sys.exit(0)
for rt, devs in d.items():
    for x in devs:
        if x.get("udid") == u:
            print("\t".join([x.get("state", "?"), x.get("name", "?"), x.get("deviceTypeIdentifier", "?"), rt])); sys.exit(0)
print("missing")' "$1"
}

# srm_verify_owned <udid>: 0 only if journal `created` record matches simctl exactly.
srm_verify_owned() {
  local u=$1 rec cur
  srm_is_udid "$u" || return 1
  rec=$(srm_journal_created "$u"); [ -n "$rec" ] || { srm_log "ownership: no journal record for $u"; return 1; }
  cur=$(srm_sim_device "$u")
  case "$cur" in missing) srm_log "ownership: $u no longer exists"; return 2 ;; error) srm_log "ownership: simctl unavailable"; return 1 ;; esac
  [ "$(printf '%s' "$cur" | cut -f2-4)" = "$rec" ] || { srm_log "ownership: simctl record for $u differs from journal; refusing"; return 1; }
  return 0
}
