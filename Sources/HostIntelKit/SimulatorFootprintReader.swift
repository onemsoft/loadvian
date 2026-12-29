import Foundation
import SRMCore

/// One memory reading of a booted simulator (M9), from the same process attribution as `devices resources`.
public struct SimulatorMemoryReading: Sendable, Hashable {
    public var systemBytes: UInt64
    /// Apps installed in the simulator (its `Containers/Bundle/Application`), not part of `systemBytes`.
    public var appBytes: UInt64
    /// Running apps, installed or part of the system (without their extensions and `systemHosts`).
    public var appProcessCount: Int
    public var processCount: Int
    public var secondsSinceBoot: Double?
    public var complete: Bool
    /// Processor time of each of its processes until now. Nil when one of them could not be read.
    public var cpuTimes: [ProcessIdentity: UInt64]? = [:]

    /// Processor time its processes used since `earlier`. Nil when that cannot be said: a reading has a hole, a process that had
    /// worked is gone and took its last part with it, or a time went backwards. A new process counts with all of its time.
    public func cpuNanoseconds(since earlier: SimulatorMemoryReading) -> UInt64? {
        guard complete, earlier.complete, let now = cpuTimes, let then = earlier.cpuTimes else { return nil }
        guard then.allSatisfy({ $0.value == 0 || now[$0.key].map { [was = $0.value] in $0 >= was } == true }) else { return nil }
        return now.reduce(0) { $0 &+ ($1.value - (then[$1.key] ?? 0)) }
    }

    public init(systemBytes: UInt64, appBytes: UInt64, appProcessCount: Int, processCount: Int, secondsSinceBoot: Double?,
                complete: Bool) {
        self.systemBytes = systemBytes
        self.appBytes = appBytes
        self.appProcessCount = appProcessCount
        self.processCount = processCount
        self.secondsSinceBoot = secondsSinceBoot
        self.complete = complete
    }
}

public enum SimulatorFootprintReader {
    /// Packaged as apps, but started by the system to draw wallpapers and widgets, never opened by a user. They belong to
    /// the background services an optimization stops, so they are memory to compare and no workload (V-2501).
    static let systemHosts = ["/RuntimeRoot/Applications/PosterBoard.app/", "/RuntimeRoot/Applications/WidgetRenderer_"]

    /// The `launchd_sim` processes of one simulator: none when it is not running, one when it is. Nil when a process that
    /// could be one cannot be read.
    public static func roots(udid: String, probe: any ProcessProbe = DarwinProcessProbe()) -> [ProcessIdentity]? {
        guard case .success(let pids) = probe.listPIDs() else { return nil }
        let uid = probe.currentUID
        var out: [ProcessIdentity] = []
        for pid in pids {
            guard case .record(let r) = probe.read(pid: pid) else {
                switch probe.owner(pid: pid) {
                case .gone: continue
                case .user(let owner) where owner != uid: continue
                case .user, .unknown: return nil
                }
            }
            guard r.name == "launchd_sim", r.uid == uid else { continue }
            guard case .success(let udids) = probe.launchdSimUDIDs(pid: pid), !udids.isEmpty else { return nil }
            if udids.contains(where: { $0.uppercased() == udid }) { out.append(r.identity) }
        }
        return out
    }

    /// Nil when the simulator's process tree cannot be attributed exactly: no number is better than a wrong one.
    public static func read(udid: String, bootedUDIDs: Set<String>, probe: any ProcessProbe = DarwinProcessProbe(),
                            now: Date = Date()) -> SimulatorMemoryReading? {
        guard case .success(let pids) = probe.listPIDs() else { return nil }
        var records: [Int32: ProcessRecord] = [:]
        let uid = probe.currentUID
        var complete = true
        for pid in pids {
            if case .record(let r) = probe.read(pid: pid) {
                records[pid] = r
                continue
            }
            switch probe.owner(pid: pid) {
            case .gone: break
            case .user(let owner) where owner != uid: break
            // It may be part of the simulator, so the sum has a hole: a running process of this user, or one about
            // which nothing at all could be read (M9-R2, D-230).
            case .user, .unknown: complete = false
            }
        }
        var sims: [Int32: [String]] = [:]
        for (pid, r) in records where r.name == "launchd_sim" && r.uid == uid {
            if case .success(let u) = probe.launchdSimUDIDs(pid: pid) { sims[pid] = u }
        }
        let (assignments, devices) = Attributor().assign(.init(
            records: records, currentUID: uid, launchdSimUDIDs: sims, bootedUDIDs: Set(bootedUDIDs.map { $0.uppercased() }),
            bundleIdentifiers: [:]))
        guard let root = devices.first(where: { if case .resolved(let u) = $0.value { u == udid } else { false } })?.key,
              let group = assignments[root]?.groupID else { return nil }
        let device = "/Devices/\(udid)/"
        let apps = "/Devices/\(udid)/data/Containers/Bundle/Application/"
        var reading = SimulatorMemoryReading(systemBytes: 0, appBytes: 0, appProcessCount: 0, processCount: 0, secondsSinceBoot: nil,
                                             complete: complete)
        for (pid, a) in assignments {
            guard let r = records[pid] else { continue }
            guard a.groupID == group else {
                // A process of a simulator whose parent chain is broken cannot be given to one simulator.
                if r.uid == uid, (a.kind == .simulatorUnresolved && a.basis == .frameworkPath) || r.executablePath?.contains(device) == true { reading.complete = false }
                continue
            }
            reading.processCount += 1
            if let t = r.cpuTimeNanoseconds.value { reading.cpuTimes?[r.identity] = t } else { reading.cpuTimes = nil }
            if let path = r.executablePath, path.contains(apps) || path.contains("/RuntimeRoot/Applications/"), !path.contains(".appex/"),
               !systemHosts.contains(where: path.contains) {
                reading.appProcessCount += 1
            }
            guard let bytes = r.footprintBytes.value else {
                reading.complete = false
                continue
            }
            if r.executablePath?.contains(apps) == true { reading.appBytes += bytes } else { reading.systemBytes += bytes }
        }
        reading.secondsSinceBoot = records[root].map {
            max(0, now.timeIntervalSince1970 - Double($0.identity.startMicroseconds) / 1e6)
        }
        return reading
    }
}
