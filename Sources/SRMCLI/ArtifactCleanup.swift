import Foundation
import IPCKit
import SRMCore
import StorageKit

// M21-F: removes the build output of one project after an approval of exactly this folder with exactly these contents.
// Closed for every kind (`CleanupReleaseGate.developerArtifacts`).

/// What is on the disk before a removal changes anything, so that an interruption can be settled.
public struct ArtifactRecord: Sendable, Codable, Hashable {
    public enum Phase: String, Sendable, Codable { case prepared, committed, finished }
    public var version = 1
    public var id: String
    public var identity: ArtifactIdentity
    public var phase: Phase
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
}

public protocol ArtifactCoordination: Sendable {
    func reserve(_ target: ArtifactTarget, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func begin(_ reservation: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck
    func reconcile(_ reservationID: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal>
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
    /// The kinds that may be removed at all.
    let released: Set<String>
    let freeBytes: @Sendable (String) -> UInt64?

    public init(guardian: ArtifactGuard, coordination: any ArtifactCoordination, journal: ArtifactJournal, released: Set<String> = CleanupReleaseGate.developerArtifacts,
                freeBytes: @escaping @Sendable (String) -> UInt64? = { VolumeSpace.read($0)?.availableBytes }) {
        (self.guardian, self.coordination, self.journal, self.released, self.freeBytes) = (guardian, coordination, journal, released, freeBytes)
    }

    public func run(_ approved: ArtifactIdentity, approval: SingleUseApprovals.Approval, in approvals: SingleUseApprovals) async -> ArtifactOutcome {
        let valid = approvals.consume(approval, digest: approved.digest)
        let t = approved.target
        guard released.contains(t.provider.rawValue), t.provider.hasEngine else { return .refused("not_released") }
        guard valid else { return .refused("approval_invalid") }
        let hold: CleanupReservation
        switch await coordination.reserve(t, planID: "art-" + String(approved.digest.prefix(32))) {
        case .success(let r): hold = r
        case .failure(let r): return .refused(r.code?.rawValue ?? "service_unavailable")
        }
        var record = ArtifactRecord(id: hold.id, identity: approved, phase: .prepared)
        guard journal.save(record) else {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: "journal_failed")
            return .refused("journal_failed")
        }
        let ids = CleanupIdentityRecord(rootDevice: approved.container.device, rootInode: approved.container.inode, targetDevice: approved.folder.device, targetInode: approved.folder.inode)
        if case .failure(let r) = await coordination.begin(hold, identity: ids) {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: "begin_refused")
            return .refused(r.code?.rawValue ?? "service_unavailable")
        }
        let before = freeBytes(t.container)
        let result = ArtifactRemover(guardian).remove(approved, token: hold.id, saveManifest: { journal.saveManifest(hold.id, $0) }, commit: {
            record.phase = .committed
            return journal.save(record)
        }, isCancelled: { Task.isCancelled })
        func end(_ outcome: CleanupFinishOutcome, _ reason: String?, _ r: ArtifactOutcome) async -> ArtifactOutcome {
            if outcome != .uncertain {
                record.phase = .finished
                _ = journal.save(record)
            }
            _ = await coordination.finish(hold.id, outcome: outcome, reason: reason)
            return r
        }
        switch result {
        case .removed(let s): return await end(.completed, nil, .removed(s, freeBefore: before, freeAfter: freeBytes(t.container)))
        case .refused(let c), .restored(let c): return await end(.notStarted, c, .refused(c))
        case .preserved(let c, let l): return await end(.uncertain, c, .partial(c, location: l))
        case .partial(_, let c, let l): return await end(.uncertain, c, .partial(c, location: l))
        case .uncertain(let c): return await end(.uncertain, c, .uncertain(c))
        }
    }

    /// Settles an interrupted removal from its own record. Without the record nothing is touched.
    public func recover(_ op: CleanupReservation) async -> Result<BuildReconcileResult, CleanupReservationRefusal> {
        guard op.operation == .deleteDeveloperArtifact, op.state == .uncertain, let r = journal.load(op.id), r.identity.target.holdTarget == op.target else { return .success(.unknown("record_missing")) }
        let found = ArtifactRemover(guardian).reconcile(r.identity, token: op.id, committed: r.phase != .prepared)
        let resolution: CleanupResolution? = switch found {
        case .completed: .completed
        case .notApplied, .restored: .notApplied
        case .preserved, .partial: .preserved
        case .unknown: nil
        }
        if let resolution, case .failure(let e) = await coordination.reconcile(op.id, resolution: resolution) { return .failure(e) }
        return .success(found)
    }
}
