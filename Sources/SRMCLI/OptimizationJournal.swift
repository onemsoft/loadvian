import Foundation
import IPCKit
import ProviderKit
import SRMCore
import StorageKit

/// What Loadvian changed on one simulator and what it looked like before (M9, D-217). Written before the tool
/// starts, so the previous state survives a crash at any point.
public struct OptimizationRecord: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, Hashable {
        /// The tool was started (or was about to be) and its result is not established.
        case applying
        case restoring
        /// `target` was verified on the simulator.
        case optimized
        /// The operation ended with a state that is neither the previous nor the wanted one.
        case partial
    }

    public static let currentVersion = 1

    public var version = OptimizationRecord.currentVersion
    public var udid: String
    public var name: String
    public var runtime: String
    public var state: State
    public var profile: OptimizationProfile
    /// Categories the user kept in addition to the profile.
    public var keptCategories: [String]
    /// Services that were already disabled before Loadvian's first change: what "restore" goes back to.
    public var baseline: [String]
    /// Services that should be disabled now.
    public var target: [String]
    public var providerVersion: String
    public var updatedAt: Date
    public var before: SimulatorFootprint?
    public var after: SimulatorFootprint?
}

public enum JournalEntry: Sendable, Hashable {
    case none
    case record(OptimizationRecord)
    /// A file exists but cannot be read or belongs to a newer version: the previous state is unknown.
    case unreadable
}

public protocol OptimizationJournaling: Sendable {
    func load(_ udid: String) -> JournalEntry
    func save(_ record: OptimizationRecord) -> Bool
    func remove(_ udid: String) -> Bool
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
        do { try PrivateFile.write(data, to: url) } catch { return false }
        return true
    }

    public func remove(_ udid: String) -> Bool {
        guard let url = url(udid) else { return false }
        return unlink(url.path) == 0 || errno == ENOENT
    }
}
