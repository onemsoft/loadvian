import Foundation
import SRMCore

/// One memory reading of a booted simulator (M9), from the same process attribution as `devices resources`.
public struct SimulatorMemoryReading: Sendable, Hashable {
    public var systemBytes: UInt64
    /// Apps installed in the simulator (its `Containers/Bundle/Application`), not part of `systemBytes`.
    public var appBytes: UInt64
    public var processCount: Int
    public var secondsSinceBoot: Double?
    public var complete: Bool

    public init(systemBytes: UInt64, appBytes: UInt64, processCount: Int, secondsSinceBoot: Double?, complete: Bool) {
        self.systemBytes = systemBytes
        self.appBytes = appBytes
        self.processCount = processCount
        self.secondsSinceBoot = secondsSinceBoot
        self.complete = complete
    }
}

public enum SimulatorFootprintReader {
    /// Nil when the simulator's process tree cannot be attributed exactly: no number is better than a wrong one.
    public static func read(udid: String, bootedUDIDs: Set<String>, probe: any ProcessProbe = DarwinProcessProbe(),
                            now: Date = Date()) -> SimulatorMemoryReading? {
        guard case .success(let pids) = probe.listPIDs() else { return nil }
        var records: [Int32: ProcessRecord] = [:]
        for pid in pids {
            if case .record(let r) = probe.read(pid: pid) { records[pid] = r }
        }
        let uid = probe.currentUID
        var sims: [Int32: [String]] = [:]
        for (pid, r) in records where r.name == "launchd_sim" && r.uid == uid {
            if case .success(let u) = probe.launchdSimUDIDs(pid: pid) { sims[pid] = u }
        }
        let (assignments, devices) = Attributor().assign(.init(
            records: records, currentUID: uid, launchdSimUDIDs: sims, bootedUDIDs: Set(bootedUDIDs.map { $0.uppercased() }),
            bundleIdentifiers: [:]))
        guard let root = devices.first(where: { if case .resolved(let u) = $0.value { u == udid } else { false } })?.key,
              let group = assignments[root]?.groupID else { return nil }
        let apps = "/Devices/\(udid)/data/Containers/Bundle/Application/"
        var reading = SimulatorMemoryReading(systemBytes: 0, appBytes: 0, processCount: 0, secondsSinceBoot: nil, complete: true)
        for (pid, a) in assignments where a.groupID == group {
            guard let r = records[pid] else { continue }
            reading.processCount += 1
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
