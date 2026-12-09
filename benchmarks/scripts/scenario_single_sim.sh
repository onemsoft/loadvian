#!/bin/bash
# MUTATING benchmark scenario B1/B2: one disposable simulator. Requires separate approval to run.
#
# What it does (only after every preflight passes):
#   1. creates a NEW clean device from an explicit device type + installed runtime (R-012),
#      recording an `intent` and then a `created` journal entry with the exact UDID;
#   2. boots it and waits for bootstatus, both bounded;
#   3. samples host + simulator footprint for the measurement window while a watchdog
#      monitors memory pressure and aborts on critical or unknown pressure (R-001);
#   4. shuts down and deletes ONLY that UDID, after re-verifying ownership against the journal.
# Interrupted runs are recovered with recover_benchmarks.sh.
#
# Never clones user devices. Cloning is allowed only from a template UDID listed in
# benchmarks/approved-templates.txt (one uppercase UDID per line, maintained by the Product Owner).
#
# Usage:
#   ./scenario_single_sim.sh --i-approve --label <label> --device-type <id> --runtime <id> \
#       [--template <UDID>] [--warmup 60] [--measure 300] [--min-free-gb 20] [--dry-run]
set -u
SRM_SCRIPT_NAME=scenario_single_sim
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/lib/common.sh"
. "$HERE/lib/journal.sh"

APPROVED=0; LABEL=""; DEVTYPE=""; RUNTIME=""; TEMPLATE=""; WARM=60; MEAS=300; MINFREE=20; DRY=0
BOOT_TMO=180; BOOTSTATUS_TMO=420; SHUTDOWN_TMO=90; DELETE_TMO=120; CREATE_TMO=120
while [ $# -gt 0 ]; do
  case "$1" in
    --i-approve) APPROVED=1 ;;
    --label) LABEL=${2:-}; shift ;;
    --device-type) DEVTYPE=${2:-}; shift ;;
    --runtime) RUNTIME=${2:-}; shift ;;
    --template) TEMPLATE=${2:-}; shift ;;
    --warmup) WARM=${2:-}; shift ;;
    --measure) MEAS=${2:-}; shift ;;
    --min-free-gb) MINFREE=${2:-}; shift ;;
    --dry-run) DRY=1 ;;
    *) srm_die "unknown argument: $1" 2 ;;
  esac
  shift
done

[ "$APPROVED" -eq 1 ] || srm_die "refusing: pass --i-approve only after this run was approved" 2
srm_is_label "$LABEL" || srm_die "invalid --label" 2
printf '%s' "$DEVTYPE" | grep -Eq '^com\.apple\.CoreSimulator\.SimDeviceType\.[A-Za-z0-9-]{1,80}$' || srm_die "invalid --device-type" 2
printf '%s' "$RUNTIME" | grep -Eq '^com\.apple\.CoreSimulator\.SimRuntime\.[A-Za-z0-9-]{1,40}$' || srm_die "invalid --runtime" 2
MINWARM=10; MINMEAS=30
# Fixture tests (fake xcrun/sysctl, no real simulators) may shorten the windows.
[ "${SRM_BENCH_TEST_MODE:-0}" = "1" ] && { MINWARM=1; MINMEAS=2; }
srm_require_uint warmup "$WARM" "$MINWARM" 1800
srm_require_uint measure "$MEAS" "$MINMEAS" 7200
srm_require_uint min-free-gb "$MINFREE" 5 500
if [ -n "$TEMPLATE" ]; then
  srm_is_udid "$TEMPLATE" || srm_die "invalid --template UDID" 2
  grep -qx "$TEMPLATE" "$HERE/../approved-templates.txt" 2>/dev/null || srm_die "template $TEMPLATE is not in approved-templates.txt" 2
fi

OUT="$HERE/../results/$LABEL"
[ -e "$OUT" ] && srm_die "results directory already exists: $OUT (use a new label)" 2
NAME="SRM-Bench-$LABEL-$(date -u +%Y%m%dT%H%M%SZ)"

# ---------- preflight (no mutation) ----------
inv=$(srm_bounded 30 "$SRM_XCRUN" simctl list -j 2>/dev/null) || srm_die "simctl list failed or timed out" 4
check=$(printf '%s' "$inv" | /usr/bin/python3 -I -c '
import json, sys
dt, rt = sys.argv[1], sys.argv[2]
d = json.load(sys.stdin)
rts = {r["identifier"]: r for r in d.get("runtimes", [])}
if rt not in rts or not rts[rt].get("isAvailable"): print("runtime_unavailable"); sys.exit()
if dt not in {t["identifier"] for t in d.get("devicetypes", [])}: print("devicetype_unknown"); sys.exit()
booted = sum(1 for v in d.get("devices", {}).values() for x in v if x.get("state") == "Booted")
print("ok %d" % booted)' "$DEVTYPE" "$RUNTIME") || srm_die "could not parse simctl inventory" 4
case "$check" in
  "ok 0") ;;
  ok*) srm_die "other simulators are booted ($check); controlled runs require none" 4 ;;
  *) srm_die "preflight failed: $check" 4 ;;
esac
free_kb=$(df -k "$HOME" | awk 'NR == 2 && $4 ~ /^[0-9]+$/ { print $4 }')
srm_is_uint "${free_kb:-x}" || srm_die "could not read free disk space" 4
[ "$free_kb" -ge $((MINFREE * 1024 * 1024)) ] || srm_die "free disk below ${MINFREE} GB" 4
srm_require_stable_normal 5 2 || exit 4

if [ "$DRY" -eq 1 ]; then
  srm_log "dry-run: preflight passed; would create '$NAME' ($DEVTYPE, $RUNTIME), boot, warm up ${WARM}s, measure ${MEAS}s, shut down and delete it"
  exit 0
fi

# ---------- execution ----------
mkdir -p "$OUT"
UDID=""; CLEANED=0; ABORT_REASON=""
WATCH_PID=""; SAMPLER_PID=""; CHILD_PID=""
# Run a (bounded) command in the background and wait for it, so INT/TERM traps fire immediately
# instead of after the command finishes.
run_fg() { "$@" & CHILD_PID=$!; wait "$CHILD_PID"; local rc=$?; CHILD_PID=""; return $rc; }
STOPFILE="$OUT/.abort"

cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  trap '' INT TERM
  [ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2>/dev/null
  [ -n "$SAMPLER_PID" ] && kill "$SAMPLER_PID" 2>/dev/null
  [ -n "$CHILD_PID" ] && kill "$CHILD_PID" 2>/dev/null
  [ -n "$UDID" ] || { srm_log "cleanup: no device was created"; return 0; }
  srm_verify_owned "$UDID"; v=$?
  if [ "$v" -eq 2 ]; then srm_journal deleted "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL" "already_gone"; return 0; fi
  if [ "$v" -ne 0 ]; then srm_journal cleanup_failed "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL" "ownership_unverified"; srm_log "cleanup: ownership not verified; NOT touching $UDID (run recover_benchmarks.sh)"; return 1; fi
  srm_bounded "$SHUTDOWN_TMO" "$SRM_XCRUN" simctl shutdown "$UDID" >/dev/null 2>&1
  st=$(srm_sim_device "$UDID" | cut -f1)
  if [ "$st" != Shutdown ]; then srm_journal cleanup_failed "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL" "shutdown_state_$st"; srm_log "cleanup: device state '$st' after shutdown; not deleting"; return 1; fi
  srm_journal shutdown "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL"
  if srm_bounded "$DELETE_TMO" "$SRM_XCRUN" simctl delete "$UDID" >/dev/null 2>&1; then
    srm_journal deleted "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL" "${ABORT_REASON:-completed}"; srm_log "cleanup: deleted $UDID"
  else
    srm_journal cleanup_failed "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL" "delete_failed"; srm_log "cleanup: delete failed for $UDID"; return 1
  fi
}
on_signal() { [ -f "$STOPFILE" ] && ABORT_REASON="pressure_$(cat "$STOPFILE")"; ABORT_REASON=${ABORT_REASON:-signal_$1}; srm_log "received $1; cleaning up"; cleanup; exit 130; }
trap 'cleanup' EXIT
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP

srm_journal intent - "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL"
"$HERE/env_snapshot.sh" > "$OUT/env.txt" 2>&1 || srm_log "env snapshot incomplete (continuing)"
if [ -n "$TEMPLATE" ]; then
  UDID=$(srm_bounded "$CREATE_TMO" "$SRM_XCRUN" simctl clone "$TEMPLATE" "$NAME" 2>/dev/null | tr -d '[:space:]')
else
  UDID=$(srm_bounded "$CREATE_TMO" "$SRM_XCRUN" simctl create "$NAME" "$DEVTYPE" "$RUNTIME" 2>/dev/null | tr -d '[:space:]')
fi
if ! srm_is_udid "$UDID"; then
  ABORT_REASON=create_failed; srm_log "create failed or returned an invalid UDID"
  # A device may still have been created; recover_benchmarks.sh resolves `intent` rows by exact name.
  UDID=""; exit 5
fi
srm_journal created "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL"
echo "udid=$UDID" > "$OUT/device.txt"

# Pressure watchdog: abort on critical, or on unknown for 3 consecutive reads.
(
  unknown=0
  while :; do
    p=$(srm_pressure)
    case "$p" in
      critical) echo critical > "$STOPFILE"; kill -TERM $$ 2>/dev/null; exit 0 ;;
      unknown) unknown=$((unknown + 1)); [ "$unknown" -ge 3 ] && { echo unknown > "$STOPFILE"; kill -TERM $$ 2>/dev/null; exit 0; } ;;
      *) unknown=0 ;;
    esac
    sleep 2
  done
) &
WATCH_PID=$!

t0=$(srm_mono)
run_fg srm_bounded "$BOOT_TMO" "$SRM_XCRUN" simctl boot "$UDID" >/dev/null 2>&1 || { ABORT_REASON=boot_failed; srm_log "boot failed or timed out"; exit 6; }
srm_journal booted "$UDID" "$NAME" "$DEVTYPE" "$RUNTIME" "$LABEL"
run_fg srm_bounded "$BOOTSTATUS_TMO" "$SRM_XCRUN" simctl bootstatus "$UDID" -b >/dev/null 2>&1 || { ABORT_REASON=bootstatus_failed; srm_log "bootstatus failed or timed out"; exit 6; }
t1=$(srm_mono)
awk -v a="$t0" -v b="$t1" 'BEGIN { printf "boot_to_ready_s=%.3f\n", b - a }' >> "$OUT/device.txt"

run_fg sleep "$WARM"
"$HERE/sample_host.sh" "$MEAS" 1 > "$OUT/host.csv" &
SAMPLER_PID=$!
"$HERE/sim_footprint.sh" "$UDID" --header > "$OUT/sim.csv"
end=$(awk -v s="$(srm_mono)" -v d="$MEAS" 'BEGIN { printf "%.6f", s + d }')
while awk -v n="$(srm_mono)" -v e="$end" 'BEGIN { exit !(n < e) }'; do
  [ -f "$STOPFILE" ] && break
  run_fg sleep 5
  "$HERE/sim_footprint.sh" "$UDID" >> "$OUT/sim.csv"
done
wait "$SAMPLER_PID" 2>/dev/null; SAMPLER_PID=""
if [ -f "$STOPFILE" ]; then ABORT_REASON="pressure_$(cat "$STOPFILE")"; srm_log "aborted: $ABORT_REASON"; echo "aborted=$ABORT_REASON" >> "$OUT/device.txt"; exit 7; fi
srm_log "done: $OUT"
exit 0
