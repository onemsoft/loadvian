# Host Environment

Status: Phase 00 — **verified** by read-only discovery on 2026-12-09 at 14:05 UTC (17:05 local, Europe/Istanbul).
Method: commands executed locally on the Mac through a supervised session. No sudo, no installs, no writes, no simulator state changes. `xcrun simctl` was called only with `list`, `help`, `runtime list`, `runtime match list`. Slow commands were bounded with `perl -e 'alarm N; exec @ARGV'` (GNU `timeout` is not present on stock macOS). Serial number, hardware UUID and provisioning UDID were deliberately excluded.

## 1. Hardware and OS (verified)

| Item | Value | Source |
|---|---|---|
| Model | MacBook Pro, `Mac16,1` | `sysctl hw.model`, `system_profiler SPHardwareDataType` |
| Chip / arch | Apple M4, `arm64` | `machdep.cpu.brand_string`, `uname -m` |
| CPU cores | 10 (4 performance + 6 efficiency), 10 logical | `hw.ncpu`, `hw.perflevel0/1.physicalcpu` |
| Physical memory | 16 GiB (17,179,869,184 bytes) | `hw.memsize` |
| macOS | 27.2.1 (build 26B131) | `sw_vers` |
| Uptime at capture | 27 days 15:57 | `uptime` |

## 2. Developer toolchain (verified)

| Item | Value |
|---|---|
| Installed Xcode | `/Applications/Xcode.app` only |
| Active developer dir | `/Applications/Xcode.app/Contents/Developer` |
| Xcode | 27.2 (27B52) |
| Swift | Apple Swift 6.4.2 (swiftlang-6.4.2.1.9), target `arm64-apple-macosx27.2.0` |
| Homebrew | 7.0.15 at `/opt/homebrew/bin/brew` |
| sqlite3 (system) | 3.54.0 (`/usr/bin/sqlite3`) |
| Not installed | simslim, xcbeautify, xcodes, idb, axe |

## 3. Simulator runtimes and devices (verified)

| Runtime | Build | Storage form | Mount |
|---|---|---|---|
| iOS 26.5 | 23F77 | Disk image, sealed APFS volume (container 18.1 GB, 97.4 % full) | `/Library/Developer/CoreSimulator/Volumes/iOS_23F77` |
| iOS 27.2 | 24B8117 | **Cryptex** mount (container 19.1 GB, 97.3 % full) | `/private/var/run/com.apple.security.cryptexd/mnt/…` |

- `xcrun simctl runtime list`: 2 disk images, total 15.7 GB, both Ready.
- `simctl runtime match list`: iphoneos27.2 SDK → iOS 27.2 runtime; no tvOS/watchOS/visionOS runtimes installed.
- Device types: 134 lines in `simctl list devicetypes`.
- Devices: **20**, all available, **all Shutdown**, none unavailable.
  - iOS 27.2 (11): iPhone 18 Pro, iPhone 18 Pro Max, iPhone 17e, iPhone Air, iPhone 17, iPad mini (A20 Pro), iPad Pro 13" (M5), iPad Pro 11" (M5), iPad Air 13" (M4), iPad Air 11" (M4), iPad (A16).
  - iOS 26.5 (9): iPhone 17 Pro, iPhone 17e, iPhone Air, iPad Pro 13" (M5), iPad Pro 11" (M5), iPad mini (A17 Pro), iPad Air 13" (M4), iPad Air 11" (M4), iPad (A16).
- Booted devices: **none**. `launchd_sim` processes: 0. Simulator.app: not running.

Engineering note: runtime 27.2 is delivered as a cryptex under `/private/var/run/com.apple.security.cryptexd`, not under `/Library/Developer/CoreSimulator/Volumes`. Runtime discovery must use `simctl runtime list -j` / `simctl list runtimes -j`, never hard-coded paths.

## 4. Storage (verified, sizes partially deferred)

| Item | Value |
|---|---|
| APFS container disk3 | 494.4 GB capacity, 411.0 GB in use (83.1 %), 83.3 GB not allocated |
| Data volume (`/System/Volumes/Data`) | 460 GiB, 344 GiB used, 78 GiB available (82 %) per `df -h` |
| VM volume | 16.1 GB (swap files) |
| FileVault | On (System and Data) |
| Purgeable | Not reported by `diskutil info /` on this macOS version |

Developer directory **entry counts** (`ls -A | wc -l`). Sizes were **not** measured: the session's rule was to skip `du` when memory pressure is Warn or worse, and the host was at Warn.

| Path | Entries |
|---|---|
| `~/Library/Developer/CoreSimulator/Devices` | 22 (20 device dirs + `device_set.plist` + `.DS_Store`) |
| `~/Library/Developer/CoreSimulator/Caches` | 1 |
| `~/Library/Developer/Xcode/DerivedData` | 8 (4 project dirs + CompilationCache.noindex, ModuleCache.noindex, SDKExplicitPrecompiledModules, SDKStatCaches.noindex) |
| `~/Library/Developer/Xcode/Archives` | absent |
| `~/Library/Developer/Xcode/iOS DeviceSupport` | 1 |
| `~/Library/Developer/XCTestDevices` | 0 |
| `~/Library/Caches/org.swift.swiftpm` | 5 |
| `~/Library/org.swift.swiftpm` | 3 |
| `~/Library/Logs/CoreSimulator` | 9 |
| `/Library/Developer/CoreSimulator/Images` | `Inbox/` (empty), `images.plist`, `mnt/` (empty) |

**Open item:** byte-level sizes (logical, allocated, APFS private) are deferred to an approved low-load measurement window; see `benchmark-plan.md` §B0.

## 5. Resource state at capture (verified, single snapshot)

| Metric | Value | Source |
|---|---|---|
| Kernel memory pressure level | **2 = WARN** | `sysctl kern.memorystatus_vm_pressure_level` |
| `kern.memorystatus_level` | 32 (% "free" as seen by memorystatus) | sysctl |
| Swap | **14,673 MB used of 15,360 MB (95.5 %)**, encrypted | `sysctl vm.swapusage` |
| Lifetime swapins / swapouts | 258.4 M / 288.4 M | `memory_pressure` |
| Compressor | 6.56 GB occupied (`top`); 819,852 pages stored / 418,145 pages occupied | `top`, `vm_stat` (16 KB pages) |
| Free pages | 5,875 (~92 MB) | `vm_stat` |
| Wired | 4.1 GB | `top` |
| PhysMem | 15 GB used, 93 MB unused | `top` |
| Load average | 4.74 / 3.37 / 2.81 | `vm.loadavg` |
| CPU | 11.8 % user, 8.4 % sys, 79.8 % idle | `top -l 2` |

Top memory consumers (`top` MEM column, which reports footprint including compressed): Claude Helper (Renderer) 2,472 MB; CursorUIViewService 2,303 MB; Google Chrome Helper 1,948 MB; WindowServer 1,702 MB (61 % CPU); Brave Helper 1,544 MB; Chrome Helper 1,255 MB; Cursor Helper (Renderer) 1,113 MB; node 1,009 MB.

Matching agent/simulator processes (`ps` RSS, 50 processes, 2,243 MB RSS total): Claude desktop + helpers, 4 `claude` CLI processes (461 MB RSS), Cursor + helpers + `cursor-agent`, idle CoreSimulator infrastructure (CoreSimulatorService, simdiskimaged, SimLaunchHost ×2, SimulatorTrampoline, SimStreamProcessorService, SimAudioProcessorService — together < 6 MB RSS). No Xcode, xcodebuild, SWBBuildService, swift-frontend, clang, ld, SourceKitService or xctest was running.

Measurement caveat: RSS undercounts memory that has been compressed or swapped and double-counts shared pages; `top` RPRVT/VPRVT returned N/A on macOS 27. The product must use `phys_footprint` (see `technical-feasibility.md`).

## 6. Interpretation (assessment, not measurement)

1. **The host is already memory-constrained before any simulator is booted.** Pressure WARN, swap 95 % full and ~92 MB free on a 16 GB machine with zero simulators running. Electron/Chromium-based tools (Claude desktop, Cursor, Chrome, Brave) are the dominant consumers in this snapshot.
2. Per SimSlim's published numbers (not reproduced), one stock iOS simulator costs ≈ 4 GB phys_footprint and a slim one ≈ 0.9 GB. On this host a single stock simulator would add pressure to an already saturated swap file. This supports admission control as a first-class feature, and suggests the product must also **report non-simulator pressure honestly** instead of implying simulators are the only cause.
3. This is a single snapshot after 27 days of uptime; it does not establish a baseline. Benchmark B0 (`benchmark-plan.md`) defines a proper baseline.
4. Disk: 78–83 GB free (~17 %). Two runtimes consume ~15.7 GB. DerivedData holds 4 projects; sizes unknown.

## 7. Existing project folder

`~/Sites/htdocs/onemsoft-labs/simulator-resource-manager` existed before Phase 00, was **empty**, and is not a git repository. Phase 00 documentation is placed there (new files only).
