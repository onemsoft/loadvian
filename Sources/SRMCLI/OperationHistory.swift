import Darwin
import Foundation
import IPCKit
import ProviderKit
import SRMCore
import SimulatorKit
import StorageKit

// v1.6.0 rc.2 (D-441): one history over the three kinds of records that Loadvian's operations leave. Records are evidence for the
// user, never authority: what is held is decided by the service's ledger, and what may be deleted by a new approval.

/// How one attempt went, written into the record of its operation. Everything that is not known stays nil.
public struct OperationRun: Sendable, Codable, Hashable {
    /// The hold of the service.
    public var id: String
    public var startedAt: Date
    public var finishedAt: Date?
    /// The operation itself wrote no end; recovery established the outcome at this time.
    public var settledAt: Date?
    /// Nil: no result was written. The operation still runs, or it was interrupted.
    public var outcome: CleanupOutcome?
    public var code: String?
    /// Counted while deleting.
    public var removal: CleanupRemovalStats?
    /// Free space of the whole volume. Other programs change it too.
    public var freeBefore: UInt64?
    public var freeAfter: UInt64?

    public init(id: String, startedAt: Date) { (self.id, self.startedAt) = (id, startedAt) }

    /// Recovery replaces only what was open.
    mutating func settle(_ o: CleanupOutcome, at: Date) {
        guard outcome == nil || outcome == .uncertain else { return }
        (outcome, code, settledAt) = (o, "interrupted", at)
    }
}

/// Names in a folder of records.
enum RecordFolder {
    /// Nil when the folder is there and cannot be read. A folder that does not exist holds nothing.
    static func names(_ folder: URL) -> [String]? {
        if let n = try? FileManager.default.contentsOfDirectory(atPath: folder.path) { return n }
        var st = stat()
        return lstat(folder.path, &st) != 0 && errno == ENOENT ? [] : nil
    }

    /// Records by name, and how many lists of approved files have lost theirs.
    static func ids(_ names: [String], list: String?) -> (records: [String], orphans: Int) {
        func stems(_ suffix: String) -> [String] { names.filter { $0.hasSuffix(suffix) && !$0.hasPrefix(".") }.map { String($0.dropLast(suffix.count)) } }
        let records = stems(".json")
        return (records.sorted(), list.map { Set(stems($0)).subtracting(records).count } ?? 0)
    }
}

/// The durable record of one reset or one runtime removal. Written before the command; the hold of the service ends only after
/// the result is written.
public struct MaintenanceRecord: Sendable, Codable, Hashable {
    public var version = 1
    public var id: String
    public var operation: CleanupReservationOperation
    /// UDID or image identifier.
    public var target: String
    /// Name of the simulator, or the runtime with its build.
    public var name: String
    /// What Xcode reported before. Never a gain.
    public var reportedBytes: UInt64?
    public var run: OperationRun

    init(_ plan: MaintenancePlan, hold: String, at: Date) {
        (id, operation, target, reportedBytes) = (hold, plan.operation.hold, plan.operation.target, plan.reportedBytes)
        name = plan.device?.name ?? plan.runtime.map { "\($0.runtimeIdentifier.split(separator: ".").last ?? "?") (\($0.build))" } ?? plan.operation.target
        run = OperationRun(id: hold, startedAt: at)
    }
}

public struct MaintenanceJournal: Sendable {
    let folder: URL

    public init(folder: URL) { self.folder = folder }
    public init(home: String) { folder = URL(fileURLWithPath: home + "/Library/Application Support/Loadvian/maintenance-operations", isDirectory: true) }

    private func url(_ id: String) -> URL? {
        id.isEmpty || id.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) ? nil : folder.appendingPathComponent(id + ".json")
    }

    func save(_ r: MaintenanceRecord) -> Bool {
        guard let u = url(r.id), let d = try? JSONEncoder().encode(r) else { return false }
        return (try? PrivateFile.write(d, to: u, durable: true)) != nil
    }

    public func load(_ id: String) -> MaintenanceRecord? {
        guard let u = url(id), let d = PrivateFile.read(u, maxBytes: 65_536), let r = try? JSONDecoder().decode(MaintenanceRecord.self, from: d), r.version == 1, r.id == id else { return nil }
        return r
    }

    /// Writes what recovery found out. True when there is no readable record: an operation of an earlier version left none, and
    /// that must not keep it from being settled.
    func settle(_ id: String, _ outcome: CleanupOutcome, at: Date) -> Bool {
        guard var r = load(id) else { return true }
        r.run.settle(outcome, at: at)
        return save(r)
    }
}

/// Everything Loadvian recorded about its own operations, newest first. The app and `loadvian cleanup history` both read this.
public struct OperationHistory: Sendable, Hashable {
    public struct Entry: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        /// Stable name of the operation, as in the service's ledger.
        public var kind: String
        public var target: String
        public var label: String
        /// An outcome of `CleanupItemResult.verdict`, or `reset`, `removed`, `no_result` or `result_not_recorded`.
        public var result: String
        public var code: String?
        public var startedAt: Date?
        public var finishedAt: Date?
        /// The outcome was established later, by recovery.
        public var settledAt: Date?
        /// Records of 1.6.0 rc.1 hold no time. This is when their file was last written.
        public var recordWrittenAt: Date?
        /// Size on disk of what was approved: an estimate.
        public var approvedBytes: UInt64?
        /// Size reported by Xcode before the operation: never a gain.
        public var reportedBytes: UInt64?
        /// What was really deleted, counted while deleting.
        public var removal: CleanupRemovalStats?
        /// Observed for the whole volume.
        public var observedFreeDelta: Int64?
        public var hasLeftover = false
        public var failures: [CleanupPreflightFailure] = []
        /// False when the result could not be saved.
        public var recordSaved: Bool?

        /// For sorting and display.
        public var date: Date? { startedAt ?? recordWrittenAt }
        public var level: Level {
            switch result {
            case "deleted", "moved_to_trash", "reset", "removed", "shut_down": .good
            case "refused", "cancelled": .neutral
            case "failed", "nothing_removed": .bad
            default: .open
            }
        }
        public enum Level: Sendable { case good, neutral, bad, open }
    }

    public var entries: [Entry]
    /// Records that could not be read, and lists of approved files without their record.
    public var unreadable: Int
    /// Folders of records that could not be read at all.
    public var unreadableFolders: Int

    public var isComplete: Bool { unreadable == 0 && unreadableFolders == 0 }

    public static func read(cleanup: any CleanupJournal, artifacts: ArtifactJournal?, maintenance: MaintenanceJournal?) -> OperationHistory {
        let all = cleanup.all()
        var h = OperationHistory(entries: all.records.map(Entry.init), unreadable: all.unreadable, unreadableFolders: 0)
        func names(_ folder: URL?) -> [String] {
            guard let folder else { return [] }
            guard let n = RecordFolder.names(folder) else {
                h.unreadableFolders += 1
                return []
            }
            return n
        }
        h.unreadable += RecordFolder.ids(names((cleanup as? FileCleanupJournal)?.directory), list: ".manifest").orphans
        let a = RecordFolder.ids(names(artifacts?.folder), list: ".list")
        h.unreadable += a.orphans
        for id in a.records {
            guard let r = artifacts?.load(id) else {
                h.unreadable += 1
                continue
            }
            h.entries += Entry.of(r, writtenAt: artifacts?.writtenAt(id))
        }
        for id in RecordFolder.ids(names(maintenance?.folder), list: nil).records {
            guard let r = maintenance?.load(id) else {
                h.unreadable += 1
                continue
            }
            h.entries.append(Entry(r))
        }
        h.entries.sort { ($0.date ?? .distantPast, $0.id) > ($1.date ?? .distantPast, $1.id) }
        return h
    }
}

extension OperationHistory.Entry {
    public init(_ r: CleanupJournalRecord) {
        if let result = r.result { self.init(result) } else {
            self.init(id: r.id, kind: r.operation.rawValue, target: r.directory, label: r.label, result: "no_result", startedAt: r.startedAt)
        }
        (id, target, startedAt, hasLeftover) = (r.id, r.directory, r.startedAt, r.hasLeftover)
        approvedBytes = r.identity.content?.allocatedBytes
    }

    /// Also for a result that has just come and may not be recorded.
    public init(_ r: CleanupItemResult) {
        let settled = r.errorCode == "interrupted"
        self.init(id: r.id, kind: r.operation.rawValue, target: r.target.projectDirectory ?? r.label, label: r.label, result: r.verdict, code: r.errorCode, startedAt: r.startedAt,
                  finishedAt: settled ? nil : r.finishedAt, settledAt: settled ? r.finishedAt : nil, approvedBytes: r.estimatedBytes, removal: r.removal,
                  observedFreeDelta: r.observedFreeDelta, failures: r.failures, recordSaved: r.recordSaved)
    }

    public init(_ r: MaintenanceRecord) {
        self.init(id: r.id, kind: r.operation.rawValue, target: r.target, label: r.name, result: "", reportedBytes: r.reportedBytes)
        apply(r.run)
        if r.run.outcome == .deleted { result = r.operation == .resetSimulator ? "reset" : r.operation == .shutDownSimulator ? "shut_down" : "removed" }
    }

    /// One entry per attempt: deleting what an earlier removal left has its own approval and its own result.
    static func of(_ r: ArtifactRecord, writtenAt: Date?) -> [Self] {
        let t = r.identity.target
        func entry(_ id: String) -> Self {
            Self(id: id, kind: CleanupReservationOperation.deleteDeveloperArtifact.rawValue, target: t.path, label: t.path, result: "", approvedBytes: r.identity.content.allocatedBytes)
        }
        var out = (r.runs ?? []).map { run in
            var e = entry(run.id)
            e.apply(run)
            if run.id != r.id { e.approvedBytes = nil }
            return e
        }
        // Written by rc.1: whether it was deleted or put back, when, and how much it was is not in the record.
        if r.runs?.contains(where: { $0.id == r.id }) != true {
            var e = entry(r.id)
            e.result = r.phase == .finished || r.phase == .left ? "result_not_recorded" : "no_result"
            // Any later attempt has written the file again.
            e.recordWrittenAt = r.runs == nil ? writtenAt : nil
            out.append(e)
        }
        if let i = out.firstIndex(where: { $0.id == r.id }) { out[i].hasLeftover = r.phase == .left }
        return out
    }

    private mutating func apply(_ run: OperationRun) {
        (result, code) = (run.outcome?.rawValue ?? "no_result", run.code)
        (startedAt, finishedAt, settledAt, removal) = (run.startedAt, run.finishedAt, run.settledAt, run.removal)
        observedFreeDelta = run.freeBefore.flatMap { b in run.freeAfter.map { Int64(clamping: $0) - Int64(clamping: b) } }
    }
}

// MARK: - Comparing a record with the Mac (reads only)

/// `loadvian cleanup verify` for build output inside a project, a reset and a runtime removal.
struct OperationVerification: Codable, Hashable {
    /// `absent`, `rebuilt`, `original` or `unknown` for a folder; `listed`, `not_listed` or `unknown` for a simulator or runtime.
    var state: String
    var leftover: Bool?
    /// Nil when it cannot be decided.
    var consistent: Bool?

    static func check(_ r: ArtifactRecord, _ e: OperationHistory.Entry) -> OperationVerification {
        func identity(_ path: String) -> (id: FileIdentity?, known: Bool) {
            var st = stat()
            if lstat(path, &st) == 0 { return (FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino)), true) }
            return (nil, errno == ENOENT)
        }
        let now = identity(r.identity.target.path), staging = ArtifactRemover.staging(of: r.identity.target) + "/" + r.id
        let rest = [identity(staging), identity(staging + BuildProductsRemover.removingSuffix)]
        let state = !now.known ? "unknown" : now.id == nil ? "absent" : now.id == r.identity.folder ? "original" : "rebuilt"
        let leftover: Bool? = rest.contains { $0.id != nil } ? true : rest.allSatisfy(\.known) ? false : nil
        // A later attempt works on the same rest, so only the last one can be compared with it.
        let last = r.runs?.last?.id == e.id
        let consistent: Bool? = switch CleanupOutcome(rawValue: e.result) {
        case .deleted: state == "unknown" || leftover == nil ? nil : state != "original" && leftover == false
        case .partiallyDeleted: state == "unknown" || leftover == nil ? nil : state != "original" && (leftover == true || !last)
        case .preserved: last ? leftover : nil
        case .refused, .failed, .cancelled: e.id == r.id && last ? leftover.map { !$0 } : nil
        default: nil
        }
        return OperationVerification(state: state, leftover: leftover, consistent: consistent)
    }

    static func check(_ r: MaintenanceRecord, _ system: (any MaintenanceSystem)?) async -> OperationVerification {
        guard let system, let i = await system.inventory(), !i.isPartial else { return OperationVerification(state: "unknown") }
        guard r.operation == .deleteSimulatorRuntime else {
            // Nobody can tell from outside whether a simulator was erased.
            return OperationVerification(state: i.devices.contains { $0.udid == r.target } ? "listed" : "not_listed")
        }
        guard let images = await system.images() else { return OperationVerification(state: "unknown") }
        let listed = images.contains { $0.imageID.caseInsensitiveCompare(r.target) == .orderedSame }
        return OperationVerification(state: listed ? "listed" : "not_listed", consistent: r.run.outcome == .deleted ? !listed : listed && r.run.outcome != nil && r.run.outcome != .uncertain ? true : nil)
    }
}
