import Foundation
import SRMCore

/// Confidence of a group total.
public enum GroupConfidence: String, Sendable, Hashable, Codable {
    /// Every member matched by its own identity and every footprint was readable.
    case high
    /// Some members were inherited/enclosed, or some footprints were unreadable.
    case partial
    /// The owner cannot be determined from the evidence collected.
    case ambiguous
    /// Nothing is known about the owner.
    case unknown
}

/// Where one process was assigned. Every process is assigned to exactly one group (no double counting).
public struct ProcessAssignment: Sendable, Hashable {
    public var groupID: String
    public var kind: ApplicationKind
    public var basis: MatchBasis
    /// Bundle identifier for `.otherApplication`, UDID for `.simulatorDevice`.
    public var key: String?
}

public struct ProcessSummary: Sendable, Hashable, Codable {
    public var pid: Int32
    /// Executable basename only (never the full path or arguments).
    public var name: String
    public var basis: MatchBasis
    public var footprintBytes: Measured<UInt64>
    public var residentBytes: Measured<UInt64>
    public var virtualBytes: Measured<UInt64>
    public var cpuPercent: Measured<Double>
}

public struct GroupSummary: Sendable, Hashable, Codable {
    public var id: String
    public var kind: ApplicationKind
    public var label: String
    /// Bundle identifier or simulator UDID, when the group is keyed.
    public var key: String?
    public var processCount: Int
    /// Sum of `phys_footprint` over members whose footprint was readable.
    public var footprintBytes: Measured<UInt64>
    public var footprintUnreadableCount: Int
    /// Sum of resident size. Shared pages are counted once per process: NOT comparable to footprint.
    public var residentBytesNonAdditive: Measured<UInt64>
    /// Percent of one CPU core over the interval since the previous scan (can exceed 100).
    public var cpuPercent: Measured<Double>
    public var confidence: GroupConfidence
    public var reasons: [String]
    public var topProcesses: [ProcessSummary]
}

/// Device-level simulator attribution. Shared CoreSimulator services are never divided among devices.
public struct SimulatorDeviceAttribution: Sendable, Hashable, Codable {
    public var udid: String
    public var status: AttributionConfidence
    public var launchdSimPID: Int32?
    public var processCount: Int
    public var footprintBytes: Measured<UInt64>
    public var cpuPercent: Measured<Double>
    public var notes: [String]
}

public struct AttributionScan: Sendable, Hashable, Codable {
    public var collectedAt: MeasurementTimestamp
    public var scanDurationSeconds: Double
    public var processesListed: Int
    public var processesRead: Int
    public var exitedDuringScan: Int
    public var deniedBasicInfo: Int
    public var groups: [GroupSummary]
    public var simulatorDevices: [SimulatorDeviceAttribution]
    /// Interval used for CPU percentages; nil on the first scan.
    public var cpuIntervalSeconds: Double?
    public var notes: [String]
}

/// Pure classification of a process table snapshot. Deterministic given its inputs.
public struct Attributor: Sendable {
    public var rules: ApplicationRules
    public var maxAncestorDepth: Int

    public init(rules: ApplicationRules = .standard, maxAncestorDepth: Int = 16) {
        self.rules = rules
        self.maxAncestorDepth = maxAncestorDepth
    }

    /// Inputs gathered by the scanner.
    public struct Input: Sendable {
        public var records: [Int32: ProcessRecord]
        public var currentUID: UInt32
        /// launchd_sim pid → UDIDs found in its arguments.
        public var launchdSimUDIDs: [Int32: [String]]
        /// Booted devices from the simulator inventory (canonical UDIDs).
        public var bootedUDIDs: Set<String>
        public var bundleIdentifiers: [String: String]

        public init(records: [Int32: ProcessRecord], currentUID: UInt32, launchdSimUDIDs: [Int32: [String]] = [:],
                    bootedUDIDs: Set<String> = [], bundleIdentifiers: [String: String] = [:]) {
            self.records = records
            self.currentUID = currentUID
            self.launchdSimUDIDs = launchdSimUDIDs
            self.bootedUDIDs = bootedUDIDs
            self.bundleIdentifiers = bundleIdentifiers
        }
    }

    public enum DeviceResolution: Sendable, Hashable {
        case resolved(String)
        case notFound
        case ambiguous([String])
    }

    /// Resolves a launchd_sim to one booted device. Multiple or zero matches are reported, not guessed.
    public static func resolveDevice(candidates: [String], booted: Set<String>) -> DeviceResolution {
        let matches = Array(Set(candidates.map { $0.uppercased() }).intersection(booted)).sorted()
        switch matches.count {
        case 1: return .resolved(matches[0])
        case 0: return .notFound
        default: return .ambiguous(matches)
        }
    }

    /// Verified parent: exists, is not launchd, and started no later than the child (guards against PID reuse).
    func verifiedParent(of record: ProcessRecord, in records: [Int32: ProcessRecord]) -> ProcessRecord? {
        guard record.parentPID > 1, record.parentPID != record.identity.pid,
              let parent = records[record.parentPID],
              parent.identity.startMicroseconds <= record.identity.startMicroseconds else { return nil }
        return parent
    }

    func ownMatch(_ r: ProcessRecord, bundleIDs: [String: String]) -> (ApplicationKind, MatchBasis, String?)? {
        if let found = rules.executableNames.first(where: { $0.name == r.name }) {
            return (found.kind, .executableName, nil)
        }
        guard let path = r.executablePath else { return nil }
        if rules.claudeCodeInstallPathFragments.contains(where: { path.contains($0) }) {
            return (.claudeCodeCLI, .executableName, nil)
        }
        if rules.coreSimulatorPathFragments.contains(where: { path.contains($0) }) {
            return (.coreSimulatorServices, .frameworkPath, nil)
        }
        if let inner = ApplicationRules.appBundles(in: path).first,
           path.hasPrefix(inner + "/Contents/MacOS/"),
           let rule = rules.bundleRule(identifier: bundleIDs[inner], bundlePath: inner) {
            return (rule.kind, .bundleMainExecutable, nil)
        }
        return nil
    }

    func enclosingMatch(_ r: ProcessRecord, bundleIDs: [String: String]) -> (ApplicationKind, MatchBasis, String?)? {
        guard let path = r.executablePath else { return nil }
        let bundles = ApplicationRules.appBundles(in: path)
        for b in bundles {
            if let rule = rules.bundleRule(identifier: bundleIDs[b], bundlePath: b) {
                return (rule.kind, .enclosingBundle, nil)
            }
        }
        // Unknown application: group by the outermost bundle so helpers stay with their app.
        if let outer = bundles.last {
            let key = bundleIDs[outer] ?? (outer as NSString).lastPathComponent
            return (.otherApplication, .enclosingBundle, key)
        }
        return nil
    }

    public func assign(_ input: Input) -> (assignments: [Int32: ProcessAssignment], devices: [Int32: DeviceResolution]) {
        // 1. Resolve launchd_sim processes to booted devices.
        var deviceOfLaunchd: [Int32: DeviceResolution] = [:]
        for (pid, r) in input.records where r.name == "launchd_sim" && r.uid == input.currentUID {
            deviceOfLaunchd[pid] = Self.resolveDevice(candidates: input.launchdSimUDIDs[pid] ?? [], booted: input.bootedUDIDs)
        }

        var memo: [Int32: ProcessAssignment] = [:]

        func simulatorAncestor(_ r: ProcessRecord) -> (pid: Int32, DeviceResolution)? {
            var current: ProcessRecord? = r
            var depth = 0
            while let c = current, depth <= maxAncestorDepth {
                if let d = deviceOfLaunchd[c.identity.pid] { return (c.identity.pid, d) }
                current = verifiedParent(of: c, in: input.records)
                depth += 1
            }
            return nil
        }

        func inheritedKind(_ r: ProcessRecord, _ input: Input) -> ApplicationKind? {
            var current = verifiedParent(of: r, in: input.records)
            var depth = 0
            while let p = current, depth < maxAncestorDepth {
                if let own = ownMatch(p, bundleIDs: input.bundleIdentifiers), own.0.isInheritable { return own.0 }
                current = verifiedParent(of: p, in: input.records)
                depth += 1
            }
            return nil
        }

        func classify(_ r: ProcessRecord) -> ProcessAssignment {
            if let m = memo[r.identity.pid] { return m }
            let result: ProcessAssignment
            if r.uid != input.currentUID {
                result = ProcessAssignment(groupID: ApplicationKind.otherUsers.rawValue, kind: .otherUsers, basis: .none)
            } else if let ancestor = simulatorAncestor(r) {
                switch ancestor.1 {
                case .resolved(let udid):
                    result = ProcessAssignment(groupID: "simulator_device:\(udid)", kind: .simulatorDevice,
                                               basis: .simulatorSubtree, key: udid)
                case .notFound, .ambiguous:
                    result = ProcessAssignment(groupID: ApplicationKind.simulatorUnresolved.rawValue,
                                               kind: .simulatorUnresolved, basis: .simulatorSubtree)
                }
            } else if let own = ownMatch(r, bundleIDs: input.bundleIdentifiers) {
                result = ProcessAssignment(groupID: own.0.rawValue, kind: own.0, basis: own.1, key: own.2)
            } else if let path = r.executablePath,
                      rules.simulatorRuntimePathFragments.contains(where: { path.contains($0) }) {
                result = ProcessAssignment(groupID: ApplicationKind.simulatorUnresolved.rawValue,
                                           kind: .simulatorUnresolved, basis: .frameworkPath)
            } else if let inherited = inheritedKind(r, input) {
                result = ProcessAssignment(groupID: inherited.rawValue, kind: inherited, basis: .inheritedFromAncestor)
            } else if let enclosed = enclosingMatch(r, bundleIDs: input.bundleIdentifiers) {
                let id = enclosed.0 == .otherApplication ? "bundle:\(enclosed.2 ?? "unknown")" : enclosed.0.rawValue
                result = ProcessAssignment(groupID: id, kind: enclosed.0, basis: enclosed.1, key: enclosed.2)
            } else if rules.interpreters.contains(r.name) {
                result = ProcessAssignment(groupID: ApplicationKind.ambiguousRuntime.rawValue, kind: .ambiguousRuntime,
                                           basis: .interpreterWithoutOwner)
            } else if let path = r.executablePath, rules.systemPathPrefixes.contains(where: { path.hasPrefix($0) }) {
                result = ProcessAssignment(groupID: ApplicationKind.macosServices.rawValue, kind: .macosServices,
                                           basis: .systemPath)
            } else {
                result = ProcessAssignment(groupID: ApplicationKind.unattributed.rawValue, kind: .unattributed, basis: .none)
            }
            memo[r.identity.pid] = result
            return result
        }

        var out: [Int32: ProcessAssignment] = [:]
        for pid in input.records.keys.sorted() {
            if let r = input.records[pid] { out[pid] = classify(r) }
        }
        return (out, deviceOfLaunchd)
    }
}
