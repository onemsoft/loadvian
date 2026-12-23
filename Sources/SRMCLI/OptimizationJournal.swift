import Foundation
import IPCKit
import ProviderKit
import SRMCore
import StorageKit

/// What Loadvian changed on one simulator and what it looked like before (M9, D-217). Written before the tool
/// starts, so the previous state survives a crash at any point.
///
/// Version 2 (M9-R1, D-221) holds every stored override of the original state and the exact tool build. Version 1
/// existed in development builds only and lacks both, so it counts as unreadable.
public struct OptimizationRecord: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, Hashable {
        /// The tool was started (or was about to be) and its result is not established.
        case applying
        case restoring
        /// `target` was verified on the simulator.
        case optimized
        /// The operation ended with a state that is neither the previous nor the wanted one.
        case partial
        /// The original state was read back. The record is kept until the service confirmed the end of the hold, so
        /// that a hold never lacks its evidence.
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

        init(_ o: OptimizationObservation) {
            disabled = o.disabled.sorted()
            disabledAlwaysEnabled = o.disabledAlwaysEnabled.sorted()
            disabledOther = o.disabledOther.sorted()
            explicitlyEnabled = o.explicitlyEnabled.sorted()
        }

        /// Every service Loadvian's operations can affect is on or off as it was.
        func matches(_ o: OptimizationObservation) -> Bool {
            o.disabled == Set(disabled) && o.disabledAlwaysEnabled == Set(disabledAlwaysEnabled)
        }
    }

    public static let currentVersion = 2

    public var version = OptimizationRecord.currentVersion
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

    /// The state the observed overrides prove. Used after an operation and by recovery alike.
    func settled(by o: OptimizationObservation) -> State {
        if original.matches(o) { return .resolved }
        return state != .restoring && state != .resolved && o.disabledAlwaysEnabled.isEmpty && o.disabled == Set(target) ? .optimized : .partial
    }
}

public enum JournalEntry: Sendable, Hashable {
    case none
    case record(OptimizationRecord)

    /// The record of a change that is still in effect (or unfinished); nil also for a resolved one.
    var active: OptimizationRecord? {
        if case .record(let r) = self, r.state != .resolved { r } else { nil }
    }

    /// A file exists but cannot be read or belongs to a newer version: the previous state is unknown.
    case unreadable
}

public protocol OptimizationJournaling: Sendable {
    func load(_ udid: String) -> JournalEntry
    func save(_ record: OptimizationRecord) -> Bool
    func remove(_ udid: String) -> Bool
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

    public func save(_ record: OptimizationRecord) -> Bool {
        guard let url = url(record.udid), let data = try? SRMJSON.encoder(pretty: false).encode(record) else { return false }
        do { try PrivateFile.write(data, to: url, durable: true) } catch { return false }
        // What a later process would find is what counts.
        guard let written = PrivateFile.read(url, maxBytes: Self.maxBytes) else { return false }
        return written == data
    }

    public func remove(_ udid: String) -> Bool {
        guard let url = url(udid) else { return false }
        return PrivateFile.remove(url)
    }

    public func recorded() -> [String]? {
        var st = stat()
        if lstat(directory.path, &st) != 0 { return errno == ENOENT ? [] : nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        return names.filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }
}
