#!/bin/bash
# Compares the folder discovery of two or more source states on one synthetic folder (TD-4006).
# usage: discovery_bench.sh <git-ref|WORKTREE> ...      ENTRIES=106000 RUNS=3 by default
# Builds StorageKit and SRMCore of each state in a private temporary folder (release), then runs them in turn, so that all
# states see the same machine load. Reads only the synthetic folder; the open file check looks at the user's own processes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"; RUNS="${RUNS:-3}"; PROJECTS=$(( ${ENTRIES:-106000} / 1060 ))
[[ $# -gt 0 ]] || { echo "usage: $0 <git-ref|WORKTREE> ..." >&2; exit 64; }
[[ "$(sysctl -n kern.memorystatus_vm_pressure_level)" == 1 ]] || { echo "NOT RUN: memory pressure is not normal" >&2; exit 75; }
T="$(mktemp -d "${TMPDIR:-/tmp}/loadvian-bench.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap '[[ "$T" == */loadvian-bench.* ]] && rm -rf -- "$T"' EXIT

folder() { printf '%s/p-%s' "$T" "${1//[^A-Za-z0-9]/_}"; }
for ref in "$@"; do
  P="$(folder "$ref")"; mkdir -p "$P/Sources/bench"
  if [[ "$ref" == WORKTREE ]]; then cp -R "$ROOT/Sources/StorageKit" "$ROOT/Sources/SRMCore" "$P/Sources/"
  else git -C "$ROOT" archive "$ref" Sources/StorageKit Sources/SRMCore | tar -x -C "$P"; fi
  cat > "$P/Package.swift" <<'S'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "bench", platforms: [.macOS(.v26)], targets: [
    .target(name: "SRMCore"), .target(name: "StorageKit", dependencies: ["SRMCore"]),
    .executableTarget(name: "bench", dependencies: ["StorageKit"])])
S
  cat > "$P/Sources/bench/main.swift" <<'S'
import Darwin
import Foundation
import StorageKit
let a = CommandLine.arguments
func cpu() -> Double {
    var r = rusage()
    getrusage(RUSAGE_SELF, &r)
    return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
}
let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), c = cpu()
let r = Discovery(lastOpened: { _ in nil }).run([a[1]], home: a[2])
let s = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e9
let uses = Dictionary(grouping: r.projects) { "\($0.use)" }.mapValues(\.count).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
print(String(format: "%@ entries=%d projects=%@ bytes=%llu stop=%@ seconds=%.3f cpu=%.3f", a[3], r.entries, uses, r.projects.reduce(UInt64(0)) { $0 + $1.dependencyBytes }, r.stop.map { "\($0)" } ?? "-", s, cpu() - c))
S
  # The two looks at the processes on their own: the one of the discovery and the one that decides about a deletion (D-413).
  if grep -rq "func used(_ folders" "$P/Sources/StorageKit"; then cat >> "$P/Sources/bench/main.swift" <<'S'
func time(_ name: String, _ body: () -> String) {
    let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), c = cpu(), r = body()
    print(String(format: "  %@ answer=%@ seconds=%.3f cpu=%.3f", name, r, Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e9, cpu() - c))
}
if a[3].contains("unused") {
    time("processes, discovery") { OpenHandleScanner.used([a[1] + "/p0"]).map { "\($0.count)" } ?? "unknown" }
    time("processes, before a deletion") { "\(OpenHandleScanner.scan(under: a[1] + "/p0"))" }
}
S
  fi
  swift build -c release -j 2 --package-path "$P" > "$P/build.log" 2>&1 || { tail -20 "$P/build.log"; exit 1; }
done

# Every project: 2 sources, a lock file, a .git folder and 1,000 files in 50 packages; dates 100 days back (unused).
python3 - "$T/home" $PROJECTS <<'P'
import os, sys
home, n = sys.argv[1], int(sys.argv[2])
import time
old = time.time() - 100 * 86400
def put(p, b=b"x"):
    with open(p, "wb") as f: f.write(b)
    os.utime(p, (old, old))
for i in range(n):
    r = f"{home}/work/p{i}"
    os.makedirs(r + "/.git")
    for f in ("package.json", "package-lock.json", "index.js", ".git/HEAD"): put(f"{r}/{f}")
    put(r + "/.git/index", b"DIRC\0\0\0\2\0\0\0\1package.json\0")
    for d in range(50):
        m = f"{r}/node_modules/m{d}"
        os.makedirs(m)
        for f in range(20): put(f"{m}/{f}.js", b"y" * 600)
P
# macOS notices the new files for a while; measure after that.
sleep 5
for run in $(seq "$RUNS"); do for ref in "$@"; do "$(folder "$ref")/.build/release/bench" "$T/home/work" "$T/home" "run=$run unused $ref"; done; done
# The same tree with a recent change in every project: all in use, no process has to be looked at.
find "$T/home/work" -maxdepth 2 -name index.js -exec touch {} +
for run in $(seq "$RUNS"); do for ref in "$@"; do "$(folder "$ref")/.build/release/bench" "$T/home/work" "$T/home" "run=$run in-use $ref"; done; done
