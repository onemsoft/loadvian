import CryptoKit
import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import SRMCore
import SimulatorKit
import StorageKit
import Synchronization

// D-448: shutting down one idle simulator, behind `.simulatorShutdown`.
// M21-E: erasing one simulator and removing one simulator runtime, both with Apple's own commands, each behind its own
// release gate (`CleanupReleaseGate.simulatorReset`, `.runtimeRemoval`). A plan can always be read.
//
// plan -> approval of exactly this plan, once -> hold of the service -> the same plan again -> begin -> command -> read back.

public enum MaintenanceOperation: Sendable, Hashable, Codable {
    case reset(udid: String)
    case removeRuntime(imageID: String)
    case shutDown(udid: String)

    public var hold: CleanupReservationOperation {
        switch self {
        case .reset: .resetSimulator
        case .removeRuntime: .deleteSimulatorRuntime
        case .shutDown: .shutDownSimulator
        }
    }

    public var target: String {
        switch self {
        case .reset(let t), .removeRuntime(let t), .shutDown(let t): t
        }
    }
}

public enum MaintenanceBlocker: String, Sendable, Hashable, Codable, CaseIterable {
    /// The list of simulators or runtimes could not be read completely.
    case stateIncomplete = "state_incomplete"
    case notFound = "not_found"
    case notShutDown = "not_shut_down"
    /// It does not run, or its start cannot be told.
    case notRunning = "not_running"
    /// It used the processor during the last seconds, or that could not be measured.
    case simulatorBusy = "simulator_busy"
    /// The runtime of this simulator is missing: Apple's command needs it.
    case unavailable
    /// A simulator that Loadvian lends to agents is not reset here.
    case managed
    case leased
    case buildRunning = "build_running"
    case activityUnknown = "activity_unknown"
    case serviceUnavailable = "service_unavailable"
    /// A reason of the runtime card speaks against the removal (`RuntimeBlocker`).
    case runtimeInUse = "runtime_in_use"
    /// Apple's own trial run did not name exactly this image.
    case dryRunMismatch = "dry_run_mismatch"
}

/// What the user approves. Its digest covers the identity of the target and everything that was checked, not the sizes.
public struct MaintenancePlan: Sendable, Hashable, Codable {
    public struct Device: Sendable, Hashable, Codable {
        public var udid: String
        public var name: String
        public var runtime: String
        public var deviceType: String?
        /// The start an approval for a shutdown covers. A new start needs a new approval.
        public var start: SimulatorBootSession?
    }

    public var operation: MaintenanceOperation
    public var device: Device?
    public var runtime: RuntimeImageIdentity?
    /// Everything else that must still be there afterwards.
    public var otherDevices: [String]
    public var otherImages: [String]
    public var blockers: [MaintenanceBlocker]
    public var runtimeBlockers: [RuntimeBlocker]
    /// What Xcode says the target uses. An upper bound, never the promised gain.
    public var reportedBytes: UInt64?
    /// Of a running simulator: memory of all its processes, open apps and load. Not part of the approval.
    public var memoryBytes: UInt64?
    public var openApps: Int?
    public var cpuPercent: Double?
    /// Apps, their data, accounts, photos, settings and test data inside the simulator are lost.
    public var losesAppData: Bool

    public var isReady: Bool { blockers.isEmpty && runtimeBlockers.isEmpty }

    public var digest: String {
        var facts = [operation.hold.rawValue, operation.target, device?.name ?? "-", device?.runtime ?? "-", device?.deviceType ?? "-",
                     runtime?.runtimeIdentifier ?? "-", runtime?.build ?? "-"]
        if let s = device?.start { facts.append("s:\(s.processID):\(s.startMicroseconds)") }
        facts += otherDevices.map { "d:" + $0 } + otherImages.map { "i:" + $0 } + blockers.map(\.rawValue) + runtimeBlockers.map(\.rawValue)
        var h = SHA256()
        for f in facts {
            h.update(data: Data("\(f.utf8.count):".utf8))
            h.update(data: Data(f.utf8))
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One approval for one exact thing, named by its digest. Used once and only for a short time (M21).
public final class SingleUseApprovals: Sendable {
    public static let seconds: Double = 120
    public struct Approval: Sendable, Hashable { let id: UUID }
    private let open = Mutex<[UUID: (digest: String, at: UInt64)]>([:])
    private let clock: any SRMClock

    public init(clock: any SRMClock = SystemClock()) { self.clock = clock }

    /// Nil for something that has a reason against it.
    public func grant(_ plan: MaintenancePlan) -> Approval? { plan.isReady ? grant(digest: plan.digest) : nil }
    public func grant(_ review: ArtifactReview) -> Approval? { review.isEligible ? review.identity.map { grant(digest: $0.digest) } : nil }

    public func grant(_ leftover: ArtifactLeftover) -> Approval? { leftover.digest.map { grant(digest: $0) } }

    private func grant(digest: String) -> Approval {
        let a = Approval(id: UUID())
        open.withLock { $0[a.id] = (digest, clock.now().monotonicNanoseconds) }
        return a
    }

    func consume(_ a: Approval, digest: String) -> Bool {
        let now = clock.now().monotonicNanoseconds
        guard let entry = open.withLock({ $0.removeValue(forKey: a.id) }) else { return false }
        return entry.digest == digest && now >= entry.at && Double(now - entry.at) / 1e9 <= Self.seconds
    }
}

public enum MaintenanceCommandResult: Sendable, Hashable {
    /// Ended with 0. The text is bounded output.
    case succeeded(String)
    /// Ended with another code: it may have changed something.
    case failed(String)
    /// Never started.
    case notStarted
    /// Time limit, or killed: it may still have an effect.
    case unknown(String)
}

public protocol MaintenanceSystem: Sendable {
    /// Nil unless every part was read.
    func inventory() async -> SimulatorInventory?
    func images() async -> [RuntimeImage]?
    func activity() -> ActivityObservation
    func now() -> MeasurementTimestamp
    func freeBytes() -> UInt64?
    func erase(_ udid: String) async -> MaintenanceCommandResult
    func removeRuntime(_ imageID: String, dryRun: Bool) async -> MaintenanceCommandResult
    func shutDown(_ udid: String) async -> MaintenanceCommandResult
    /// The running start of a simulator: `.some(nil)` when there is none, nil when that is not known.
    func start(_ udid: String) -> SimulatorBootSession??
    /// Memory and processor time of a running simulator. Nil: not known.
    func reading(_ udid: String, booted: Set<String>) -> SimulatorMemoryReading?
    /// Whether a command that names this simulator or image still runs, such as one whose caller has died. Nil: not known.
    func commandRunning(_ target: String) -> Bool?
    func pause() async
}

/// The holds of the service, as `DaemonCleanupCoordination` offers them.
public protocol MaintenanceCoordination: Sendable {
    func reserve(_ operation: MaintenanceOperation, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func begin(_ reservation: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal>
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck
    func facts(udid: String?) async -> CoordinationFacts
}

public enum MaintenanceOutcome: Sendable, Hashable {
    /// Read back and as expected. The sizes are the free space of the disk before and after; nil when one was not read.
    case done(freeBefore: UInt64?, freeAfter: UInt64?)
    /// Nothing was started.
    case refused(String)
    /// The command failed and the target is unchanged as far as Xcode reports it.
    case notChanged(String)
    /// The result is not established. The hold stays until it is settled.
    case uncertain(String)
}

/// Which operations may run at all.
public struct MaintenanceGate: Sendable, Hashable {
    public var reset: Bool
    public var runtimeRemoval: Bool
    public var shutdown: Bool
    /// Trials of a development build: only simulators with this prefix in their name (disposable ones).
    public var trialPrefix: String?
    /// The one runtime image of a trial (V-4009), by its identifier and its build. Both must be the ones of the plan.
    public var trialRuntime: RuntimeTrial?

    public struct RuntimeTrial: Sendable, Hashable {
        public var imageID: String
        public var build: String

        /// `<image-id>:<build>`. Nil for anything else, and for a build that Loadvian or the projects of this Mac need.
        public init?(_ s: String) {
            let p = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 2, let id = UUID(uuidString: p[0])?.uuidString, p[1].wholeMatch(of: /[0-9]{2}[A-Z][0-9]{1,5}[a-z]?/) != nil,
                  !OptimizationCompatibility.requiredBuilds.contains(p[1]) else { return nil }
            (imageID, build) = (id, p[1])
        }
    }

    /// Every operation is named, so that a gate that is meant to be closed is closed for all of them.
    public init(reset: Bool, runtimeRemoval: Bool, shutdown: Bool, trialPrefix: String? = nil, trialRuntime: RuntimeTrial? = nil) {
        self.shutdown = shutdown
        (self.reset, self.runtimeRemoval, self.trialPrefix, self.trialRuntime) = (reset, runtimeRemoval, trialPrefix, trialRuntime)
    }

    public static let released = MaintenanceGate(reset: CleanupReleaseGate.simulatorReset, runtimeRemoval: CleanupReleaseGate.runtimeRemoval, shutdown: CleanupReleaseGate.simulatorShutdown)
    public static let closed = MaintenanceGate(reset: false, runtimeRemoval: false, shutdown: false)

    public static let trialName = "Loadvian-M21-"

    /// The release gates count only beside the production service: an isolated one does not know the leases of this Mac. With an
    /// isolated service a development build may work on disposable objects, and a release build on nothing.
    public static func current(service: CleanupServiceState?, trialRuntime: RuntimeTrial? = nil) -> MaintenanceGate {
        guard service?.namespace == .test else { return released }
        guard CleanupFeatureGate.developmentBuild else { return closed }
        return MaintenanceGate(reset: false, runtimeRemoval: false, shutdown: false, trialPrefix: trialName, trialRuntime: trialRuntime)
    }

    /// Whether a reset of a simulator with this name can be offered at all.
    public func offersReset(name: String) -> Bool { reset || trialPrefix.map(name.hasPrefix) == true }

    public func offersShutdown(name: String) -> Bool { shutdown || trialPrefix.map(name.hasPrefix) == true }

    public func permits(_ plan: MaintenancePlan) -> Bool {
        switch plan.operation {
        case .shutDown: shutdown || trialPrefix.map { p in plan.device?.name.hasPrefix(p) == true } == true
        case .reset: reset || trialPrefix.map { p in plan.device?.name.hasPrefix(p) == true } == true
        case .removeRuntime(let id):
            runtimeRemoval || trialRuntime.map { t in
                t.imageID == id.uppercased() && t.imageID == plan.runtime?.imageID.uppercased() && t.build == plan.runtime?.build
            } == true
        }
    }
}

public struct SimulatorMaintenance: Sendable {
    public let system: any MaintenanceSystem
    public let coordination: any MaintenanceCoordination
    public let gate: MaintenanceGate
    public let journal: MaintenanceJournal
    let requiredBuilds: Set<String>
    /// The same limit as the advice "seems idle".
    static let idleCPUPercent = 5.0

    public init(system: any MaintenanceSystem, coordination: any MaintenanceCoordination, gate: MaintenanceGate, journal: MaintenanceJournal,
                requiredBuilds: Set<String> = OptimizationCompatibility.requiredBuilds) {
        (self.system, self.coordination, self.gate, self.journal, self.requiredBuilds) = (system, coordination, gate, journal, requiredBuilds)
    }

    // MARK: - Plan (reads only)

    /// - Parameter hold: true while this service's own hold exists; the lists of the service then are not asked again.
    public func plan(_ operation: MaintenanceOperation, underHold: Bool = false) async -> MaintenancePlan {
        var p = MaintenancePlan(operation: operation, otherDevices: [], otherImages: [], blockers: [], runtimeBlockers: [], losesAppData: false)
        let inventory = await system.inventory().flatMap { $0.isPartial ? nil : $0 }
        guard let inventory else {
            p.blockers = [.stateIncomplete]
            return p
        }
        var blockers = Set<MaintenanceBlocker>()
        p.otherDevices = inventory.devices.map(\.udid).filter { $0 != operation.target }.sorted()
        let seen = system.activity()
        if !seen.isFresh(now: system.now()) { blockers.insert(.activityUnknown) }
        switch (seen.xcodebuildRunning, seen.xctestRunning) {
        case (false?, false?): break
        case (nil, _), (_, nil): blockers.insert(.activityUnknown)
        default: blockers.insert(.buildRunning)
        }
        switch operation {
        case .reset(let udid):
            p.losesAppData = true
            let found = inventory.devices.filter { $0.udid == udid }
            guard found.count == 1, let d = found.first else {
                p.blockers = [.notFound]
                return p
            }
            p.device = .init(udid: d.udid, name: d.name, runtime: d.runtimeIdentifier, deviceType: d.deviceTypeIdentifier)
            p.reportedBytes = d.reportedDataSizeBytes.flatMap { UInt64(exactly: $0) }
            if d.state != .shutdown { blockers.insert(.notShutDown) }
            if d.availability != .available { blockers.insert(.unavailable) }
            if !underHold {
                let f = await coordination.facts(udid: udid)
                if f.leased == nil || f.managed == nil { blockers.insert(.serviceUnavailable) }
                if f.leased == true { blockers.insert(.leased) }
                if f.managed == true { blockers.insert(.managed) }
            }
        case .shutDown(let udid):
            let found = inventory.devices.filter { $0.udid == udid }
            guard found.count == 1, let d = found.first else {
                p.blockers = [.notFound]
                return p
            }
            p.device = .init(udid: d.udid, name: d.name, runtime: d.runtimeIdentifier, deviceType: d.deviceTypeIdentifier)
            guard d.state == .booted, let start = system.start(udid) ?? nil else {
                blockers.insert(.notRunning)
                break
            }
            p.device?.start = start
            let booted = Set(inventory.devices.filter { $0.state == .booted }.map(\.udid))
            // An app that is only open looks idle as well: the question says so and names the number of open apps.
            if let a = system.reading(udid, booted: booted) {
                let from = system.now().monotonicNanoseconds
                await system.pause()
                let b = system.reading(udid, booted: booted)
                let seconds = Double(system.now().monotonicNanoseconds &- from) / 1e9
                if let b, b.complete, seconds > 0.5 {
                    p.memoryBytes = b.systemBytes &+ b.appBytes
                    p.openApps = b.appProcessCount
                    p.cpuPercent = b.cpuNanoseconds(since: a).map { Double($0) / 1e7 / seconds }
                }
            }
            if (p.cpuPercent ?? 100) >= Self.idleCPUPercent { blockers.insert(.simulatorBusy) }
            // A build may be about to install or test on any running simulator.
            let f = await coordination.facts(udid: udid)
            if !underHold {
                if f.leased == nil || f.managed == nil || f.runningWorkloads == nil { blockers.insert(.serviceUnavailable) }
                if f.leased == true { blockers.insert(.leased) }
                if f.managed == true { blockers.insert(.managed) }
            }
            if (f.runningWorkloads ?? 0) > 0 { blockers.insert(.buildRunning) }
        case .removeRuntime(let id):
            guard let images = await system.images() else {
                p.blockers = [.stateIncomplete]
                return p
            }
            p.otherImages = images.map(\.imageID).filter { $0 != id }.sorted()
            let all = RuntimeAssessor.assess(inventory: inventory, images: images, requiredBuilds: requiredBuilds)
            guard UUID(uuidString: id) != nil, let a = all.first(where: { $0.image?.imageID == id }), let image = a.image else {
                p.blockers = [.notFound]
                return p
            }
            p.runtime = image
            p.reportedBytes = a.reportedBytes
            p.runtimeBlockers = a.blockers
            if a.use != .unused { blockers.insert(.runtimeInUse) }
            // Xcode itself may be about to use or to replace a runtime.
            if seen.xcodeRunning != false { blockers.insert(seen.xcodeRunning == nil ? .activityUnknown : .buildRunning) }
            if !underHold {
                let f = await coordination.facts(udid: nil)
                if f.runningWorkloads == nil { blockers.insert(.serviceUnavailable) }
                if (f.runningWorkloads ?? 0) > 0 { blockers.insert(.buildRunning) }
            }
            if blockers.isEmpty, a.blockers.isEmpty {
                let trial = await system.removeRuntime(id, dryRun: true)
                if !Self.names(trial, only: id) { blockers.insert(.dryRunMismatch) }
            }
        }
        p.blockers = blockers.sorted { $0.rawValue < $1.rawValue }
        return p
    }

    /// Apple's trial run ended normally and its answer names this one image and no other.
    static func names(_ r: MaintenanceCommandResult, only id: String) -> Bool {
        guard case .succeeded(let text) = r else { return false }
        let pattern = /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/
        let found = Set(text.matches(of: pattern).map { $0.output.uppercased() })
        return found == [id.uppercased()]
    }

    // MARK: - Run

    public func run(_ plan: MaintenancePlan, approval: SingleUseApprovals.Approval, in approvals: SingleUseApprovals) async -> MaintenanceOutcome {
        // The approval is used up by every attempt, also by one that is refused.
        let approved = approvals.consume(approval, digest: plan.digest)
        guard gate.permits(plan) else { return .refused("not_released") }
        guard approved else { return .refused("approval_invalid") }
        guard plan.isReady else { return .refused("not_ready") }
        /// The service reads its list of simulators when it is asked and not all the time: an old list, or one from before the
        /// simulator was shut down, is no answer yet. Every new request is checked completely again.
        func whileListRefreshes(_ body: () async -> Result<CleanupReservation, CleanupReservationRefusal>) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            for _ in 0..<8 {
                let r = await body()
                guard case .failure(let e) = r, e.code == .deviceNotObserved || e.code == .deviceStateConflict else { return r }
                await system.pause()
            }
            return await body()
        }
        let hold: CleanupReservation
        switch await whileListRefreshes({ await coordination.reserve(plan.operation, planID: "mnt-" + String(plan.digest.prefix(32))) }) {
        case .success(let r): hold = r
        case .failure(let r): return .refused(r.code?.rawValue ?? "service_unavailable")
        }
        func giveBack(_ code: String) async -> MaintenanceOutcome {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: code)
            return .refused(code)
        }
        guard await self.plan(plan.operation, underHold: true).digest == plan.digest else { return await giveBack("state_changed") }
        if Task.isCancelled { return await giveBack("cancelled") }
        // Without a durable record nothing starts (D-441).
        var record = MaintenanceRecord(plan, hold: hold.id, at: system.now().wallClock)
        guard journal.save(record) else { return await giveBack("journal_failed") }
        /// False: the end is not on the disk, so the hold has to stay.
        func note(_ outcome: CleanupOutcome, _ code: String?, before: UInt64? = nil, after: UInt64? = nil) -> Bool {
            (record.run.outcome, record.run.code, record.run.finishedAt) = (outcome, code, system.now().wallClock)
            (record.run.freeBefore, record.run.freeAfter) = (before, after)
            return journal.save(record)
        }
        func unsaved() async -> MaintenanceOutcome {
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: "journal_failed")
            return .uncertain("journal_failed")
        }
        let before = system.freeBytes()
        // The service looks at simulators and programs again here, immediately before the command.
        if case .failure(let r) = await whileListRefreshes({ await coordination.begin(hold, identity: nil) }) {
            let code = r.code?.rawValue ?? "service_unavailable"
            // Never begun, so there is nothing to protect.
            _ = note(.refused, code)
            return await giveBack(code)
        }
        // Everything above takes seconds, and simctl knows a simulator only by its name: another start is not the approved one.
        if case .shutDown(let udid) = plan.operation, plan.device?.start == nil || system.start(udid) != .some(plan.device?.start) {
            return note(.refused, "state_changed") ? await giveBack("state_changed") : await unsaved()
        }
        let command = switch plan.operation {
        case .reset(let udid): await system.erase(udid)
        case .removeRuntime(let id): await system.removeRuntime(id, dryRun: false)
        case .shutDown(let udid): await system.shutDown(udid)
        }
        if command == .notStarted { return note(.refused, "command_not_started") ? await giveBack("command_not_started") : await unsaved() }
        let result = await verify(plan, command, before)
        let saved = switch result {
        case .done(let b, let a): note(.deleted, nil, before: b, after: a)
        case .notChanged(let c): note(.failed, c)
        case .uncertain(let c): note(.uncertain, c)
        case .refused: true
        }
        // An unknown end keeps the hold anyway, with its own reason.
        if !saved, case .uncertain = result {} else if !saved { return await unsaved() }
        switch result {
        case .done: _ = await coordination.finish(hold.id, outcome: .completed, reason: nil)
        case .notChanged(let r): _ = await coordination.finish(hold.id, outcome: .notStarted, reason: r)
        case .uncertain(let r): _ = await coordination.finish(hold.id, outcome: .uncertain, reason: r)
        case .refused: break
        }
        return result
    }

    private func verify(_ plan: MaintenancePlan, _ command: MaintenanceCommandResult, _ before: UInt64?) async -> MaintenanceOutcome {
        switch plan.operation {
        case .reset(let udid):
            guard case .succeeded = command else {
                // A command that failed half way leaves a simulator whose content nobody can judge from outside.
                return .uncertain("command_failed")
            }
            guard let i = await system.inventory(), !i.isPartial else { return .uncertain("state_incomplete") }
            guard Set(i.devices.map(\.udid)).isSuperset(of: plan.otherDevices) else { return .uncertain("other_simulator_missing") }
            guard let d = i.devices.first(where: { $0.udid == udid }), d.name == plan.device?.name, d.runtimeIdentifier == plan.device?.runtime,
                  d.deviceTypeIdentifier == plan.device?.deviceType, d.state == .shutdown else { return .uncertain("simulator_changed") }
            // Apple's command said it was done; the size must not contradict it.
            if let was = plan.reportedBytes, let size = d.reportedDataSizeBytes.flatMap({ UInt64(exactly: $0) }), size > was { return .uncertain("size_grew") }
            return .done(freeBefore: before, freeAfter: system.freeBytes())
        case .shutDown(let udid):
            for attempt in 0..<5 {
                if attempt > 0 { await system.pause() }
                guard let i = await system.inventory(), !i.isPartial, let start = system.start(udid) else { continue }
                guard Set(i.devices.map(\.udid)).isSuperset(of: plan.otherDevices), let d = i.devices.first(where: { $0.udid == udid }) else { return .uncertain("other_simulator_missing") }
                if start == nil, d.state == .shutdown { return .done(freeBefore: nil, freeAfter: nil) }
                if case .failed = command, start == plan.device?.start, d.state == .booted { return .notChanged("command_failed") }
            }
            return .uncertain("still_running")
        case .removeRuntime(let id):
            // The removal of the image goes on for a while after the command has ended.
            for attempt in 0..<10 {
                if attempt > 0 { await system.pause() }
                guard let images = await system.images(), let i = await system.inventory(), !i.isPartial else { continue }
                let ids = Set(images.map(\.imageID))
                guard ids.isSuperset(of: plan.otherImages), Set(i.devices.map(\.udid)).isSuperset(of: plan.otherDevices) else { return .uncertain("something_else_missing") }
                if ids.contains(id) {
                    if case .failed = command, images.first(where: { $0.imageID == id })?.state == "Ready" { return .notChanged("command_failed") }
                    continue
                }
                if i.runtimes.contains(where: { $0.identifier == plan.runtime?.runtimeIdentifier && $0.buildVersion == plan.runtime?.build && $0.availability == .available }) { continue }
                return .done(freeBefore: before, freeAfter: system.freeBytes())
            }
            return .uncertain("still_listed")
        }
    }

    // MARK: - After an interruption

    /// Establishes how an operation without a result ended. Reads only; it never repeats a command. Called by
    /// `CleanupReconciler`, which then tells the service.
    ///
    /// Nobody can tell from outside whether a simulator was erased, so a reset stays open until the user has looked and ends the
    /// hold. Doing it again is safe.
    func settle(_ op: CleanupReservation) async -> CleanupSettlement {
        guard system.commandRunning(op.target) == false else { return .open("operation_running") }
        if op.operation == .shutDownSimulator {
            // Whether this command or something else ended it: the simulator runs or it does not, and nothing is lost either way.
            guard let start = system.start(op.target), let i = await system.inventory(), !i.isPartial else { return .open("simulator_state_unknown") }
            let state = i.devices.first { $0.udid == op.target }?.state
            guard state != .shuttingDown else { return .open("operation_running") }
            let off = start == nil && state != .booted
            return journal.settle(op.id, off ? .deleted : .refused, at: system.now().wallClock) ? .settled(off ? .completed : .notApplied, kept: nil) : .open("journal_failed")
        }
        guard op.operation == .deleteSimulatorRuntime else { return .open("simulator_operation_unknown") }
        guard let images = await system.images(), let i = await system.inventory(), !i.isPartial else { return .open("simulator_state_unknown") }
        let (resolution, outcome): (CleanupResolution, CleanupOutcome)
        switch images.first(where: { $0.imageID.caseInsensitiveCompare(op.target) == .orderedSame }) {
        case nil: (resolution, outcome) = (.completed, .deleted)
        case let image? where image.state == "Ready": (resolution, outcome) = (.notApplied, .refused)
        default: return .open("operation_running")
        }
        return journal.settle(op.id, outcome, at: system.now().wallClock) ? .settled(resolution, kept: nil) : .open("journal_failed")
    }
}

// MARK: - This Mac

extension DaemonCleanupCoordination: MaintenanceCoordination {
    public func reserve(_ operation: MaintenanceOperation, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal> {
        await reserve(raw: operation.hold, target: operation.target, planID: planID)
    }
}

/// The commands that change something, and nothing else: one exact UUID, never `all`, never a selection by age.
public enum MaintenanceCommand {
    static func erase(_ udid: String) -> CommandSpec? {
        guard UUID(uuidString: udid)?.uuidString == udid else { return nil }
        return CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "erase", udid], label: "simctl erase", timeout: .seconds(300), maxStdoutBytes: 65_536)
    }

    static func shutDown(_ udid: String) -> CommandSpec? {
        guard UUID(uuidString: udid)?.uuidString == udid else { return nil }
        return CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "shutdown", udid], label: "simctl shutdown", timeout: .seconds(120), maxStdoutBytes: 65_536)
    }

    static func removeRuntime(_ imageID: String, dryRun: Bool) -> CommandSpec? {
        guard UUID(uuidString: imageID)?.uuidString == imageID.uppercased() else { return nil }
        return CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "runtime", "delete", imageID] + (dryRun ? ["--dry-run"] : []),
                           label: dryRun ? "simctl runtime delete (trial)" : "simctl runtime delete", timeout: .seconds(300), maxStdoutBytes: 65_536)
    }
}

public struct LiveMaintenanceSystem: MaintenanceSystem {
    let runner: any CommandRunner
    let storage: StorageEnvironment
    let cleanup: LiveCleanupSystem

    public init(runner: any CommandRunner = ProcessCommandRunner(), storage: StorageEnvironment) {
        (self.runner, self.storage) = (runner, storage)
        cleanup = LiveCleanupSystem(runner: runner)
    }

    public func inventory() async -> SimulatorInventory? { try? await SimulatorDiscovery(runner: runner, clock: SystemClock()).inventory() }

    public func images() async -> [RuntimeImage]? {
        guard case .success(let i) = await storage.runtimeImages() else { return nil }
        return i
    }

    public func activity() -> ActivityObservation { cleanup.activity(at: now()) }
    public func now() -> MeasurementTimestamp { SystemClock().now() }

    public func freeBytes() -> UInt64? {
        storage.volume(now())?.availableBytes.value.flatMap { UInt64(exactly: $0) }
    }

    public func erase(_ udid: String) async -> MaintenanceCommandResult { await run(MaintenanceCommand.erase(udid)) }
    public func removeRuntime(_ imageID: String, dryRun: Bool) async -> MaintenanceCommandResult { await run(MaintenanceCommand.removeRuntime(imageID, dryRun: dryRun)) }
    public func shutDown(_ udid: String) async -> MaintenanceCommandResult { await run(MaintenanceCommand.shutDown(udid)) }
    public func start(_ udid: String) -> SimulatorBootSession?? {
        guard let r = SimulatorFootprintReader.roots(udid: udid), r.count <= 1 else { return nil }
        return .some(r.first.map { SimulatorBootSession(processID: $0.pid, startMicroseconds: $0.startMicroseconds) })
    }
    public func reading(_ udid: String, booted: Set<String>) -> SimulatorMemoryReading? { SimulatorFootprintReader.read(udid: udid, bootedUDIDs: booted) }
    public func commandRunning(_ target: String) -> Bool? { NextProcesses.anyMentions(target) }
    public func pause() async { try? await Task.sleep(for: .seconds(2)) }

    private func run(_ spec: CommandSpec?) async -> MaintenanceCommandResult {
        guard let spec else { return .notStarted }
        // Started once: a cancelled caller does not stop Apple's command half way.
        let r: CommandResult
        switch await Task.detached(operation: { [runner] in try await runner.run(spec) }).result {
        case .success(let x): r = x
        case .failure(let e as DiagnosticError) where e.code == .commandSpawnFailed: return .notStarted
        case .failure: return .unknown("no_result")
        }
        let text = String(decoding: r.stdout + Data("\n".utf8) + r.stderr, as: UTF8.self)
        return switch r.termination {
        case .exited(let code) where code == 0: r.stdoutTruncated || r.stderrTruncated ? .unknown("output_too_long") : .succeeded(text)
        case .exited: .failed(text)
        case .signaled: .unknown("signaled")
        }
    }
}
