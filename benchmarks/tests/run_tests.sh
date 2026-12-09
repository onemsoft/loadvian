#!/bin/bash
# Non-mutating fixture tests for the benchmark scripts. Uses fake xcrun/sysctl/vm_stat/iostat/ps/top/du;
# never calls real simctl, never boots or deletes anything. Bash 3.2 compatible.
# Usage: benchmarks/tests/run_tests.sh
set -u
T=$(cd "$(dirname "$0")" && pwd); S="$T/../scripts"; FIX="$T/fixtures"; export FIX
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

new_env() {   # fresh fake state; $1 = pressure sequence (space separated)
  FAKE_DIR=$(mktemp -d); export FAKE_DIR
  printf '%s\n' $1 > "$FAKE_DIR/pressure"
  cat > "$FAKE_DIR/sim.json" <<'JSON'
{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2","isAvailable":true}],
 "devicetypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}],
 "devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[
   {"udid":"99999999-0000-0000-0000-000000000001","name":"User iPhone","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","state":"Shutdown","isAvailable":true}]}}
JSON
  export SRM_BENCH_TEST_MODE=1 SRM_BENCH_XCRUN="$T/fakebin/xcrun" SRM_BENCH_SYSCTL="$T/fakebin/sysctl" \
         SRM_BENCH_VMSTAT="$T/fakebin/vm_stat" SRM_BENCH_IOSTAT="$T/fakebin/iostat" SRM_BENCH_PS="$T/fakebin/ps" \
         SRM_BENCH_TOP="$T/fakebin/top" SRM_BENCH_DU="$T/fakebin/du" SRM_BENCH_HOME="$FAKE_DIR/home" \
         SRM_BENCH_JOURNAL="$FAKE_DIR/journal.tsv"
}
LIB="$S/lib"; DT=com.apple.CoreSimulator.SimDeviceType.iPhone-17; RT=com.apple.CoreSimulator.SimRuntime.iOS-27-2

echo "# parsers"
out=$(awk -f "$LIB/parse_vm_stat.awk" "$FIX/vm_stat.txt")
check "vm_stat page size"        'printf "%s" "$out" | grep -qx "page_size_bytes=16384"'
check "vm_stat compressor"       'printf "%s" "$out" | grep -qx "compressor_occupied_pages=418145"'
check "vm_stat swapouts"         'printf "%s" "$out" | grep -qx "swapouts_total=288419385"'
out=$(printf '' | awk -f "$LIB/parse_vm_stat.awk")
check "vm_stat empty -> NA"      'printf "%s" "$out" | grep -qx "free_pages=NA"'
out=$(awk -f "$LIB/parse_swapusage.awk" "$FIX/swapusage.txt")
check "swapusage used MB"        'printf "%s" "$out" | grep -qx "swap_used_mb=14673.31"'
out=$(printf 'garbage\n' | awk -f "$LIB/parse_swapusage.awk")
check "swapusage garbage -> NA"  'printf "%s" "$out" | grep -qx "swap_used_mb=NA"'
out=$(awk -f "$LIB/parse_iostat.awk" "$FIX/iostat.txt")
check "iostat uses last report"  'printf "%s" "$out" | grep -qx "cpu_idle_pct=84"'
check "iostat disk MB/s"         'printf "%s" "$out" | grep -qx "disk_mb_s=0.72"'
out=$(printf '' | awk -f "$LIB/parse_iostat.awk")
check "iostat empty -> NA"       'printf "%s" "$out" | grep -qx "cpu_user_pct=NA"'
out=$(awk -f "$LIB/parse_top_mem.awk" "$FIX/top_mem.txt")
check "top 1024K -> 1 MB"        'printf "%s" "$out" | grep -q "^102	1.000$"'
check "top 2G -> 2048 MB"        'printf "%s" "$out" | grep -q "^103	2048.000$"'
check "top N/A -> NA"            'printf "%s" "$out" | grep -q "^104	NA$"'

echo "# pressure (R-002)"
for case in "1 normal" "2 warn" "4 critical" "7 unknown" "abc unknown" "FAIL unknown"; do
  set -- $case; in=$1; want=$2; new_env "$in"
  got=$(bash -c ". '$LIB/common.sh'; srm_pressure")
  check "pressure '$in' -> $want" '[ "$got" = "$want" ]'
done
new_env 1; unset SRM_BENCH_TEST_MODE
got=$(bash -c ". '$LIB/common.sh'; echo \$SRM_SYSCTL")
check "test hooks ignored outside test mode" '[ "$got" = /usr/sbin/sysctl ]'
export SRM_BENCH_TEST_MODE=1
got=$(bash -c ". '$LIB/common.sh'; srm_is_udid 11111111-2222-3333-4444-555555555555 && echo y; srm_is_udid 11111111-2222-3333-4444-55555555555 || echo n; srm_is_udid 'aaaaaaaa-2222-3333-4444-555555555555' || echo n2")
check "strict UDID validation" '[ "$(echo $got)" = "y n n2" ]'

echo "# storage_sizes (R-002, R-008)"
new_env "FAIL"; mkdir -p "$FAKE_DIR/home/Library/Developer/Xcode/DerivedData"
"$S/storage_sizes.sh" > "$FAKE_DIR/out.tsv" 2>/dev/null; rc=$?
check "unknown pressure -> refuse (rc 3)" '[ $rc -eq 3 ] && [ ! -f "$FAKE_DIR/du.calls" ]'
new_env 2; "$S/storage_sizes.sh" >/dev/null 2>&1; rc=$?
check "warn pressure -> refuse" '[ $rc -eq 3 ]'
new_env 1; "$S/storage_sizes.sh" --force-under-pressure >/dev/null 2>&1; rc=$?
check "no force flag accepted" '[ $rc -eq 2 ]'
new_env 1; mkdir -p "$FAKE_DIR/home/Library/Developer/Xcode/DerivedData" "$FAKE_DIR/home/Library/Logs/CoreSimulator"
"$S/storage_sizes.sh" 10 > "$FAKE_DIR/out.tsv" 2>/dev/null; rc=$?
check "normal pressure -> rc 0" '[ $rc -eq 0 ]'
check "header separates logical/allocated/private" 'head -1 "$FAKE_DIR/out.tsv" | grep -q "logical_kib	allocated_kib	private_kib"'
check "allocated from du, logical NA" 'grep "^DerivedData" "$FAKE_DIR/out.tsv" | grep -q "	NA	4242	NA	"'
check "absent dir is NA not 0" 'grep "^Archives" "$FAKE_DIR/out.tsv" | grep -q "	NA	NA	NA	NA	absent"'
new_env "1 1 2"; mkdir -p "$FAKE_DIR/home/Library/Developer/CoreSimulator/Devices" "$FAKE_DIR/home/Library/Developer/Xcode/DerivedData"
"$S/storage_sizes.sh" 10 > "$FAKE_DIR/out.tsv" 2>/dev/null; rc=$?
check "pressure rises mid-scan -> abort rc 3" '[ $rc -eq 3 ] && grep -q "skipped_pressure\|aborted_pressure" "$FAKE_DIR/out.tsv"'

echo "# sim_footprint (R-006)"
new_env 1
r=$("$S/sim_footprint.sh" 11111111-2222-3333-4444-555555555555)
check "matched, partial confidence (one N/A process)" 'printf "%s" "$r" | grep -q ",matched,partial,100,"'
check "sum excludes NA, root without top row counted as unparsed" 'printf "%s" "$r" | grep -q ",5,2625.0,2$"'
r=$("$S/sim_footprint.sh" 22222222-2222-3333-4444-555555555555)
check "not found -> NA, never 0" 'printf "%s" "$r" | grep -q ",not_found,none,NA,NA,NA,NA$"'
r=$("$S/sim_footprint.sh" AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE)
check "two roots -> ambiguous" 'printf "%s" "$r" | grep -q ",ambiguous,none,"'
"$S/sim_footprint.sh" 'x;rm -rf /' >/dev/null 2>&1; rc=$?
check "malicious UDID rejected" '[ $rc -eq 2 ]'

echo "# sample_host (R-011)"
new_env 1; "$S/sample_host.sh" 3 1 > "$FAKE_DIR/h.csv" 2>/dev/null
check "rows produced with monotonic + interval" '[ $(wc -l < "$FAKE_DIR/h.csv") -ge 2 ] && head -1 "$FAKE_DIR/h.csv" | grep -q "mono_s,interval_s,status"'
check "first interval NA, later numeric" 'sed -n 2p "$FAKE_DIR/h.csv" | cut -d, -f3 | grep -qx NA'
new_env 1; touch "$FAKE_DIR/iostat_fail"; "$S/sample_host.sh" 2 1 > "$FAKE_DIR/h.csv" 2>/dev/null
check "iostat failure -> partial row, cpu NA" 'sed -n 2p "$FAKE_DIR/h.csv" | grep -q ",partial,.*iostat" && sed -n 2p "$FAKE_DIR/h.csv" | cut -d, -f21 | grep -qx NA'
"$S/sample_host.sh" 0 >/dev/null 2>&1; check "invalid duration rejected" '[ $? -eq 2 ]'

echo "# summarize (R-011)"
printf 'ts_utc,mono_s,status,swapouts_total,free_pages\nx,0,ok,100,10\nx,2,ok,300,NA\nx,4,partial,NA,30\nx,6,ok,700,NA\n' > "$FAKE_DIR/s.csv"
out=$(python3 "$S/summarize.py" "$FAKE_DIR/s.csv")
check "rate from monotonic deltas" 'printf "%s" "$out" | grep -q "swapouts_per_s: median=100.00.*n=1 missing=2"'
check "NA counted as missing, not 0" 'printf "%s" "$out" | grep -q "free_pages: median=20.00.*n=2 missing=2"'

echo "# scenario_single_sim (R-001, R-012)"
ARGS="--label t1 --device-type $DT --runtime $RT --warmup 1 --measure 2"
new_env 1; "$S/scenario_single_sim.sh" $ARGS >/dev/null 2>&1; rc=$?
check "refuses without --i-approve" '[ $rc -eq 2 ] && [ ! -f "$FAKE_DIR/xcrun.calls" ]'
new_env 1; "$S/scenario_single_sim.sh" --i-approve $ARGS --measure abc >/dev/null 2>&1
check "non-numeric measure rejected" '[ $? -eq 2 ]'
new_env 1; "$S/scenario_single_sim.sh" --i-approve $ARGS --template 99999999-0000-0000-0000-000000000001 >/dev/null 2>&1; rc=$?
check "unapproved template (user device) rejected" '[ $rc -eq 2 ] && ! grep -q clone "$FAKE_DIR/xcrun.calls" 2>/dev/null'
new_env "1 1 2"; "$S/scenario_single_sim.sh" --i-approve $ARGS >/dev/null 2>&1; rc=$?
check "preflight warn -> no create" '[ $rc -eq 4 ] && ! grep -q create "$FAKE_DIR/xcrun.calls"'
new_env "FAIL"; "$S/scenario_single_sim.sh" --i-approve $ARGS >/dev/null 2>&1; rc=$?
check "preflight unknown pressure -> no create" '[ $rc -eq 4 ] && ! grep -q create "$FAKE_DIR/xcrun.calls"'
new_env 1; python3 - "$FAKE_DIR/sim.json" <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p)); s["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-27-2"][0]["state"]="Booted"; json.dump(s,open(p,"w"))
PY
"$S/scenario_single_sim.sh" --i-approve $ARGS >/dev/null 2>&1; rc=$?
check "other booted device -> refuse" '[ $rc -eq 4 ] && ! grep -q create "$FAKE_DIR/xcrun.calls"'
new_env 1; "$S/scenario_single_sim.sh" --i-approve $ARGS --dry-run >/dev/null 2>&1; rc=$?
check "dry-run mutates nothing" '[ $rc -eq 0 ] && ! grep -Eq "create|boot|delete" "$FAKE_DIR/xcrun.calls"'

RES="$S/../results"
new_env 1; export FAKE_NEW_UDID=11111111-2222-3333-4444-555555555555
"$S/scenario_single_sim.sh" --i-approve --label fx-ok --device-type $DT --runtime $RT --warmup 1 --measure 2 >/dev/null 2>&1; rc=$?
check "full fake run succeeds" '[ $rc -eq 0 ]'
check "journal has intent/created/booted/shutdown/deleted" '[ "$(cut -f2 "$SRM_BENCH_JOURNAL" | tr "\n" " ")" = "intent created booted shutdown deleted " ]'
check "only the created UDID was deleted" '[ "$(grep -c "simctl delete" "$FAKE_DIR/xcrun.calls")" = 1 ] && grep -q "simctl delete $FAKE_NEW_UDID" "$FAKE_DIR/xcrun.calls"'
check "user device untouched" 'grep -q 99999999-0000-0000-0000-000000000001 "$FAKE_DIR/sim.json"'
check "boot and bootstatus were bounded calls" 'grep -q "simctl bootstatus $FAKE_NEW_UDID -b" "$FAKE_DIR/xcrun.calls"'
rm -rf "$RES/fx-ok"

new_env "1 1 1 1 1 1 4"; "$S/scenario_single_sim.sh" --i-approve --label fx-crit --device-type $DT --runtime $RT --warmup 5 --measure 10 >/dev/null 2>&1; rc=$?
check "critical pressure during run -> abort + cleanup" '[ $rc -ne 0 ] && tail -1 "$SRM_BENCH_JOURNAL" | grep -q "deleted.*pressure_critical"'
rm -rf "$RES/fx-crit"

new_env 1; export FAKE_RENAME_AFTER_BOOT=1
"$S/scenario_single_sim.sh" --i-approve --label fx-own --device-type $DT --runtime $RT --warmup 1 --measure 2 >/dev/null 2>&1
check "ownership mismatch -> no delete" '! grep -q "simctl delete" "$FAKE_DIR/xcrun.calls" && grep -q cleanup_failed "$SRM_BENCH_JOURNAL"'
unset FAKE_RENAME_AFTER_BOOT; rm -rf "$RES/fx-own"

rmdir "$RES" 2>/dev/null
echo "# recover_benchmarks (R-001)"
# Simulate an interrupted run: journal says created+booted, device still exists and is Booted.
new_env 1; python3 - "$FAKE_DIR/sim.json" <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p))
s["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-27-2"].append({"udid":"11111111-2222-3333-4444-555555555555","name":"SRM-Bench-x-1","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","state":"Booted","isAvailable":True})
json.dump(s,open(p,"w"))
PY
printf 't\tcreated\t11111111-2222-3333-4444-555555555555\tSRM-Bench-x-1\t%s\t%s\tx\t1\t\n' "$DT" "$RT" > "$SRM_BENCH_JOURNAL"
printf 't\tcreated\t99999999-0000-0000-0000-000000000001\tSRM-Bench-fake\t%s\t%s\tx\t1\t\n' "$DT" "$RT" >> "$SRM_BENCH_JOURNAL"
out=$("$S/recover_benchmarks.sh" 2>/dev/null)
check "recovery dry-run deletes nothing" '! grep -q "simctl delete" "$FAKE_DIR/xcrun.calls" 2>/dev/null && printf "%s" "$out" | grep -q "would shut down"'
check "journal entry naming a user device is not trusted" 'printf "%s" "$out" | grep -q "99999999-0000-0000-0000-000000000001.*NOT verified"'
"$S/recover_benchmarks.sh" --i-approve >/dev/null 2>&1
check "recovery deletes only the owned device" '[ "$(grep -c "simctl delete" "$FAKE_DIR/xcrun.calls")" = 1 ] && grep -q 99999999-0000-0000-0000-000000000001 "$FAKE_DIR/sim.json"'

# R-001 edge case (Phase 01): `intent` row, no `created` row, and a device with the exact unique
# name/type/runtime exists. Intent + name is NOT ownership: report UNCERTAIN, never adopt or delete.
new_env 1; python3 - "$FAKE_DIR/sim.json" <<'PY'
import json,sys; p=sys.argv[1]; s=json.load(open(p))
s["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-27-2"].append({"udid":"22222222-3333-4444-5555-666666666666","name":"SRM-Bench-y-1","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17","state":"Shutdown","isAvailable":True})
json.dump(s,open(p,"w"))
PY
printf 't\tintent\t-\tSRM-Bench-y-1\t%s\t%s\ty\t1\t\n' "$DT" "$RT" > "$SRM_BENCH_JOURNAL"
out=$("$S/recover_benchmarks.sh" 2>/dev/null)
check "intent-only unique name is reported UNCERTAIN" 'printf "%s" "$out" | grep -q "UNCERTAIN ownership of 22222222-3333-4444-5555-666666666666"'
"$S/recover_benchmarks.sh" --i-approve >/dev/null 2>&1
check "intent-only device is never adopted or deleted" '! grep -q "simctl delete\|simctl shutdown" "$FAKE_DIR/xcrun.calls" && ! cut -f2 "$SRM_BENCH_JOURNAL" | grep -qx created && grep -q 22222222-3333-4444-5555-666666666666 "$FAKE_DIR/sim.json"'
check "intent-only device recorded as uncertain, not created" '[ "$(awk -F"\t" "\$2==\"uncertain\"{print \$3}" "$SRM_BENCH_JOURNAL")" = 22222222-3333-4444-5555-666666666666 ]'

echo "# recorded host fixtures (Phase 01, S-07)"
REC="$FIX/recorded"
out=$(awk -f "$LIB/parse_vm_stat.awk" "$REC/vm_stat.txt")
check "recorded vm_stat: 16 KiB pages and no NA" 'printf "%s" "$out" | grep -qx page_size_bytes=16384 && ! printf "%s" "$out" | grep -q NA'
out=$(awk -f "$LIB/parse_swapusage.awk" "$REC/swapusage.txt")
check "recorded swapusage parsed" '[ "$(printf "%s" "$out" | tr "\n" ,)" = "swap_total_mb=16384.00,swap_used_mb=15120.31,swap_free_mb=1263.69" ]'
out=$(awk -f "$LIB/parse_iostat.awk" "$REC/iostat.txt")
check "recorded iostat: last sample, 3 disks flagged" 'printf "%s" "$out" | grep -qx disk_count=3 && printf "%s" "$out" | grep -qx cpu_idle_pct=85 && printf "%s" "$out" | grep -qx disk_tps=803'
out=$(awk -f "$LIB/parse_top_mem.awk" "$REC/top_mem.txt")
check "recorded top: 15 rows, none NA" '[ "$(printf "%s\n" "$out" | grep -c .)" = 15 ] && ! printf "%s" "$out" | grep -q NA'

echo "# syntax"
for f in "$S"/*.sh "$S"/lib/*.sh "$T"/run_tests.sh; do bash -n "$f" && ok "bash -n $(basename "$f")" || bad "bash -n $(basename "$f")"; done
python3 -m py_compile "$S/summarize.py" && ok "py_compile summarize.py" || bad "py_compile summarize.py"
rm -rf "$S/__pycache__"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
