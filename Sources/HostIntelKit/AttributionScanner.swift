import Foundation
import SRMCore

/// Scans the process table once per call and aggregates it into exclusive groups.
/// Keeps the previous scan's CPU times (keyed by PID + start time) to derive CPU percentages,
/// so a reused PID is never mistaken for the old process.
public actor AttributionScanner {
    private let probe: any ProcessProbe
    private let clock: any SRMClock
    private let attributor: Attributor
    private let topProcessesPerGroup: Int
    private var previousCPU: [ProcessIdentity: UInt64] = [:]
    private var previousAt: MeasurementTimestamp?
    /// Bundle identifiers are stable for a bundle path within a run; cached to avoid re-reading Info.plist.
    private var bundleCache: [String: String] = [:]
    private var bundleMisses: Set<String> = []

    public init(probe: any ProcessProbe = DarwinProcessProbe(), clock: any SRMClock = SystemClock(),
                attributor: Attributor = Attributor(), topProcessesPerGroup: Int = 3) {
        self.probe = probe
        self.clock = clock
        self.attributor = attributor
        self.topProcessesPerGroup = max(0, topProcessesPerGroup)
    }

    public static let notes = [
        "Group memory is the sum of phys_footprint of readable members; resident size is reported separately and is not additive.",
        "Virtual size is reserved address space, not memory use; it is never summed.",
        "Each process belongs to exactly one group; shared CoreSimulator services are never divided among devices.",
        "Process arguments and environment are not read, except UUID substrings from launchd_sim arguments.",
        "Other users' processes are counted but their footprint is not readable without privileges.",
        "Simulator device attribution relies on the launchd_sim argument hypothesis (S-01); it is not live-verified.",
    ]

    /// - Parameter bootedUDIDs: canonical UDIDs of booted devices from the simulator inventory.
    public func scan(bootedUDIDs: Set<String> = []) -> Result<AttributionScan, ProbeFailure> {
        let start = clock.now()
        let pids: [Int32]
        switch probe.listPIDs() {
        case .success(let p): pids = p
        case .failure(let f): return .failure(f)
        }
        var records: [Int32: ProcessRecord] = [:]
        var exited = 0, denied = 0
        for pid in pids {
            switch probe.read(pid: pid) {
            case .record(let r): records[pid] = r
            case .exited: exited += 1
            case .denied: denied += 1
            }
        }
        let uid = probe.currentUID
        var simUDIDs: [Int32: [String]] = [:]
        for (pid, r) in records where r.name == "launchd_sim" && r.uid == uid {
            if case .success(let u) = probe.launchdSimUDIDs(pid: pid) { simUDIDs[pid] = u }
        }
        var bundleIDs: [String: String] = [:]
        for r in records.values where r.uid == uid {
            guard let path = r.executablePath else { continue }
            for b in ApplicationRules.appBundles(in: path) where bundleIDs[b] == nil {
                if let cached = bundleCache[b] {
                    bundleIDs[b] = cached
                } else if !bundleMisses.contains(b) {
                    if let id = probe.bundleIdentifier(appPath: b) {
                        bundleCache[b] = id
                        bundleIDs[b] = id
                    } else {
                        bundleMisses.insert(b)
                    }
                }
            }
        }

        let input = Attributor.Input(records: records, currentUID: uid, launchdSimUDIDs: simUDIDs,
                                     bootedUDIDs: Set(bootedUDIDs.map { $0.uppercased() }), bundleIdentifiers: bundleIDs)
        let (assignments, devices) = attributor.assign(input)
        let end = clock.now()

        // CPU deltas against the previous scan.
        let interval: Double? = previousAt.flatMap { prev in
            end.monotonicNanoseconds > prev.monotonicNanoseconds
                ? Double(end.monotonicNanoseconds - prev.monotonicNanoseconds) / 1e9 : nil
        }
        var cpuNow: [ProcessIdentity: UInt64] = [:]
        var cpuPercent: [Int32: Measured<Double>] = [:]
        let cpuSource = "delta proc_pid_rusage cpu time"
        for (pid, r) in records {
            guard let t = r.cpuTimeNanoseconds.value else {
                cpuPercent[pid] = .missing(unit: "% of one core", source: cpuSource, validity: r.cpuTimeNanoseconds.validity,
                                           detail: r.cpuTimeNanoseconds.detail)
                continue
            }
            cpuNow[r.identity] = t
            guard let interval, interval >= 0.5 else {
                cpuPercent[pid] = .missing(unit: "% of one core", source: cpuSource, validity: .insufficientData,
                                           detail: "first scan or interval too short")
                continue
            }
            guard let old = previousCPU[r.identity] else {
                cpuPercent[pid] = .missing(unit: "% of one core", source: cpuSource, validity: .insufficientData,
                                           detail: "process not present in previous scan")
                continue
            }
            guard t >= old else {
                cpuPercent[pid] = .missing(unit: "% of one core", source: cpuSource, validity: .discontinuity,
                                           detail: "cpu time decreased")
                continue
            }
            cpuPercent[pid] = .valid(Double(t - old) / 1e9 / interval * 100, unit: "% of one core", source: cpuSource,
                                     derivation: .derived, confidence: .high)
        }
        previousCPU = cpuNow
        previousAt = end

        let groups = Self.summarize(records: records, assignments: assignments, cpu: cpuPercent,
                                    hasInterval: interval != nil, top: topProcessesPerGroup)
        let simDevices = Self.deviceAttributions(devices: devices, booted: input.bootedUDIDs, groups: groups)
        return .success(AttributionScan(
            collectedAt: end,
            scanDurationSeconds: Double(end.monotonicNanoseconds &- start.monotonicNanoseconds) / 1e9,
            processesListed: pids.count, processesRead: records.count, exitedDuringScan: exited,
            deniedBasicInfo: denied, groups: groups, simulatorDevices: simDevices,
            cpuIntervalSeconds: interval, notes: Self.notes))
    }

    static func summarize(records: [Int32: ProcessRecord], assignments: [Int32: ProcessAssignment],
                          cpu: [Int32: Measured<Double>], hasInterval: Bool, top: Int) -> [GroupSummary] {
        let byGroup = Dictionary(grouping: assignments.keys.sorted(), by: { assignments[$0]!.groupID })
        var out: [GroupSummary] = []
        for (groupID, pids) in byGroup {
            guard let first = assignments[pids[0]] else { continue }
            let kind = first.kind
            var footprint: UInt64 = 0, resident: UInt64 = 0
            var footprintMissing = 0, residentMissing = 0
            var cpuSum = 0.0, cpuMissing = 0
            var weakMembers = 0
            var summaries: [ProcessSummary] = []
            for pid in pids {
                guard let r = records[pid], let a = assignments[pid] else { continue }
                if let f = r.footprintBytes.value { footprint = footprint.addingReportingOverflow(f).partialValue } else { footprintMissing += 1 }
                if let x = r.residentBytes.value { resident = resident.addingReportingOverflow(x).partialValue } else { residentMissing += 1 }
                let c = cpu[pid] ?? .missing(unit: "% of one core", source: "delta proc_pid_rusage cpu time",
                                             validity: .insufficientData)
                if let v = c.value { cpuSum += v } else { cpuMissing += 1 }
                if [.inheritedFromAncestor, .enclosingBundle, .interpreterWithoutOwner].contains(a.basis) { weakMembers += 1 }
                summaries.append(ProcessSummary(pid: pid, name: r.name, basis: a.basis, footprintBytes: r.footprintBytes,
                                                residentBytes: r.residentBytes, virtualBytes: r.virtualBytes, cpuPercent: c))
            }
            let source = "sum phys_footprint (proc_pid_rusage)"
            let readable = pids.count - footprintMissing
            let footprintM: Measured<UInt64> = readable > 0
                ? .valid(footprint, unit: "bytes", source: source, derivation: .derived,
                         confidence: footprintMissing == 0 ? .high : .low,
                         detail: footprintMissing == 0 ? nil : "\(footprintMissing) member(s) unreadable: lower bound")
                : .missing(unit: "bytes", source: source, validity: .permissionDenied, detail: "no member footprint readable")
            let residentM: Measured<UInt64> = pids.count - residentMissing > 0
                ? .valid(resident, unit: "bytes", source: "sum ri_resident_size (non-additive)", derivation: .derived,
                         confidence: .low, detail: "shared pages counted per process")
                : .missing(unit: "bytes", source: "sum ri_resident_size (non-additive)", validity: .permissionDenied)
            let cpuM: Measured<Double>
            if !hasInterval {
                cpuM = .missing(unit: "% of one core", source: "sum delta cpu time", validity: .insufficientData,
                                detail: "first scan")
            } else if cpuMissing == pids.count {
                cpuM = .missing(unit: "% of one core", source: "sum delta cpu time", validity: .insufficientData,
                                detail: "no member has a cpu delta")
            } else {
                cpuM = .valid(cpuSum, unit: "% of one core", source: "sum delta cpu time", derivation: .derived,
                              confidence: cpuMissing == 0 ? .high : .medium,
                              detail: cpuMissing == 0 ? nil : "\(cpuMissing) member(s) without delta")
            }
            var reasons: [String] = []
            let confidence: GroupConfidence
            switch kind {
            case .ambiguousRuntime, .simulatorUnresolved:
                confidence = .ambiguous
                reasons.append(kind == .ambiguousRuntime ? "interpreter owner unknown without reading arguments (Q-021)"
                                                         : "simulator device could not be resolved")
            case .unattributed, .otherUsers:
                confidence = .unknown
            case .macosServices:
                reasons.append("system location; services may work on behalf of an application (responsible process not resolved)")
                if footprintMissing > 0 { reasons.append("\(footprintMissing) member footprint(s) unreadable") }
                confidence = footprintMissing == 0 ? .high : .partial
            case .simulatorDevice:
                confidence = .partial
                reasons.append("device mapping via launchd_sim arguments (S-01 not live-verified)")
            default:
                if weakMembers > 0 { reasons.append("\(weakMembers) member(s) matched via ancestor or enclosing bundle") }
                if footprintMissing > 0 { reasons.append("\(footprintMissing) member footprint(s) unreadable") }
                confidence = (weakMembers == 0 && footprintMissing == 0) ? .high : .partial
            }
            let topList = summaries
                .sorted { ($0.footprintBytes.value ?? 0, $1.pid) > ($1.footprintBytes.value ?? 0, $0.pid) }
                .prefix(top)
            out.append(GroupSummary(id: groupID, kind: kind, label: kind.label, key: first.key, processCount: pids.count,
                                    footprintBytes: footprintM, footprintUnreadableCount: footprintMissing,
                                    residentBytesNonAdditive: residentM, cpuPercent: cpuM, confidence: confidence,
                                    reasons: reasons, topProcesses: Array(topList)))
        }
        return out.sorted { ($0.footprintBytes.value ?? 0, $1.id) > ($1.footprintBytes.value ?? 0, $0.id) }
    }

    static func deviceAttributions(devices: [Int32: Attributor.DeviceResolution], booted: Set<String>,
                                   groups: [GroupSummary]) -> [SimulatorDeviceAttribution] {
        var out: [SimulatorDeviceAttribution] = []
        var resolved: [String: Int32] = [:]
        var ambiguousNotes: [String] = []
        for (pid, d) in devices.sorted(by: { $0.key < $1.key }) {
            switch d {
            case .resolved(let u): resolved[u] = pid
            case .ambiguous(let list): ambiguousNotes.append("launchd_sim pid \(pid) matches \(list.count) booted devices")
            case .notFound: ambiguousNotes.append("launchd_sim pid \(pid) matches no booted device")
            }
        }
        for udid in booted.sorted() {
            if let pid = resolved[udid], let g = groups.first(where: { $0.kind == .simulatorDevice && $0.key == udid }) {
                out.append(SimulatorDeviceAttribution(udid: udid, status: .matchedPartial, launchdSimPID: pid,
                                                      processCount: g.processCount, footprintBytes: g.footprintBytes,
                                                      cpuPercent: g.cpuPercent,
                                                      notes: ["S-01 hypothesis: launchd_sim argument contains the UDID",
                                                              "shared CoreSimulator services excluded"]))
            } else {
                let unresolvedExists = !ambiguousNotes.isEmpty
                out.append(SimulatorDeviceAttribution(
                    udid: udid, status: unresolvedExists ? .ambiguous : .notFound, launchdSimPID: nil, processCount: 0,
                    footprintBytes: .missing(unit: "bytes", source: "sum phys_footprint (proc_pid_rusage)",
                                             validity: .unavailable, detail: "no launchd_sim resolved for this device"),
                    cpuPercent: .missing(unit: "% of one core", source: "sum delta cpu time", validity: .unavailable),
                    notes: ambiguousNotes))
            }
        }
        return out
    }
}
