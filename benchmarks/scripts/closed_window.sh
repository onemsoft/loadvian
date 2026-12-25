#!/bin/zsh
# TD-4020: what the app costs with its window open and after it was closed. Read-only for the user's data: the app runs under
# its own bundle identifier against an isolated service in a marked test home; the installed Loadvian is not touched.
# Usage: closed_window.sh <source tree> <new work folder> [settle seconds] [window seconds]
# The source is copied; the copy gets a small driver that shows every page once and then closes the window by itself.
set -euo pipefail
SRC="${1:A}"; WORK="${2:A}"; SETTLE="${3:-20}"; WINDOW="${4:-60}"
HERE="${0:A:h}"
mkdir -p "$WORK/src"
rsync -a --delete --exclude .git --exclude .build --exclude build --exclude docs "$SRC/" "$WORK/src/"
cd "$WORK/src"
# Says whose copy this is (docs/milestone-closing.md).
printf '{"version":1,"source":"%s","commit":"%s","createdBy":"closed_window.sh","path":"%s"}\n' "$SRC" "$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)" "$WORK/src" > .loadvian-build-copy
# The isolated service needs the development options, also in an optimized build.
sed -i '' 's/, .when(configuration: .debug)//' Package.swift
cat > Sources/SRMApp/MeasureDriver.swift <<'S'
import AppKit
import SRMAppCore
@MainActor enum MeasureDriver {
    static func start(_ model: AppModel, open: Double) {
        Task {
            try? await Task.sleep(for: .seconds(4))
            model.welcomeOpen = false
            // In front of everything: other programs of the user must not cover it (a covered window costs almost nothing).
            let window = NSApp.windows.first { $0.styleMask.contains(.titled) && $0.canBecomeMain && !($0 is NSPanel) }
            window?.level = .floating; window?.orderFrontRegardless()
            for d in Destination.sidebar(Destination.monitor + [.workloads, .production, .settings]) + [.overview] {
                model.selection = d
                try? await Task.sleep(for: .seconds(2))
            }
            // A covered window is drawn rarely: compare only runs that say the same here.
            let w = NSApp.windows.first { $0.styleMask.contains(.titled) && $0.canBecomeMain && !($0 is NSPanel) }
            print("OPEN visible=\(w?.occlusionState.contains(.visible) == true)"); fflush(stdout)
            try? await Task.sleep(for: .seconds(open))
            NSApp.windows.first { $0.styleMask.contains(.titled) && $0.canBecomeMain && !($0 is NSPanel) }?.performClose(nil)
            print("CLOSED"); fflush(stdout)
        }
    }
}
S
sed -i '' "s/^        model.start()\$/        model.start(); MeasureDriver.start(model, open: Double($SETTLE + $WINDOW + 3))/" Sources/SRMApp/SRMApp.swift
grep -q MeasureDriver Sources/SRMApp/SRMApp.swift
for p in SRMApp loadviand; do swift build -c release -j 2 --product $p | tail -1; done
BIN="$(swift build -c release --show-bin-path)"
APP="$WORK/Measure.app"; rm -rf -- "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SRMApp" "$APP/Contents/MacOS/"; cp -R "$BIN/SimulatorResourceManager_SRMApp.bundle" "$APP/Contents/Resources/"
plutil -create xml1 "$APP/Contents/Info.plist"
for kv in CFBundleExecutable=SRMApp CFBundleIdentifier=com.onemsoft.labs.loadvian.measure CFBundlePackageType=APPL CFBundleName=LoadvianMeasure; do
  plutil -insert "${kv%%=*}" -string "${kv#*=}" "$APP/Contents/Info.plist"; done
codesign --force --sign - --timestamp=none "$APP" 2>/dev/null
[[ -x "$WORK/rusage" ]] || swiftc -O "$HERE/loadvian-rusage.swift" -o "$WORK/rusage"
# A short path: a Unix socket name has a limit.
H="$(mktemp -d /private/tmp/lvm.XXXX)"; touch "$H/.loadvian-cleanup-test-home"; mkdir -m 700 "$H/run" "$H/state"
"$BIN/loadviand" run --test-namespace --state-dir "$H/state" --runtime-dir "$H/run" > "$WORK/service.log" 2>&1 & D=$!
sleep 1; kill -0 $D
LOADVIAN_DEV_CLEANUP_EXECUTION=1 LOADVIAN_DEV_CLEANUP_HOME="$H" "$APP/Contents/MacOS/SRMApp" -loadvian.welcomeSeen YES -ApplePersistenceIgnoreState YES > "$WORK/app.log" 2>&1 & A=$!
trap 'kill $A $D 2>/dev/null; wait 2>/dev/null; rm -rf -- "$H"' EXIT
wait_for() { for i in {1..300}; do grep -q "$1" "$WORK/app.log" && return; kill -0 $A || exit 1; sleep 0.5; done; exit 1; }
echo "pressure=$(sysctl -n kern.memorystatus_vm_pressure_level) load=$(sysctl -n vm.loadavg)"
wait_for OPEN; sleep "$SETTLE"; echo "== window open"; grep OPEN "$WORK/app.log"; "$WORK/rusage" "$WINDOW" app=$A service=$D
wait_for CLOSED; sleep "$SETTLE"; echo "== window closed"; "$WORK/rusage" "$WINDOW" app=$A service=$D
