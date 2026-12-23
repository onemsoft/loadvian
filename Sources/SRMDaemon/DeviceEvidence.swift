import Foundation
import IPCKit
import LeaseKit

/// M4-B minimum S-01 workload attribution for explicitly enrolled real devices.
///
/// Evidence sources (documented Apple interfaces only):
/// - device state from `xcrun simctl list -j` (authoritative for Shutdown/Booted);
/// - same-user process arguments and `SRM_*` markers via `KERN_PROCARGS2` (host-side work that
///   names the UDID: `xcodebuild -destination id=…`, `xctest`, `simctl … <UDID>`);
/// - Loadvian's own tracked executions and in-flight power operations.
///
/// Only a **Shutdown** device with no referencing process and no tracked activity is idle. A booted
/// device's in-device activity (S-01 `launchd_sim` mapping) is not live-verified on the reference
/// host, so a booted device is never idle: reuse across leases requires an approved shutdown first.
public enum DeviceEvidence: String, Sendable, Hashable, Codable {
    case idle
    case busy
    case unknown
    /// Inventory not fresh yet: retry (reconciliation keeps waiting within its bound).
    case pending

    public var observation: WorkloadObservation {
        switch self {
        case .idle: .idle
        case .busy, .pending: .busy
        case .unknown: .unknown
        }
    }
}

public enum DeviceEvidenceRules {
    /// Booted-device idle attribution stays disabled until S-01 is live-verified (pilot step).
    public static let bootedIdleAttributionEnabled = false

    /// - Parameters:
    ///   - bootState: simctl state of the device; nil when the device is not in the inventory.
    ///   - inventoryFresh: the inventory is recent enough to decide.
    ///   - processes: same-user processes; nil when enumeration failed.
    ///   - trackedActivity: a Loadvian execution or power operation is in flight for the device.
    public static func decide(udid: String, bootState: String?, inventoryFresh: Bool, processes: [ObservedProcess]?,
                              trackedActivity: Bool) -> DeviceEvidence {
        if trackedActivity { return .busy }
        guard inventoryFresh else { return .pending }
        guard let bootState else { return .unknown }
        guard let processes else { return .unknown }
        if processes.contains(where: { $0.references(udid: udid) }) { return .busy }
        switch bootState {
        case "Shutdown": return .idle
        case "Booted": return .unknown
        default: return .busy // Booting, Shutting Down, Creating: transitional
        }
    }

    /// Host-side processes (other than the asking client) that reference the device, such as
    /// `xcodebuild`, `xctest` or `simctl`: any → not safe to shut down. The device's own processes
    /// (runtime root, installed apps) are not host work and are not counted (assumption until the
    /// pilot live-verifies a booted device's process tree).
    public static func hostReferences(udid: String, processes: [ObservedProcess], excludingPID: Int32?) -> Int {
        processes.filter { $0.pid != excludingPID && !$0.isInDevice(udid: udid) && $0.references(udid: udid) }.count
    }
}

extension DeviceEvidenceRules {
    /// Host-side work that forbids restarting a simulator for optimization (M9): every process that references the
    /// UDID (as for shutdown), plus work whose simulator cannot be told from its arguments (M9-R1, D-223): it may be
    /// this one. The Simulator window app is a viewer, not work.
    ///
    /// This reduces, but cannot close, the gap to tools that do not use Loadvian: one that starts after the last
    /// check is not stopped by anything, and a tool that talks to CoreSimulator directly names no simulator at all.
    public static func optimizationHostWork(udid: String, processes: [ObservedProcess], excludingPID: Int32?) -> Int {
        processes.filter { p in
            guard p.pid != excludingPID, !p.isInDevice(udid: udid) else { return false }
            let exe = p.executablePath ?? p.arguments.first ?? ""
            if exe.hasSuffix("/Simulator.app/Contents/MacOS/Simulator") { return false }
            return p.references(udid: udid) || isUnattributedWork(p, executable: exe)
        }.count
    }

    /// Tools whose arguments select simulators.
    static let simulatorTools: Set<String> = ["xcodebuild", "simctl", "simslim", "idb", "idb_companion", "maestro", "appium", "detox"]
    /// `simctl` and `simslim` commands that use no simulator.
    private static let neutralCommands: Set<String> = [
        "list", "help", "runtime", "logverbose", "create", "--version", "-v", "version", "--help", "-h", "profiles",
    ]

    /// Work that uses a simulator without naming an exact one.
    static func isUnattributedWork(_ p: ObservedProcess, executable: String) -> Bool {
        // `xcrun simctl …` before it becomes `simctl`, and tools started through an interpreter (`node …/appium`).
        let names = [executable] + p.arguments.prefix(3)
        guard let (index, tool) = names.enumerated().lazy.compactMap({ i, s -> (Int, String)? in
            let name = (s as NSString).lastPathComponent
            return simulatorTools.contains(name) ? (i, name) : nil
        }).first else { return false }
        // Index 0 is the executable, which is argument 0 as well.
        let rest = Array(p.arguments.dropFirst(max(index, 1)))
        switch tool {
        case "xcodebuild": return isUnattributedTestRun(rest)
        case "simctl", "simslim": return isUnattributedSimulatorCommand(rest)
        default: return !rest.contains(where: isSimulatorUDID)
        }
    }

    private static func isUnattributedTestRun(_ arguments: [String]) -> Bool {
        guard arguments.contains(where: { $0 == "test" || $0 == "test-without-building" }) else { return false }
        // A run whose every `-destination` has the exact `id=` of a device names other devices, not this simulator.
        let destinations = zip(arguments, arguments.dropFirst()).filter { $0.0 == "-destination" }.map(\.1)
        return destinations.isEmpty || !destinations.allSatisfy { d in
            let ids = d.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.lowercased().hasPrefix("id=") }
            return ids.count == 1 && isDeviceIdentifier(String(ids[0].dropFirst(3)))
        }
    }

    /// `booted`, `all`, a device name or a missing selector may mean any simulator.
    private static func isUnattributedSimulatorCommand(_ arguments: [String]) -> Bool {
        var rest = arguments[...]
        while let option = rest.first, option == "--set" || option == "--noxpc" {
            rest = rest.dropFirst(option == "--set" ? 2 : 1)
        }
        guard let command = rest.first else { return false }
        if neutralCommands.contains(command.lowercased()) { return false }
        let selectors = rest.dropFirst()
        if selectors.contains(where: { ["booted", "all", "--all"].contains($0.lowercased()) }) { return true }
        return !selectors.contains(where: isSimulatorUDID)
    }

    static func isSimulatorUDID(_ s: String) -> Bool { s.utf8.count == 36 && UUID(uuidString: s) != nil }

    /// A simulator UDID, or a physical device: 40 hex digits, or 8 and 16 hex digits with a dash.
    static func isDeviceIdentifier(_ s: String) -> Bool {
        if isSimulatorUDID(s) { return true }
        func hex(_ t: Substring) -> Bool { t.utf8.allSatisfy { UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || UInt8(ascii: "a")...UInt8(ascii: "f") ~= $0 | 0x20 } }
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        return parts.allSatisfy(hex) && (parts.map(\.utf8.count) == [40] || parts.map(\.utf8.count) == [8, 16])
    }
}

/// Inventory view for evidence: simctl state per UDID with its freshness.
public struct DeviceInventoryView: Sendable {
    public var fresh: Bool
    public var states: [String: String]

    public init(fresh: Bool, states: [String: String]) {
        self.fresh = fresh
        self.states = states
    }
}

/// The production reconciliation probe for `user_enrolled` devices. Synthetic test-namespace
/// devices keep their fixture probe.
public final class SimulatorWorkloadProbe: WorkloadProbe, @unchecked Sendable {
    private let inventory: @Sendable () -> DeviceInventoryView?
    private let processes: any ProcessObserving
    private let activity: @Sendable (String) -> Bool

    public init(inventory: @escaping @Sendable () -> DeviceInventoryView?, processes: any ProcessObserving,
                activity: @escaping @Sendable (String) -> Bool) {
        self.inventory = inventory
        self.processes = processes
        self.activity = activity
    }

    public func evidence(deviceId: String) -> DeviceEvidence {
        if activity(deviceId) { return .busy }
        let inv = inventory()
        return DeviceEvidenceRules.decide(udid: deviceId, bootState: inv?.states[deviceId], inventoryFresh: inv?.fresh ?? false,
                                          processes: processes.evidenceScan(), trackedActivity: false)
    }

    public func observe(deviceId: String) -> WorkloadObservation { evidence(deviceId: deviceId).observation }
}

/// Late-bound activity source: the coordinator is created after the authority and its probe.
public final class ActivityRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [@Sendable (String) -> Bool] = []

    public init() {}

    public func add(_ source: @escaping @Sendable (String) -> Bool) { lock.withLock { sources.append(source) } }

    public func isActive(_ deviceId: String) -> Bool {
        let list = lock.withLock { sources }
        return list.contains { $0(deviceId) }
    }
}

extension SnapshotCache {
    /// simctl state per UDID for evidence decisions; nil when the inventory is unavailable.
    public func deviceInventory() -> DeviceInventoryView? {
        let v = observedDevicesView()
        guard v.status == .fresh || v.status == .stale else { return nil }
        var states: [String: String] = [:]
        for d in v.devices where states[d.udid] == nil { states[d.udid] = d.bootState }
        return DeviceInventoryView(fresh: v.status == .fresh, states: states)
    }
}
