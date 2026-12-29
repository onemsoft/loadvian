import Foundation
import IPCKit
import SRMCore
import StorageKit

// M21-F: removes the build output of one project after an approval of exactly this folder with exactly these contents.
// Only for the kinds that `CleanupReleaseGate.developerArtifacts` names.

/// What is on the disk before a removal changes anything, so that an interruption can be settled.
public struct ArtifactRecord: Sendable, Codable, Hashable {
    public enum Phase: String, Sendable, Codable {
        case prepared, committed, finished
        /// Settled, no hold any more, and something is left in Loadvian's folder. The user may approve its removal.
        case left
    }
    public var version = 1
    public var id: String
    public var identity: ArtifactIdentity
    public var phase: Phase
    /// The hold of a removal of what was left.
    public var finishing: String?
    /// For the history only: every attempt and how it ended, the current one last. Nil in records of 1.6.0 rc.1.
    public var runs: [OperationRun]?

    /// Changes the current attempt.
    mutating func note(_ change: (inout OperationRun) -> Void) {
        guard let last = runs?.indices.last else { return }
        change(&runs![last])
    }
}

/// What an interrupted removal left, as it is now.
public struct ArtifactLeftover: Sendable, Hashable, Identifiable {
    public var id: String
    public var target: ArtifactTarget
    /// Nil when it cannot be continued safely; the user looks at the folder.
    public var now: CleanupIdentity?
    public var location: String

    #if DEBUG
    public static func sample(_ t: ArtifactTarget) -> ArtifactLeftover { ArtifactLeftover(id: "sample", target: t, now: nil, location: t.container + "/.loadvian-cleanup") }
    #endif

    var digest: String? {
        guard case .buildLeftover(let path, let build, let root, let content)? = now else { return nil }
        return "left:\(id):\(path):\(build.device):\(build.inode):\(root.device):\(root.inode):\(content.digest):\(content.kept ?? 0)"
    }
}

/// Which folders may be removed at all.
public struct ArtifactGate: Sendable, Hashable {
    public var released: Set<String>
    /// Trials of a development build with an isolated service: exactly this project (V-4010).
    public var trialProject: String?
    /// The same for synthetic projects inside a marked test home.
    public var testHome: String?

    public init(released: Set<String> = CleanupReleaseGate.developerArtifacts, trialProject: String? = nil, testHome: String? = nil) {
        (self.released, self.trialProject, self.testHome) = (released, trialProject, testHome)
    }

    /// The release gate never opens anything for a test home, and a test home nothing outside it.
    public static func current(testHome: CleanupTestHome?, trialProject: String? = nil) -> ArtifactGate {
        guard let testHome else { return ArtifactGate() }
        guard CleanupFeatureGate.developmentBuild else { return ArtifactGate(released: []) }
        return ArtifactGate(released: [], trialProject: trialProject, testHome: testHome.path)
    }

    /// Deep Developer Cleanup and old Swift output: only by their own gate, or in a trial of a development build.
    public var isTrial: Bool { testHome != nil && CleanupFeatureGate.developmentBuild }
    public var allowsDeep: Bool { CleanupReleaseGate.deepCleanup || isTrial }
    public var allowsStaleSwift: Bool { CleanupReleaseGate.staleSwiftOutput || isTrial }

    public func permits(_ t: ArtifactTarget) -> Bool {
        t.provider.hasEngine && (released.contains(t.provider.rawValue) || t.project == trialProject || testHome.map { t.project.hasPrefix($0 + "/") } == true)
    }
}

public struct ArtifactJournal: Sendable {
    let folder: URL

    public init(folder: URL) { self.folder = folder }
    public init(home: String) { folder = URL(fileURLWithPath: home + "/Library/Application Support/Loadvian/artifact-operations", isDirectory: true) }

    private func url(_ id: String, _ suffix: String) -> URL? {
        id.isEmpty || id.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) ? nil : folder.appendingPathComponent(id + suffix)
    }

    func save(_ r: ArtifactRecord) -> Bool {
        guard let u = url(r.id, ".json"), let d = try? JSONEncoder().encode(r) else { return false }
        return (try? PrivateFile.write(d, to: u, durable: true)) != nil
    }

    func saveManifest(_ id: String, _ data: Data) -> Bool {
        guard let u = url(id, ".list") else { return false }
        return (try? PrivateFile.write(data, to: u, durable: true)) != nil
    }

    public func load(_ id: String) -> ArtifactRecord? {
        guard let u = url(id, ".json"), let d = PrivateFile.read(u, maxBytes: 1_048_576), let r = try? JSONDecoder().decode(ArtifactRecord.self, from: d), r.version == 1, r.id == id else { return nil }
        return r
    }

    func manifest(_ r: ArtifactRecord) -> BuildManifest? {
        url(r.id, ".list").flatMap { PrivateFile.read($0, maxBytes: BuildManifest.maxBytes) }.flatMap { BuildManifest($0, digest: r.identity.content.digest) }
    }

    /// When the file of a record was last written.
    func writtenAt(_ id: String) -> Date? {
        url(id, ".json").flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
    }

    /// The record that holds this attempt.
    func record(of run: String) -> ArtifactRecord? {
        if let r = load(run) { return r }
        return RecordFolder.ids(RecordFolder.names(folder) ?? [], list: nil).records.lazy.compactMap(load).first { $0.runs?.contains { $0.id == run } == true }
    }

    /// Settled operations that left something.
    public var leftIDs: [String] { open().filter { $0.phase == .left }.map(\.id) }

    /// Records that are not finished.
    func open() -> [ArtifactRecord] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
            .compactMap { load(String($0.dropLast(5))) }.filter { $0.phase != .finished }
    }
}

public protocol ArtifactCoordination: Sendable {
    func reserve(_ target: ArtifactTarget, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func begin(_ reservation: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck
}

extension DaemonCleanupCoordination: ArtifactCoordination {
    public func reserve(_ target: ArtifactTarget, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal> {
        await reserve(raw: .deleteDeveloperArtifact, target: target.holdTarget, planID: planID)
    }
}

public enum ArtifactOutcome: Sendable, Hashable {
    case removed(CleanupRemovalStats, freeBefore: UInt64?, freeAfter: UInt64?)
    /// Nothing was changed, or everything is back where it was.
    case refused(String)
    /// Something is left in Loadvian's folder next to where it was.
    case partial(String, location: String)
    case uncertain(String)
}

public struct ArtifactCleanup: Sendable {
    let guardian: ArtifactGuard
    let coordination: any ArtifactCoordination
    let journal: ArtifactJournal
    let gate: ArtifactGate
    /// Memory pressure is normal. A complete reading of a folder is not started otherwise.
    let calm: @Sendable () -> Bool
    let freeBytes: @Sendable (String) -> UInt64?
    let now: @Sendable () -> Date

    public init(guardian: ArtifactGuard, coordination: any ArtifactCoordination, journal: ArtifactJournal, gate: ArtifactGate = ArtifactGate(), calm: @escaping @Sendable () -> Bool,
                freeBytes: @escaping @Sendable (String) -> UInt64? = { VolumeSpace.read($0)?.availableBytes }, now: @escaping @Sendable () -> Date = { Date() }) {
        (self.guardian, self.coordination, self.journal, self.gate, self.calm, self.freeBytes, self.now) = (guardian, coordination, journal, gate, calm, freeBytes, now)
    }

    public func run(_ approved: ArtifactIdentity, approval: SingleUseApprovals.Approval, in approvals: SingleUseApprovals) async -> ArtifactOutcome {
        let valid = approvals.consume(approval, digest: approved.digest)
        let t = approved.target
        guard gate.permits(t) else { return .refused("not_released") }
        guard valid else { return .refused("approval_invalid") }
        guard calm() else { return .refused("memory_pressure") }
        let hold: CleanupReservation
        switch await coordination.reserve(t, planID: "art-" + String(approved.digest.prefix(32))) {
        case .success(let r): hold = r
        case .failure(let r): return .refused(r.code?.rawValue ?? "service_unavailable")
        }
        var record = ArtifactRecord(id: hold.id, identity: approved, phase: .prepared, runs: [OperationRun(id: hold.id, startedAt: now())])
        guard journal.save(record) else {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: "journal_failed")
            return .refused("journal_failed")
        }
        let ids = CleanupIdentityRecord(rootDevice: approved.container.device, rootInode: approved.container.inode, targetDevice: approved.folder.device, targetInode: approved.folder.inode)
        if case .failure(let r) = await coordination.begin(hold, identity: ids) {
            let code = r.code?.rawValue ?? "service_unavailable"
            record.phase = .finished
            record.note { ($0.outcome, $0.code, $0.finishedAt) = (.refused, code, now()) }
            _ = journal.save(record)
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: "begin_refused")
            return .refused(code)
        }
        let before = freeBytes(t.container)
        let result = ArtifactRemover(guardian).remove(approved, token: hold.id, saveManifest: { journal.saveManifest(hold.id, $0) }, commit: {
            let was = record.phase
            record.phase = .committed
            guard journal.save(record) else {
                // Not on the disk, so nothing that is written later may say it.
                record.phase = was
                return false
            }
            return true
        }, isCancelled: { Task.isCancelled })
        return await end(result, &record, hold: hold.id, before: before)
    }

    /// Writes down how it ended, then tells the service. What is left lies in Loadvian's own folder, in the way of nothing, so the
    /// hold ends; only an unknown end keeps it.
    private func end(_ result: BuildRemovalResult, _ record: inout ArtifactRecord, hold: String, before: UInt64?) async -> ArtifactOutcome {
        let (outcome, _, code, stats) = CleanupExecutor.map(result)
        // The free space is compared only when something was deleted.
        let after = stats == nil ? nil : freeBytes(record.identity.target.container)
        record.note {
            ($0.outcome, $0.code, $0.removal, $0.finishedAt) = (outcome, code, stats, now())
            if stats != nil { ($0.freeBefore, $0.freeAfter) = (before, after) }
        }
        func close(_ phase: ArtifactRecord.Phase, _ outcome: CleanupFinishOutcome, _ reason: String?, _ r: ArtifactOutcome) async -> ArtifactOutcome {
            (record.phase, record.finishing) = (phase, nil)
            guard journal.save(record) else {
                _ = await coordination.finish(hold, outcome: .uncertain, reason: "journal_failed")
                return .uncertain("journal_failed")
            }
            _ = await coordination.finish(hold, outcome: outcome, reason: reason)
            return r
        }
        let continues = record.finishing != nil
        switch result {
        case .removed(let s): return await close(.finished, .completed, nil, .removed(s, freeBefore: before, freeAfter: after))
        case .refused(let c), .restored(let c): return await close(continues ? .left : .finished, .notStarted, c, .refused(c))
        case .preserved(let c, let l): return await close(.left, .notStarted, c, .partial(c, location: l))
        case .partial(_, let c, let l): return await close(.left, .completed, c, .partial(c, location: l))
        case .uncertain(let c):
            // The phase stays, so recovery finds the operation as open as before.
            _ = journal.save(record)
            _ = await coordination.finish(hold, outcome: .uncertain, reason: c)
            return .uncertain(c)
        }
    }

    // MARK: - After an interruption

    /// Everything earlier removals left, read now.
    public func leftovers() -> [ArtifactLeftover] { Self.leftovers(journal, guardian) }

    /// The same for showing it only.
    public static func leftovers(home: String) -> [ArtifactLeftover] { leftovers(ArtifactJournal(home: home), ArtifactGuard(busy: { _ in nil })) }

    private static func leftovers(_ journal: ArtifactJournal, _ guardian: ArtifactGuard) -> [ArtifactLeftover] {
        journal.open().filter { $0.phase == .left }.map { r in
            let now = journal.manifest(r).flatMap { try? ArtifactRemover(guardian).leftover(r.identity, token: r.id, manifest: $0).get() }
            return ArtifactLeftover(id: r.id, target: r.identity.target, now: now, location: ArtifactRemover.staging(of: r.identity.target))
        }
    }

    /// Deletes what is left of one removal, after an approval of its own.
    public func finish(_ reviewed: ArtifactLeftover, approval: SingleUseApprovals.Approval, in approvals: SingleUseApprovals) async -> ArtifactOutcome {
        let valid = approvals.consume(approval, digest: reviewed.digest ?? "")
        guard gate.permits(reviewed.target) else { return .refused("not_released") }
        guard valid, let left = reviewed.now else { return .refused("approval_invalid") }
        guard calm() else { return .refused("memory_pressure") }
        guard var record = journal.load(reviewed.id), record.phase == .left, record.identity.target == reviewed.target, let list = journal.manifest(record) else { return .refused("record_missing") }
        let t = record.identity.target
        let hold: CleanupReservation
        switch await coordination.reserve(t, planID: "art-finish-" + record.id) {
        case .success(let r): hold = r
        case .failure(let r): return .refused(r.code?.rawValue ?? "service_unavailable")
        }
        record.finishing = hold.id
        record.runs = (record.runs ?? []) + [OperationRun(id: hold.id, startedAt: now())]
        guard journal.save(record) else {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: "journal_failed")
            return .refused("journal_failed")
        }
        let (c, f) = (record.identity.container, record.identity.folder)
        if case .failure(let r) = await coordination.begin(hold, identity: CleanupIdentityRecord(rootDevice: c.device, rootInode: c.inode, targetDevice: f.device, targetInode: f.inode)) {
            return await end(.refused(r.code?.rawValue ?? "service_unavailable"), &record, hold: hold.id, before: nil)
        }
        let before = freeBytes(t.container)
        let result = ArtifactRemover(guardian).finish(record.identity, token: record.id, manifest: list, reviewed: left, commit: {
            let was = record.phase
            record.phase = .committed
            guard journal.save(record) else {
                // Not on the disk, so nothing that is written later may say it.
                record.phase = was
                return false
            }
            return true
        }, isCancelled: { Task.isCancelled })
        return await end(result, &record, hold: hold.id, before: before)
    }

    /// Records that are not settled. Read before the list of holds: a record of a running operation is then always held.
    func unsettled() -> [ArtifactRecord] { journal.open().filter { $0.phase != .left || $0.finishing != nil } }

    /// Establishes how an interrupted removal ended, from its own record. A complete folder goes back; nothing is deleted.
    /// Called by `CleanupReconciler` only, which then tells the service.
    func settle(_ op: CleanupReservation) -> CleanupSettlement {
        guard let r = journal.load(op.id) ?? journal.open().first(where: { $0.finishing == op.id }), r.identity.target.holdTarget == op.target else { return .open("identity_missing") }
        return settle(r)
    }

    func settle(_ old: ArtifactRecord) -> CleanupSettlement {
        // Read again: the owner may have finished it meanwhile.
        guard var r = journal.load(old.id) else { return .open("identity_missing") }
        // A continuation that had not started to delete changed nothing.
        let untouched = r.finishing != nil && r.phase == .left
        func close(_ phase: ArtifactRecord.Phase, _ resolution: CleanupResolution, _ outcome: CleanupOutcome, kept: String? = nil) -> CleanupSettlement {
            (r.phase, r.finishing) = (phase, nil)
            r.note { $0.settle(outcome, at: now()) }
            return journal.save(r) ? .settled(resolution, kept: kept) : .open("journal_failed")
        }
        switch ArtifactRemover(guardian).reconcile(r.identity, token: r.id, committed: r.phase != .prepared) {
        case .completed: return close(.finished, .completed, .deleted)
        case .notApplied, .restored: return close(.finished, .notApplied, .refused)
        case .partial(let l): return close(.left, .completed, untouched ? .refused : .partiallyDeleted, kept: l)
        case .preserved(let l): return close(.left, .preserved, untouched ? .refused : .preserved, kept: l)
        case .unknown(let c): return .open(c)
        }
    }
}

/// How `CleanupReconciler` settles the operations of M21 in the same pass as every other one.
public enum CleanupSettlement: Sendable, Hashable {
    case settled(CleanupResolution, kept: String?)
    /// Stable code: the operation stays open and the user sees why.
    case open(String)
}

public struct CleanupSettlers: Sendable {
    var maintenance: SimulatorMaintenance?
    var artifacts: ArtifactCleanup?

    public init(maintenance: SimulatorMaintenance? = nil, artifacts: ArtifactCleanup? = nil) { (self.maintenance, self.artifacts) = (maintenance, artifacts) }

    func settle(_ op: CleanupReservation) async -> CleanupSettlement {
        if op.operation == .deleteDeveloperArtifact { return artifacts?.settle(op) ?? .open("artifact_operation_open") }
        return await maintenance?.settle(op) ?? .open("simulator_operation_unknown")
    }

    func settle(_ op: CleanupReservation, into resolution: inout CleanupResolution?, _ preserved: inout [String]) async -> CleanupSettlement {
        let s = await settle(op)
        if case .settled(let r, let kept) = s {
            resolution = r
            if let kept { preserved.append(kept) }
        }
        return s
    }

    /// Reads and settles only: no gate is needed, and none is opened.
    public static func live(coordination: DaemonCleanupCoordination, storage: StorageEnvironment, home: String, runner: any CommandRunner = ProcessCommandRunner()) -> CleanupSettlers {
        CleanupSettlers(maintenance: SimulatorMaintenance(system: LiveMaintenanceSystem(runner: runner, storage: storage), coordination: coordination, gate: .closed, journal: MaintenanceJournal(home: home)),
                        artifacts: ArtifactCleanup(guardian: ArtifactGuard(busy: { _ in nil }), coordination: coordination, journal: ArtifactJournal(home: home), gate: ArtifactGate(released: []), calm: { false }))
    }
}
