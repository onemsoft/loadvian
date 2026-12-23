import Foundation
import IPCKit
import ProviderKit
import SRMCore
import StorageKit

/// What Loadvian changed on one simulator and what it looked like before (M9, D-217). Written before the tool
/// starts, so the previous state survives a crash at any point.
///
/// Version 3 (M9-R2, D-227, D-228) holds every stored override of the original state, the exact tool build, and which
/// operation wrote it. Earlier versions existed in development builds only and lack some of it, so they count as
/// unreadable.
public struct OptimizationRecord: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, Hashable {
        /// The tool was started (or was about to be) and its result is not established.
        case applying
        case restoring
        /// `target` was verified on the simulator.
        case optimized
        /// The operation ended with a state that is neither the previous nor the wanted one.
        case partial
        /// The original state was read back: the final entry of an operation. It stays in place of a deletion, which
        /// could hit the record of the next operation when it comes late.
        case resolved
    }

    /// The simulator's overrides before Loadvian's first change.
    public struct Original: Codable, Sendable, Hashable {
        /// Disabled services the tool manages: what "restore" goes back to.
        public var disabled: [String]
        /// Always empty for a started operation: such a state is refused, because the tool cannot restore it.
        public var disabledAlwaysEnabled: [String]
        /// Disabled services the tool never touches.
        public var disabledOther: [String]
        /// Services the tool can touch that already had an explicit "enabled" override.
        public var explicitlyEnabled: [String]

        /// Services the tool never touches that had an explicit "enabled" override.
        public var enabledOther: [String]

        init(_ o: OptimizationObservation) {
            disabled = o.disabled.sorted()
            disabledAlwaysEnabled = o.disabledAlwaysEnabled.sorted()
            disabledOther = o.disabledOther.sorted()
            explicitlyEnabled = o.explicitlyEnabled.sorted()
            enabledOther = o.enabledOther.sorted()
        }

        /// Exactly the same overrides: off, explicitly on, or none, for every service.
        func matches(_ o: OptimizationObservation) -> Bool { self == Original(o) }

        /// The tool turns a service on again by writing "enabled"; it cannot remove an override. So the way back is exact
        /// only when every service it would turn off already has an override.
        func canReturn(from target: Set<String>) -> Bool {
            disabledAlwaysEnabled.isEmpty && target.isSubset(of: Set(disabled).union(explicitlyEnabled))
        }

        /// Only the tool's own kind of change separates the two states: the same services have an override, and those the
        /// tool never touches have the same one. Anything else was changed by something else.
        func isReachable(from o: OptimizationObservation) -> Bool {
            let now = Original(o)
            return disabledOther == now.disabledOther && enabledOther == now.enabledOther
                && Set(disabled + disabledAlwaysEnabled + explicitlyEnabled)
                == Set(now.disabled + now.disabledAlwaysEnabled + now.explicitlyEnabled)
        }

        /// Number of services whose override differs: those the tool can touch, and the others.
        func differences(_ o: OptimizationObservation) -> (managed: Int, foreign: Int) {
            func count(_ off: [String], _ on: [String], _ offNow: Set<String>, _ onNow: Set<String>) -> Int {
                Set(off).symmetricDifference(offNow).union(Set(on).symmetricDifference(onNow)).count
            }
            return (count(disabled + disabledAlwaysEnabled, explicitlyEnabled, o.affectedDisabled, o.explicitlyEnabled),
                    count(disabledOther, enabledOther, o.disabledOther, o.enabledOther))
        }
    }

    public static let currentVersion = 3

    public var version = OptimizationRecord.currentVersion
    /// The hold under which this was written: only that operation, or the next one under its own hold, may replace it.
    public var operationId = ""
    /// Counts the writes for this simulator. Set by the journal.
    public var generation = 0
    public var udid: String
    public var name: String
    public var runtime: String
    public var state: State
    public var profile: OptimizationProfile
    /// Categories the user kept in addition to the profile.
    public var keptCategories: [String]
    public var original: Original
    /// Services that should be disabled now.
    public var target: [String]
    /// The tool build whose catalog defines which services are managed.
    public var tool: OptimizationToolIdentity
    public var updatedAt: Date
    public var before: SimulatorFootprint?
    public var after: SimulatorFootprint?

    /// The operation's result is not established.
    var isUnresolved: Bool { state == .applying || state == .restoring }

    /// The simulator has exactly the overrides that turning `target` off leaves behind, and nothing else changed.
    func matchesTarget(_ o: OptimizationObservation) -> Bool {
        let target = Set(target)
        return original.isReachable(from: o) && o.disabledAlwaysEnabled.isEmpty && o.disabled == target
            && o.explicitlyEnabled == Set(original.explicitlyEnabled + original.disabled).subtracting(target)
    }

    /// The state the observed overrides prove. Used after an operation and by recovery alike.
    func settled(by o: OptimizationObservation) -> State {
        if original.matches(o) { return .resolved }
        return state != .restoring && state != .resolved && matchesTarget(o) ? .optimized : .partial
    }
}

public enum JournalEntry: Sendable, Hashable {
    case none
    case record(OptimizationRecord)

    /// The record of a change that is still in effect (or unfinished); nil also for a resolved one.
    var active: OptimizationRecord? {
        if case .record(let r) = self, r.state != .resolved { r } else { nil }
    }

    /// A file exists but cannot be read or belongs to another version: the previous state is unknown.
    case unreadable

    /// The same write of the same operation (the content itself does not survive encoding bit by bit).
    func isSameWrite(as other: JournalEntry) -> Bool {
        switch (self, other) {
        case (.none, .none), (.unreadable, .unreadable): true
        case (.record(let a), .record(let b)): a.generation == b.generation && a.operationId == b.operationId
        default: false
        }
    }
}

public protocol OptimizationJournaling: Sendable {
    func load(_ udid: String) -> JournalEntry
    /// Writes only while `expected` is still what is stored, in one step for all processes; nil when nothing was
    /// (verifiably) written. Returns the record with its new generation.
    func replace(_ expected: JournalEntry, with record: OptimizationRecord) -> OptimizationRecord?
    /// Deletes only while `expected` is still what is stored. For simulators that no longer exist.
    func remove(_ udid: String, expected: JournalEntry) -> Bool
    /// Every simulator with a journal file; nil when the folder cannot be read.
    func recorded() -> [String]?
}

/// One private (0600) file per simulator in Loadvian's own application support folder. Separate from the
/// authority store: no schema change, and the file of one simulator is written only under its daemon hold.
public struct FileOptimizationJournal: OptimizationJournaling {
    static let maxBytes = 256 * 1024
    let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// `~/Library/Application Support/Loadvian/optimization`.
    public static func live() -> FileOptimizationJournal {
        let state = URL(fileURLWithPath: SRMPaths.defaultStateDirectory())
        return FileOptimizationJournal(directory: state.deletingLastPathComponent().appendingPathComponent("optimization"))
    }

    private func url(_ udid: String) -> URL? {
        SimSlimProvider.canonicalUDID(udid) == udid ? directory.appendingPathComponent(udid + ".json") : nil
    }

    public func load(_ udid: String) -> JournalEntry {
        guard let url = url(udid) else { return .unreadable }
        var st = stat()
        if lstat(url.path, &st) != 0 { return errno == ENOENT ? .none : .unreadable }
        guard let data = PrivateFile.read(url, maxBytes: Self.maxBytes),
              let r = try? SRMJSON.decoder().decode(OptimizationRecord.self, from: data),
              r.version == OptimizationRecord.currentVersion, r.udid == udid else { return .unreadable }
        return .record(r)
    }

    public func replace(_ expected: JournalEntry, with record: OptimizationRecord) -> OptimizationRecord? {
        guard expected != .unreadable, let url = url(record.udid) else { return nil }
        return locked {
            guard load(record.udid).isSameWrite(as: expected) else { return nil }
            var next = record
            if case .record(let old) = expected { next.generation = old.generation + 1 } else { next.generation = 1 }
            guard let data = try? SRMJSON.encoder(pretty: false).encode(next) else { return nil }
            do { try PrivateFile.write(data, to: url, durable: true) } catch { return nil }
            // What a later process would find is what counts.
            return PrivateFile.read(url, maxBytes: Self.maxBytes) == data ? next : nil
        }
    }

    public func remove(_ udid: String, expected: JournalEntry) -> Bool {
        guard let url = url(udid) else { return false }
        return locked { load(udid).isSameWrite(as: expected) && PrivateFile.remove(url) ? true : nil } ?? false
    }

    static let lockAttempts = 200

    /// Compare and write are one step for every process of the user. The kernel drops the lock when its holder ends.
    private func locked<T>(_ body: () -> T?) -> T? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path + "/.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        for _ in 0..<Self.lockAttempts {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return body() }
            guard errno == EWOULDBLOCK || errno == EINTR else { return nil }
            usleep(10_000)
        }
        return nil
    }

    public func recorded() -> [String]? {
        var st = stat()
        if lstat(directory.path, &st) != 0 { return errno == ENOENT ? [] : nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        return names.filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }
}
