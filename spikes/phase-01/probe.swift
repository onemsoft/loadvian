// Phase 01 throwaway spike probe (S-01, S-02, S-03, S-04, S-05, S-08).
// READ-ONLY. Not production code. Not part of the Swift package.
//
// Guarantees:
// - never boots, shuts down, creates, erases or deletes simulators
// - never signals or terminates any process
// - reads process arguments ONLY for processes whose executable is launchd_sim,
//   and only extracts UDID-shaped substrings from them
// - never prints executable paths, process names outside fixed groups,
//   project names or user names; output is aggregate JSON on stdout
//
// Build (outside the repo, throwaway):
//   swiftc -swift-version 5 -O spikes/phase-01/probe.swift -o /tmp/srm-phase01-probe
// Run:
//   /tmp/srm-phase01-probe > spikes/phase-01/out/probe.json

import Darwin
import Dispatch
import Foundation

// MARK: - helpers

func monoNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

func sysctlInt<T: FixedWidthInteger>(_ name: String, _ type: T.Type) -> (value: T?, errno: Int32) {
    var v = T.zero
    var size = MemoryLayout<T>.size
    let r = sysctlbyname(name, &v, &size, nil, 0)
    return r == 0 ? (v, 0) : (nil, errno)
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
}

func allPids() -> [pid_t] {
    let n = proc_listallpids(nil, 0)
    guard n > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(n) + 64)
    let got = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
    guard got > 0 else { return [] }
    return Array(pids.prefix(Int(got))).filter { $0 > 0 }
}

func pidPath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    let r = proc_pidpath(pid, &buf, UInt32(buf.count))
    return r > 0 ? String(cString: buf) : nil
}

struct BSDInfo { let ppid: pid_t; let uid: uid_t }

func bsdInfo(_ pid: pid_t) -> BSDInfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    let r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    guard r == size else { return nil }
    return BSDInfo(ppid: pid_t(info.pbi_ppid), uid: info.pbi_uid)
}

enum FootprintResult { case ok(UInt64), denied(Int32), failed(Int32) }

func footprint(_ pid: pid_t) -> FootprintResult {
    var info = rusage_info_v4()
    let r = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    if r == 0 { return .ok(info.ri_phys_footprint) }
    let e = errno
    return (e == EPERM || e == EACCES) ? .denied(e) : .failed(e)
}

/// KERN_PROCARGS2 for a single pid. Used ONLY for launchd_sim processes.
func procArgsText(_ pid: pid_t) -> String? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
    let bytes = buf.prefix(size).map { $0 == 0 ? UInt8(ascii: "\n") : $0 }
    return String(decoding: bytes, as: UTF8.self)
}

let udidRegex = try! NSRegularExpression(pattern: "[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}")

func udids(in text: String) -> [String] {
    let ns = text as NSString
    return udidRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
}

func runBounded(_ argv: [String], timeout: TimeInterval) -> (status: Int32?, bytes: Int, ms: Double, timedOut: Bool, stdout: Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: argv[0])
    p.arguments = Array(argv.dropFirst())
    let out = Pipe(); let err = Pipe()
    p.standardOutput = out; p.standardError = err
    var data = Data()
    let lock = NSLock()
    out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); data.append(d); lock.unlock() }
    err.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }
    let t0 = monoNanos()
    do { try p.run() } catch { return (nil, 0, 0, false, Data()) }
    let deadline = Date().addingTimeInterval(timeout)
    var timedOut = false
    while p.isRunning {
        if Date() > deadline { timedOut = true; p.terminate(); break } // own child only
        usleep(5_000)
    }
    p.waitUntilExit()
    let ms = Double(monoNanos() - t0) / 1_000_000
    out.fileHandleForReading.readabilityHandler = nil
    err.fileHandleForReading.readabilityHandler = nil
    let rest = out.fileHandleForReading.readDataToEndOfFile()
    lock.lock(); data.append(rest); let final = data; lock.unlock()
    return (p.terminationStatus, final.count, ms, timedOut, final)
}

var report: [String: Any] = [:]
report["probe_version"] = 1
report["wall_clock_utc"] = ISO8601DateFormatter().string(from: Date())
report["arch"] = sysctlString("hw.machine") ?? "unknown"
report["model"] = sysctlString("hw.model") ?? "unknown"
report["os_version"] = ProcessInfo.processInfo.operatingSystemVersionString

// MARK: - S-05 pressure sources

var s05: [String: Any] = [:]
let tP0 = monoNanos()
let pressure = sysctlInt("kern.memorystatus_vm_pressure_level", Int32.self)
s05["sysctl_pressure_level_raw"] = pressure.value.map { Int($0) } as Any
s05["sysctl_pressure_errno"] = Int(pressure.errno)
s05["sysctl_read_us"] = Double(monoNanos() - tP0) / 1000
let rawLevel = pressure.value.map { Int($0) }
let pressureIsNormal = rawLevel == 1

var swap = xsw_usage()
var swapSize = MemoryLayout<xsw_usage>.size
if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
    s05["swap_total_bytes"] = swap.xsu_total
    s05["swap_used_bytes"] = swap.xsu_used
    s05["swap_encrypted"] = swap.xsu_encrypted != 0
}

// host_statistics64
var vmStats = vm_statistics64_data_t()
var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
let kr = withUnsafeMutablePointer(to: &vmStats) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
}
if kr == KERN_SUCCESS {
    var pageSize: vm_size_t = 0
    host_page_size(mach_host_self(), &pageSize)
    s05["host_statistics64"] = [
        "page_size": Int(pageSize),
        "free_count": Int(vmStats.free_count),
        "active_count": Int(vmStats.active_count),
        "inactive_count": Int(vmStats.inactive_count),
        "wire_count": Int(vmStats.wire_count),
        "speculative_count": Int(vmStats.speculative_count),
        "compressor_page_count": Int(vmStats.compressor_page_count),
        "internal_page_count": Int(vmStats.internal_page_count),
        "external_page_count": Int(vmStats.external_page_count),
        "purgeable_count": Int(vmStats.purgeable_count),
        "swapins": UInt64(vmStats.swapins),
        "swapouts": UInt64(vmStats.swapouts),
        "compressions": UInt64(vmStats.compressions),
        "decompressions": UInt64(vmStats.decompressions),
    ]
} else {
    s05["host_statistics64_kr"] = Int(kr)
}

// DispatchSource: does it deliver an initial event on registration?
let q = DispatchQueue(label: "srm.probe.pressure")
var events: [[String: Any]] = []
let evLock = NSLock()
let tRegister = monoNanos()
let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: q)
src.setEventHandler {
    let d = src.data
    var name = "other"
    if d.contains(.critical) { name = "critical" } else if d.contains(.warning) { name = "warning" } else if d.contains(.normal) { name = "normal" }
    evLock.lock(); events.append(["after_ms": Double(monoNanos() - tRegister) / 1_000_000, "event": name]); evLock.unlock()
}
src.resume()
Thread.sleep(forTimeInterval: 3.0)
src.cancel()
evLock.lock()
s05["dispatch_source_events_within_3s"] = events
s05["dispatch_source_initial_event_observed"] = !events.isEmpty
evLock.unlock()
report["S-05"] = s05

// MARK: - S-03 / S-04 / S-01 process walk

let myUid = getuid()
let myPid = getpid()
let pids = allPids()
var parents: [pid_t: pid_t] = [:]
var uids: [pid_t: uid_t] = [:]
var paths: [pid_t: String] = [:]
for pid in pids {
    if let b = bsdInfo(pid) { parents[pid] = b.ppid; uids[pid] = b.uid }
    if let p = pidPath(pid) { paths[pid] = p }
}

var s03: [String: Any] = ["process_count": pids.count]
var sameOk = 0, sameDenied = 0, sameFailed = 0, otherOk = 0, otherDenied = 0, otherFailed = 0, noUid = 0
var footprints: [pid_t: UInt64] = [:]
let tWalk = monoNanos()
for pid in pids {
    let r = footprint(pid)
    let same = uids[pid] == myUid
    if uids[pid] == nil { noUid += 1 }
    switch r {
    case .ok(let v): footprints[pid] = v; if same { sameOk += 1 } else { otherOk += 1 }
    case .denied: if same { sameDenied += 1 } else { otherDenied += 1 }
    case .failed: if same { sameFailed += 1 } else { otherFailed += 1 }
    }
}
s03["walk_ms"] = Double(monoNanos() - tWalk) / 1_000_000
s03["same_user"] = ["ok": sameOk, "denied": sameDenied, "failed": sameFailed]
s03["other_users"] = ["ok": otherOk, "denied": otherDenied, "failed": otherFailed]
s03["bsdinfo_unavailable"] = noUid
s03["self_footprint_ok"] = footprints[myPid] != nil
s03["pid1_footprint_ok"] = footprints[1] != nil
report["S-03"] = s03

// S-04 grouping by executable path markers (path never printed)
let groups: [(String, [String])] = [
    ("claude_desktop", ["/Claude.app/"]),
    ("cursor", ["/Cursor.app/"]),
    ("codex_desktop", ["/Codex.app/"]),
    ("chrome", ["/Google Chrome.app/"]),
    ("brave", ["/Brave Browser.app/"]),
    ("xcode", ["/Xcode.app/", "/Xcode-beta.app/"]),
    ("simulator_app", ["/Simulator.app/"]),
    ("core_simulator", ["/CoreSimulator.framework/", "/CoreSimulator/"]),
    ("node_runtime_unattributed", ["/bin/node"]),
    ("claude_cli", ["/.claude/", "/claude/versions/", "/bin/claude"]),
    ("codex_cli", ["/bin/codex", "/codex/"]),
]
var s04: [String: Any] = [:]
var grouped: [String: [String: Any]] = [:]
var unmatchedSameUser = 0
for pid in pids where uids[pid] == myUid {
    guard let path = paths[pid] else { continue }
    var hit: String? = nil
    for (g, markers) in groups where markers.contains(where: { path.contains($0) }) { hit = g; break }
    guard let g = hit else { unmatchedSameUser += 1; continue }
    var e = grouped[g] ?? ["processes": 0, "footprint_bytes": UInt64(0), "footprint_missing": 0]
    e["processes"] = (e["processes"] as! Int) + 1
    if let f = footprints[pid] { e["footprint_bytes"] = (e["footprint_bytes"] as! UInt64) + f } else { e["footprint_missing"] = (e["footprint_missing"] as! Int) + 1 }
    grouped[g] = e
}
s04["groups"] = grouped
s04["same_user_unmatched_processes"] = unmatchedSameUser
s04["note"] = "Sums are attributed phys_footprint per group; NOT host memory usage; shared/compressed memory not deduplicated."
report["S-04"] = s04

// S-01 launchd_sim -> UDID -> process subtree
var s01: [String: Any] = [:]
let simLaunchds = pids.filter { (paths[$0] ?? "").hasSuffix("/launchd_sim") }
s01["launchd_sim_count"] = simLaunchds.count
var children: [pid_t: [pid_t]] = [:]
for (c, p) in parents { children[p, default: []].append(c) }
func subtree(_ root: pid_t) -> [pid_t] {
    var out: [pid_t] = []; var stack = [root]; var seen = Set<pid_t>()
    while let x = stack.popLast() { guard seen.insert(x).inserted else { continue }; out.append(x); stack += children[x] ?? [] }
    return out
}
var mapped: [[String: Any]] = []
for (i, lp) in simLaunchds.enumerated() {
    let ids = Array(Set(udids(in: procArgsText(lp) ?? "")))
    let tree = subtree(lp)
    let fp = tree.compactMap { footprints[$0] }
    mapped.append([
        "index": i,
        "udid_candidates": ids,
        "udid_unique": ids.count == 1,
        "subtree_processes": tree.count,
        "subtree_footprint_bytes": fp.reduce(0, +),
        "subtree_footprint_missing": tree.count - fp.count,
    ])
}
s01["mapped"] = mapped
report["S-01"] = s01

// MARK: - S-02 simctl list latency (read-only)

var s02: [String: Any] = [:]
let iterations = pressureIsNormal ? 10 : 3
s02["pressure_gate"] = pressureIsNormal ? "normal" : "not_normal_reduced_iterations"
var samples: [[String: Any]] = []
for _ in 0..<iterations {
    let r = runBounded(["/usr/bin/xcrun", "simctl", "list", "-j"], timeout: 20)
    samples.append(["ms": r.ms, "status": r.status.map { Int($0) } as Any, "bytes": r.bytes, "timed_out": r.timedOut])
    Thread.sleep(forTimeInterval: 0.5)
}
s02["samples"] = samples
// booted UDIDs for S-01 cross-check (UDIDs only)
let last = runBounded(["/usr/bin/xcrun", "simctl", "list", "devices", "booted", "-j"], timeout: 20)
if let obj = try? JSONSerialization.jsonObject(with: last.stdout) as? [String: Any],
   let devs = obj["devices"] as? [String: [[String: Any]]] {
    s02["booted_udids"] = devs.values.flatMap { $0 }.compactMap { $0["udid"] as? String }
}
report["S-02"] = s02

// MARK: - S-08 DerivedData identity (top-level only, no recursion, no names printed)

var s08: [String: Any] = [:]
let dd = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/DerivedData")
if let entries = try? FileManager.default.contentsOfDirectory(at: dd, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
    let dirs = entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    let hashRe = try! NSRegularExpression(pattern: "^.+-[a-z]{28}$")
    var patternOk = 0, plistOk = 0, wsKey = 0, wsExists = 0, moduleCache = 0
    for d in dirs {
        let n = d.lastPathComponent
        if n == "ModuleCache.noindex" || n == "SymbolCache.noindex" { moduleCache += 1; continue }
        if hashRe.firstMatch(in: n, range: NSRange(location: 0, length: (n as NSString).length)) != nil { patternOk += 1 }
        let plist = d.appendingPathComponent("info.plist")
        if let data = try? Data(contentsOf: plist),
           let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            plistOk += 1
            if let ws = obj["WorkspacePath"] as? String { wsKey += 1; if FileManager.default.fileExists(atPath: ws) { wsExists += 1 } }
        }
    }
    s08 = ["top_level_dirs": dirs.count, "shared_cache_dirs": moduleCache, "name_hash_pattern_match": patternOk,
           "info_plist_readable": plistOk, "workspace_path_key": wsKey, "workspace_path_exists": wsExists]
} else {
    s08["error"] = "derived_data_unreadable_or_missing"
}
report["S-08"] = s08

let out = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(out)
FileHandle.standardOutput.write("\n".data(using: .utf8)!)
