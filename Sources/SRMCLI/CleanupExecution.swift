import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import SRMCore
import SimulatorKit
import StorageKit

// The one cleanup engine, shared by the app and `loadvian cleanup` (M10, D-241; before: app only, M7-B). It can really
// run one operation: the permanent removal of one project's build output (`BuildProductsRemover`). Moving a whole DerivedData
// folder to the Trash stays implemented and tested, but the live adapter refuses it, because active use of the index and of
// package checkouts cannot be excluded (D-242). Simulator deletion is deferred (D-154).
//
// `CleanupFeatureGate` decides for the app, the CLI and the live adapter alike (D-290): a development build may run inside a
// marked test home with the isolated service (D-243); on the user's own files everything follows `CleanupReleaseGate`, which is
// open for build output (D-304) and the caches of Composer and SwiftPM (D-417). Nothing here is reachable from MCP.

/// One real DerivedData folder that a development build may clean while the release gate is closed (D-289 item 7, D-296). The
/// service, the records and the marker come from a marked test home; every other folder of the user is refused by the adapter
/// itself. It opens nothing: without a marked test home, or in a release build, nothing runs.
///
/// The same for one package cache (M19, D-407): then `folder` is the tool's name and no DerivedData folder can be changed.
public struct CleanupPilot: Sendable, Hashable {
    public let folder: String
    /// Set: the trial covers this tool's cache and nothing else.
    public let tool: PackageTool?
    let resolver: StorageRootResolver

    /// Nil when the name is not one plain DerivedData project folder.
    public init?(folder: String) { self.init(folder: folder, resolver: StorageRootResolver()) }

    init?(folder: String, resolver: StorageRootResolver) {
        guard CleanupFeatureGate.developmentBuild, let dash = folder.lastIndex(of: "-"), dash != folder.startIndex,
              !folder.contains("/"), !folder.hasPrefix(".") else { return nil }
        let hash = folder[folder.index(after: dash)...]
        guard hash.count == 28, hash.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return nil }
        self.folder = folder
        tool = nil
        self.resolver = resolver
    }

    /// Nil when Loadvian does not run this tool's command.
    public init?(cache name: String) { self.init(cache: name, resolver: StorageRootResolver()) }

    init?(cache name: String, resolver: StorageRootResolver) {
        guard CleanupFeatureGate.developmentBuild, let t = PackageTool(rawValue: name), t.support == .native else { return nil }
        (folder, tool) = (name, t)
        self.resolver = resolver
    }

    public static func == (a: CleanupPilot, b: CleanupPilot) -> Bool { a.folder == b.folder && a.tool == b.tool && a.resolver.homeDirectory == b.resolver.homeDirectory }
    public func hash(into h: inout Hasher) { h.combine(folder) }
}

public enum CleanupFeatureGate {
    public static let environmentKey = "LOADVIAN_DEV_CLEANUP_EXECUTION"
    public static let homeEnvironmentKey = "LOADVIAN_DEV_CLEANUP_HOME"

    /// Development builds only: test homes and the walkthrough of the demo.
    public static var developmentBuild: Bool {
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        true
        #else
        false
        #endif
    }

    /// Whether this client may change anything at all. A test home never opens the way to the user's own files, and the release
    /// gate never opens one for a test home.
    public static func mayExecute(testHome: CleanupTestHome?, released: Bool = CleanupReleaseGate.defaultNamespaceExecution) -> Bool {
        testHome != nil ? developmentBuild : released
    }

    /// The same for the cache command of one package tool (D-410): on the user's own files only the tools the release gate names.
    public static func mayClean(_ tool: PackageTool, testHome: CleanupTestHome?, released: Bool = CleanupReleaseGate.defaultNamespaceExecution,
                                packageCaches: Set<String> = CleanupReleaseGate.packageCaches) -> Bool {
        guard tool.support == .native else { return false }
        return testHome != nil ? developmentBuild
            : CleanupReleaseGate.grants(.cleanPackageCache, target: tool.rawValue, in: .default, released: released, packageCaches: packageCaches)
    }

    /// Every tool `mayClean` allows: what the app, the CLI and the recommendations show as possible.
    public static func cleanableTools(testHome: CleanupTestHome?, released: Bool = CleanupReleaseGate.defaultNamespaceExecution) -> Set<PackageTool> {
        Set(PackageTool.allCases.filter { mayClean($0, testHome: testHome, released: released) })
    }

    /// The service must belong to the files: the isolated one to a test home, the production one, which says itself that it
    /// grants cleanup, to the user's own.
    public static func matches(_ service: CleanupServiceState?, testHome: CleanupTestHome?) -> Bool {
        guard let service else { return false }
        return testHome != nil ? service.namespace == .test : service.namespace == .default && service.executionAvailable
    }

    /// The app's test home: only in development builds with both variables, and never in demo mode.
    public static func testHome(environment: [String: String] = ProcessInfo.processInfo.environment, demo: Bool) -> CleanupTestHome? {
        guard developmentBuild, !demo, environment[environmentKey] == "1", let path = environment[homeEnvironmentKey] else { return nil }
        return try? CleanupTestHome(path)
    }
}

/// What a running service says about itself.
public struct CleanupServiceState: Sendable, Hashable {
    public var namespace: AuthorityNamespaceKind
    public var executionAvailable: Bool

    public init(namespace: AuthorityNamespaceKind, executionAvailable: Bool) {
        self.namespace = namespace
        self.executionAvailable = executionAvailable
    }
}

public enum DeviceLookup: Sendable, Hashable {
    case found(state: String, availability: String, name: String, runtimeIdentifier: String)
    case absent
    case unknown
}

/// Host-side effects and observations, injected so tests use temporary directories and mocks.
public protocol CleanupSystem: Sendable {
    func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem>
    /// Moves the approved directory to the Trash through staging (`token` names the staging entry).
    func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult
    /// Establishes the outcome of an earlier operation from the filesystem against the identity persisted with
    /// it (M7-B.2); never deletes or retries.
    func reconcileDerivedData(_ directory: String, recorded: CleanupIdentityRecord, token: String) -> DerivedDataReconcileResult
    func lookupSimulator(_ udid: String) async -> DeviceLookup
    /// M10: the build output of a project, its complete contents and the Xcode that would rebuild it.
    func observeBuildProducts(_ directory: String) async -> Result<CleanupIdentity, CleanupPathProblem>
    /// TD-3103: when the project was last used, read now. Nil when it cannot be said, which refuses.
    func projectActivity(_ directory: String) async -> ProjectActivity?
    /// M10: what an interrupted removal left in staging; only the folder its record names.
    func observeLeftover(_ operationID: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem>
    /// M10: `saveManifest` stores the approved entries before anything changes (first removal only). `commit` records durably
    /// that the deletion starts; false puts everything back. `original` is required to continue an interrupted removal.
    /// `project` is the approved use of the project; it is compared once more while the build database is locked.
    func removeBuildProducts(_ directory: String, approved: CleanupIdentity, project: ProjectActivity?, token: String, original: OriginalBuild?,
                             saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool) -> BuildRemovalResult
    /// `project` is the project folder of the approval; nil when no record names it, and then nothing is put back.
    func reconcileBuildProducts(_ directory: String, recorded: CleanupIdentityRecord, project: FileIdentity?, token: String,
                                committed: Bool) -> BuildReconcileResult
    /// M19: the cache of a package tool, everything in it and the program that would clean it.
    func observePackageCache(_ tool: PackageTool) async -> Result<CleanupIdentity, CleanupPathProblem>
    /// M19: runs the tool's own command. `commit` records durably that it starts.
    func cleanPackageCache(_ tool: PackageTool, approved: CleanupIdentity, commit: (String) -> Bool) async -> PackageCacheCleanResult
    func reconcilePackageCache(_ tool: PackageTool, recorded: CleanupIdentity, folder: String?) -> PackageCacheReconcileResult
    /// Free space of the volume an operation on this target works on.
    func freeSpace(for target: CleanupTarget) -> VolumeSpace?
    /// Gives the volume a moment to account for freed space before it is read again.
    func settle() async
    /// Free space of the volume that holds the DerivedData root, which is where an operation works.
    func freeSpace() -> VolumeSpace?
    func activity(at: MeasurementTimestamp) -> ActivityObservation
    func pressure() -> MemoryPressureState
    func now() -> MeasurementTimestamp
}

extension CleanupSystem {
    public func observeBuildProducts(_ directory: String) async -> Result<CleanupIdentity, CleanupPathProblem> { .failure(.missing) }
    public func projectActivity(_ directory: String) async -> ProjectActivity? { nil }
    public func observeLeftover(_ operationID: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem> { .failure(.missing) }
    public func removeBuildProducts(_ directory: String, approved: CleanupIdentity, project: ProjectActivity?, token: String, original: OriginalBuild?,
                                    saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool) -> BuildRemovalResult { .refused("feature_disabled") }
    public func reconcileBuildProducts(_ directory: String, recorded: CleanupIdentityRecord, project: FileIdentity?, token: String,
                                       committed: Bool) -> BuildReconcileResult { .unknown("feature_disabled") }
    public func settle() async {}
    public func observePackageCache(_ tool: PackageTool) async -> Result<CleanupIdentity, CleanupPathProblem> { .failure(.missing) }
    public func cleanPackageCache(_ tool: PackageTool, approved: CleanupIdentity, commit: (String) -> Bool) async -> PackageCacheCleanResult { .refused("feature_disabled") }
    public func reconcilePackageCache(_ tool: PackageTool, recorded: CleanupIdentity, folder: String?) -> PackageCacheReconcileResult { .unknown("feature_disabled") }
    public func freeSpace(for target: CleanupTarget) -> VolumeSpace? { freeSpace() }

    /// The identity an approval for this target is bound to. The rest of an interrupted removal is only recognized through
    /// the record of the operation that left it.
    public func observe(_ target: CleanupTarget, journal: (any CleanupJournal)?) async -> Result<CleanupIdentity, CleanupPathProblem> {
        switch target {
        case .derivedData(let d): return observeDerivedData(d)
        case .buildProducts(let d): return await observeBuildProducts(d)
        case .buildLeftover(let id, _):
            guard let journal else { return .failure(.identityChanged) }
            return journal.original(id).flatMap { observeLeftover(id, original: $0) }
        case .simulator(let udid):
            guard case .found(_, _, let name, let runtime) = await lookupSimulator(udid) else { return .failure(.missing) }
            return .success(.simulator(udid: udid, name: name, runtimeIdentifier: runtime))
        case .packageCache(let t): return await observePackageCache(t)
        case .item: return .failure(.invalidName)
        }
    }

    /// Everything the user is shown and the approval is bound to, read now and never taken from a storage scan (TD-3103).
    public func evidence(_ target: CleanupTarget, journal: (any CleanupJournal)?) async -> Result<CleanupEvidence, CleanupPathProblem> {
        let identity: CleanupIdentity
        switch await observe(target, journal: journal) {
        case .success(let i): identity = i
        case .failure(let p): return .failure(p)
        }
        // Read last, so that a build during the inspection above is seen.
        if case .buildProducts(let d) = target { return .success(CleanupEvidence(identity: identity, project: await projectActivity(d))) }
        return .success(CleanupEvidence(identity: identity))
    }

    /// The one way from a confirmation to an approval, for the app and the CLI.
    public func approve(_ candidate: CleanupCandidate, planID: String, reviewed: CleanupEvidence?, book: CleanupApprovalBook,
                        journal: (any CleanupJournal)?, surface: CleanupApprovalSurface) async -> Result<CleanupWorkItem, CleanupApprovalError> {
        guard let reviewed, case .success(let now) = await evidence(candidate.target, journal: journal) else { return .failure(.changedSinceReview) }
        do throws(CleanupApprovalError) {
            return .success(CleanupWorkItem(candidate: candidate, approval: try book.grant(candidate, planID: planID, reviewed: reviewed, current: now, surface: surface)))
        } catch { return .failure(error) }
    }
}

public struct CoordinationFacts: Sendable, Hashable {
    public var leased: Bool?
    public var managed: Bool?
    public var runningWorkloads: Int?

    public init(leased: Bool?, managed: Bool?, runningWorkloads: Int?) {
        self.leased = leased
        self.managed = managed
        self.runningWorkloads = runningWorkloads
    }
}

/// The authoritative coordination service (loadviand), seen from the app or the CLI.
public protocol CleanupCoordination: Sendable {
    func reserve(_ operation: CleanupOperation, target: String, planID: String) async
        -> Result<CleanupReservation, CleanupReservationRefusal>
    /// This app instance (ownership, with the verified process identity).
    var appInstanceID: String { get }
    /// Validated by the service immediately before the operation (owner, generation, scope, expiry) and
    /// persisted with the identity recovery needs. Idempotent for the same operation. A refusal without a
    /// code is ambiguous (no answer): the operation may have been recorded as started.
    func begin(_ reservation: CleanupReservation, identity: CleanupIdentityRecord?) async
        -> Result<CleanupReservation, CleanupReservationRefusal>
    /// Idempotent completion report.
    func finish(_ reservationID: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck
    /// Gives back a reservation that never started; false when not acknowledged.
    func release(_ reservationID: String) async -> Bool
    func facts(udid: String?) async -> CoordinationFacts
    /// Stored operations and ledger state (nil = service unreachable or too old).
    func ledger() async -> CleanupListResult?
    func reconcile(_ reservationID: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal>
}

/// How the service answered a completion report (M7-B.2).
public enum CleanupReportAck: Sendable, Hashable {
    /// Applied now, or the same report had already been applied (a retry).
    case acknowledged
    /// No such operation: it was already finished or reconciled. Nothing is held for it.
    case alreadyResolved
    /// The service refused it (state conflict, owner mismatch): drop the report; reconciliation decides.
    case refused(LeaseReasonCode)
    /// No answer: keep the report and retry it.
    case unreachable
}

public struct CleanupReservationRefusal: Error, Sendable, Hashable {
    public var code: LeaseReasonCode?
    public init(code: LeaseReasonCode?) { self.code = code }
}

/// One approved item to execute.
public struct CleanupWorkItem: Sendable, Hashable {
    public var candidate: CleanupCandidate
    public var approval: CleanupApproval

    public init(candidate: CleanupCandidate, approval: CleanupApproval) {
        self.candidate = candidate
        self.approval = approval
    }
}

/// Conditions read again at every operation boundary (mode, gate, pins can change while a run is in progress).
public struct CleanupRunConditions: Sendable, Hashable {
    public var gateEnabled: Bool
    public var demo: Bool
    public var pinned: Set<String>
    /// The running service is the one that belongs to the files (`CleanupFeatureGate.matches`). It checks the same itself.
    public var serviceMatches: Bool

    public init(gateEnabled: Bool, demo: Bool, pinned: Set<String>, serviceMatches: Bool) {
        self.gateEnabled = gateEnabled
        self.demo = demo
        self.pinned = pinned
        self.serviceMatches = serviceMatches
    }

    /// Execution may (still) proceed.
    public var permitsExecution: Bool { gateEnabled && !demo && serviceMatches }
}

/// A completion report the service has not acknowledged yet (retried by the app; the hold stays meanwhile).
public struct CleanupPendingFinish: Sendable, Hashable {
    public var reservationID: String
    public var outcome: CleanupFinishOutcome
    public var reason: String?

    public init(reservationID: String, outcome: CleanupFinishOutcome, reason: String?) {
        self.reservationID = reservationID
        self.outcome = outcome
        self.reason = reason
    }
}

public struct CleanupRunReport: Sendable, Hashable {
    public var results: [CleanupItemResult]
    public var pendingFinishes: [CleanupPendingFinish]
}

public struct CleanupExecutor: Sendable {
    public let system: any CleanupSystem
    public let coordination: any CleanupCoordination
    public let approvals: CleanupApprovalBook
    /// Required for a permanent removal.
    public let journal: (any CleanupJournal)?

    public init(system: any CleanupSystem, coordination: any CleanupCoordination, approvals: CleanupApprovalBook,
                journal: (any CleanupJournal)? = nil) {
        self.journal = journal
        self.system = system
        self.coordination = coordination
        self.approvals = approvals
    }

    /// Runs items one at a time. Conditions are read again before each item and immediately before each
    /// operation; a failure refuses that item only. Cancellation stops before the next item (the operation in
    /// progress finishes and is reported). The live adapter checks the gate again itself, whatever the caller says.
    /// With a goal the free space is read after every item and the rest stays as soon as the disk shows the goal.
    public func run(_ items: [CleanupWorkItem], planID: String, goalBytes: UInt64? = nil,
                    progress: (@Sendable (_ item: Int, _ label: String) async -> Void)? = nil,
                    conditions: @Sendable () async -> CleanupRunConditions) async -> CleanupRunReport {
        var out: [CleanupItemResult] = []
        var pending: [CleanupPendingFinish] = []
        var projects: Set<String> = []
        let free = goalBytes == nil ? nil : system.freeSpace()
        for item in items {
            let started = system.now().wallClock
            if let goalBytes, let free, out.contains(where: { [.deleted, .partiallyDeleted].contains($0.outcome) }),
               let s = VolumeSpace.comparable(free, system.freeSpace(), in: free.folder), s.after >= s.before, s.after - s.before >= goalBytes {
                out.append(result(item, .cancelled, errorCode: "goal_reached", started: started))
                continue
            }
            let c = await conditions()
            if !c.gateEnabled || c.demo {
                out.append(result(item, .refused, failures: c.demo ? [.modeChanged] : [], errorCode: "feature_disabled",
                                  started: started))
                continue
            }
            if !c.serviceMatches {
                out.append(result(item, .refused, errorCode: LeaseReasonCode.cleanupNamespaceRefused.rawValue, started: started))
                continue
            }
            if DemoStorageFixture.isSynthetic(item.approval.target) {
                out.append(result(item, .refused, errorCode: "demo_target", started: started))
                continue
            }
            if Task.isCancelled {
                out.append(result(item, .cancelled, started: started))
                continue
            }
            // A project folder contains its build output: one of the two per run.
            if let project = item.approval.target.projectDirectory, !projects.insert(project).inserted {
                out.append(result(item, .refused, errorCode: "overlapping_target", started: started))
                continue
            }
            await progress?(out.count + 1, item.candidate.label)
            let (r, p) = await runOne(item, planID: planID, conditions: conditions, started: started)
            out.append(r)
            if let p { pending.append(p) }
        }
        return CleanupRunReport(results: out, pendingFinishes: pending)
    }

    private func runOne(_ item: CleanupWorkItem, planID: String, conditions: @Sendable () async -> CleanupRunConditions,
                        started: Date) async -> (CleanupItemResult, CleanupPendingFinish?) {
        let a = item.approval
        let targetName: String
        switch a.target {
        case .derivedData(let d), .buildProducts(let d), .buildLeftover(_, let d): targetName = d
        case .packageCache(let t): targetName = t.rawValue
        case .simulator:
            // H5 (D-154): irreversible simulator deletion is deferred; recommendations stay read-only.
            return (result(item, .refused, errorCode: "simulator_deletion_deferred", started: started), nil)
        case .item: return (result(item, .refused, errorCode: "not_executable", started: started), nil)
        }
        let permanent = a.operation != .trashDerivedData
        let expected: CleanupOperation = switch a.target {
        case .derivedData: .trashDerivedData
        case .packageCache: .cleanPackageCache
        default: .deleteBuildProducts
        }
        guard a.operation == item.candidate.operation, a.operation == expected else {
            return (result(item, .refused, errorCode: CleanupApprovalError.operationMismatch.rawValue, started: started), nil)
        }
        if permanent, journal == nil { return (result(item, .refused, errorCode: "journal_unavailable", started: started), nil) }
        // Held until the last record of this operation is written, so that retention never runs next to it (D-292).
        var use: CleanupJournalLock?
        defer { withExtendedLifetime(use) {} }
        if permanent, let journal {
            switch await Self.beginUse(journal, create: true) {
            case .held(let l): use = l
            case .busy: return (result(item, .refused, errorCode: CleanupRetentionProblem.busy.rawValue, started: started), nil)
            case .unavailable: return (result(item, .refused, errorCode: "journal_failed", started: started), nil)
            }
        }
        // Records are never dropped to make room (D-257). Continuing an earlier removal stays possible: it needs no new list.
        var continues = false
        if case .buildLeftover = a.target { continues = true }
        if permanent, !continues, journal?.hasRoom(for: FileCleanupJournal.maxFileBytes) == false {
            return (result(item, .refused, errorCode: "journal_budget_exceeded", started: started), nil)
        }
        let reservation: CleanupReservation
        switch await coordination.reserve(a.operation, target: targetName, planID: planID) {
        case .success(let r): reservation = r
        case .failure(let r):
            return (result(item, .refused, failures: [.noReservation], errorCode: r.code?.rawValue ?? "coordination_unreachable",
                           started: started), nil)
        }
        // Not started yet: every refusal below gives the reservation back.
        func refuse(_ failures: [CleanupPreflightFailure], _ code: String?) async -> (CleanupItemResult, CleanupPendingFinish?) {
            _ = await coordination.release(reservation.id)
            return (result(item, .refused, failures: failures, errorCode: code, started: started), nil)
        }
        let facts = await coordination.facts(udid: nil)
        let observed = await system.observe(a.target, journal: journal)
        var project: ProjectActivity?
        if case .buildProducts(let d) = a.target { project = await system.projectActivity(d) }
        let now = system.now()
        let observation = CleanupObservation(identity: observed, leased: false, managed: false,
                                             runningWorkloads: facts.runningWorkloads, activity: system.activity(at: now),
                                             now: now, pressure: system.pressure(), pinned: false, project: project)
        let failures = CleanupPreflight.check(a, observation)
        if !failures.isEmpty {
            if permanent, case .failure(let problem) = observed { return await refuse(failures, problem.rawValue) }
            return await refuse(failures, nil)
        }
        guard case .success(let identity)? = observation.identity else { return await refuse([.targetMissing], nil) }
        // Single use, full scope, monotonic deadline checked now: replayed, expired or changed is refused.
        do throws(CleanupApprovalError) {
            _ = try approvals.consume(a.id, planID: planID, candidate: item.candidate, identity: identity)
        } catch {
            return await refuse([.approvalInvalid], error.rawValue)
        }
        // Mode, gate and pins again, at the operation boundary.
        let c = await conditions()
        if !c.permitsExecution { return await refuse([.modeChanged], "feature_disabled") }
        if Task.isCancelled {
            _ = await coordination.release(reservation.id)
            return (result(item, .cancelled, started: started), nil)
        }
        guard let ids = identity.fileIdentities else { return await refuse([.targetMissing], nil) }
        // The record exists before the service calls the operation started: a crash at any later point can be explained.
        var journalRecord: CleanupJournalRecord?
        if permanent, let journal {
            let new = CleanupJournalRecord(id: reservation.id, operation: a.operation, target: a.target, directory: targetName,
                                           label: item.candidate.label, location: item.candidate.location, planID: planID,
                                           approvalID: a.id, surface: a.surface, identity: identity, startedAt: started)
            do { try journal.save(new) } catch { return await refuse([], "journal_failed") }
            journalRecord = new
        }
        /// Records how the operation ended, before the service is told.
        func close(_ r: CleanupItemResult) -> CleanupItemResult {
            guard let journal, var record = journalRecord else { return r }
            var r = r
            r.operationID = record.id
            r.recordSaved = true
            r.recordSaved = CleanupReconciler.finish(&record, r, journal)
            return r
        }
        let record = CleanupIdentityRecord(ids)
        // H1: the service validates owner, generation, scope and expiry, persists the identity and stops any
        // TTL from now on. `begin` is idempotent (M7-B.2): when its answer is lost it is asked once more. If it
        // stays ambiguous the operation may be recorded as started, so it is ended with an explicit
        // `not_started` report (never `release`, which a started operation refuses). Nothing has moved.
        var ambiguous = false
        var refusal: LeaseReasonCode?
        var began = false
        for _ in 0..<2 where !began && refusal == nil {
            switch await coordination.begin(reservation, identity: record) {
            case .success: began = true
            case .failure(let r):
                if let code = r.code { refusal = code } else { ambiguous = true }
            }
        }
        if !began {
            let code = refusal?.rawValue ?? "coordination_unreachable"
            let r = close(result(item, .refused, failures: [.noReservation], errorCode: code, started: started))
            guard ambiguous else {
                _ = await coordination.release(reservation.id)
                return (r, nil)
            }
            return (r, await report(reservation.id, .notStarted, nil))
        }
        // M7-B.2: last check between a successful `begin` and the first filesystem mutation (the user may have
        // cancelled, entered demo mode or the gate may have changed while `begin` was in flight).
        let last = await conditions()
        if Task.isCancelled || !last.permitsExecution {
            let cancelled = Task.isCancelled
            let r = close(result(item, cancelled ? .cancelled : .refused, failures: cancelled ? [] : [.modeChanged],
                                 errorCode: cancelled ? nil : "feature_disabled", started: started))
            return (r, await report(reservation.id, .notStarted, nil))
        }
        if case .packageCache(let tool) = a.target {
            let free = system.freeSpace(for: a.target)
            let cleaned = await system.cleanPackageCache(tool, approved: identity, commit: { folder in
                guard let journal, var record = journalRecord else { return false }
                record.phase = .removing
                record.toolFolder = folder
                record.updatedAt = system.now().wallClock
                guard (try? journal.save(record)) != nil else { return false }
                journalRecord = record
                return true
            })
            var space: (before: UInt64, after: UInt64)?
            switch cleaned {
            case .cleaned, .partial:
                await system.settle()
                space = VolumeSpace.comparable(free, system.freeSpace(for: a.target), in: ids.root)
            default: break
            }
            let (outcome, finish, code, stats) = Self.map(cleaned)
            var r = result(item, outcome, failures: Self.failures(code), errorCode: code, space: space, started: started)
            r.removal = stats
            r = close(r)
            return (r, await report(reservation.id, finish, finish == .uncertain ? (code ?? "unspecified") : nil))
        }
        if permanent {
            let token = journalRecord?.token ?? reservation.id
            let free = system.freeSpace()
            var overBudget = false
            let removal = system.removeBuildProducts(targetName, approved: identity, project: a.project, token: token, original: try? journal?.original(token).get(), saveManifest: {
                guard let journal, let record = journalRecord, record.token == record.id else { return false }
                guard journal.hasRoom(for: $0.count) else {
                    overBudget = true
                    return false
                }
                return (try? journal.saveManifest($0, for: record.id)) != nil
            }, commit: {
                guard let journal, var record = journalRecord else { return false }
                record.phase = .removing
                record.updatedAt = system.now().wallClock
                guard (try? journal.save(record)) != nil else { return false }
                journalRecord = record
                return true
            }, isCancelled: { Task.isCancelled })
            var space: (before: UInt64, after: UInt64)?
            switch removal {
            case .removed, .partial:
                await system.settle()
                space = VolumeSpace.comparable(free, system.freeSpace(), in: ids.root)
            default: break
            }
            let (outcome, finish, reason, stats) = Self.map(removal)
            let code = overBudget ? "journal_budget_exceeded" : reason
            var r = result(item, outcome, failures: Self.failures(code), errorCode: code, space: space, started: started)
            r.removal = stats
            r = close(r)
            return (r, await report(reservation.id, finish, finish == .uncertain ? (code ?? "unspecified") : nil))
        }
        let free = system.freeSpace()
        let staged = system.stageToTrash(targetName, approved: identity, token: reservation.id)
        let outcome: CleanupOutcome
        let finish: CleanupFinishOutcome
        var code: String?
        var fails: [CleanupPreflightFailure] = []
        switch staged {
        case .trashed:
            (outcome, finish) = (.movedToTrash, .completed)
        case .refused(let c):
            (outcome, finish, code) = (.refused, .notStarted, c)
            if c == "identity_changed" || c == "root_changed" { fails = [.identityChanged] }
        case .restored(let c):
            (outcome, finish, code, fails) = (.refused, .notStarted, c, [.identityChanged])
        case .preserved(let c, _):
            (outcome, finish, code, fails) = (.preserved, .uncertain, c, [.identityChanged])
        case .uncertain(let c):
            (outcome, finish, code) = (.uncertain, .uncertain, c)
        }
        let reason = finish == .uncertain ? (code ?? "unspecified") : nil
        let pending = await report(reservation.id, finish, reason)
        let r = result(item, outcome, failures: fails, errorCode: code,
                       space: outcome == .movedToTrash ? VolumeSpace.comparable(free, system.freeSpace(), in: ids.root) : nil, started: started)
        return (r, pending)
    }

    /// Retention takes moments, so a taken lock is asked for again for two seconds.
    static func beginUse(_ journal: any CleanupJournal, create: Bool) async -> CleanupJournalLock.Attempt {
        for _ in 0..<20 {
            let a = journal.beginUse(create: create)
            guard case .busy = a else { return a }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return journal.beginUse(create: create)
    }

    /// A partial removal is a known outcome: the rest lies in staging, where it is in nobody's way, so the hold ends.
    static func map(_ r: BuildRemovalResult) -> (CleanupOutcome, CleanupFinishOutcome, String?, CleanupRemovalStats?) {
        switch r {
        case .refused("cancelled"), .restored("cancelled"): (.cancelled, .notStarted, nil, nil)
        case .refused(let c), .restored(let c): (.refused, .notStarted, c, nil)
        case .preserved(let c, _): (.preserved, .uncertain, c, nil)
        case .removed(let s): (.deleted, .completed, nil, s)
        case .partial(let s, let c, _): (.partiallyDeleted, .completed, c, s)
        case .uncertain(let c): (.uncertain, .uncertain, c, nil)
        }
    }

    /// The hold ends whenever the tool has ended: what it left is an ordinary cache that the tool goes on using.
    static func map(_ r: PackageCacheCleanResult) -> (CleanupOutcome, CleanupFinishOutcome, String?, CleanupRemovalStats?) {
        switch r {
        case .refused(let c): (.refused, .notStarted, c, nil)
        case .unchanged(let c): (.failed, .completed, c, nil)
        case .cleaned(let s, let c): (.deleted, .completed, c, s)
        case .partial(let s, let c): (.partiallyDeleted, .completed, c, s)
        case .uncertain(let c): (.uncertain, .uncertain, c, nil)
        }
    }

    static func failures(_ code: String?) -> [CleanupPreflightFailure] {
        switch code {
        case "identity_changed", "root_changed", "content_changed", "target_missing": [.identityChanged]
        case "build_database_busy", "open_files", "active_build_or_test": [.activeBuildOrTest]
        case "open_files_unknown", "activity_unknown": [.activityUnknown]
        default: code.flatMap(ProjectActivityProblem.init(rawValue:)).map { [CleanupPreflightFailure($0)] } ?? []
        }
    }

    /// Sends one completion report; returns it as pending only when the service gave no answer. Never
    /// repeats the filesystem operation.
    private func report(_ id: String, _ outcome: CleanupFinishOutcome, _ reason: String?) async -> CleanupPendingFinish? {
        switch await coordination.finish(id, outcome: outcome, reason: reason) {
        case .acknowledged, .alreadyResolved, .refused: nil
        case .unreachable: CleanupPendingFinish(reservationID: id, outcome: outcome, reason: reason)
        }
    }

    private func result(_ item: CleanupWorkItem, _ outcome: CleanupOutcome, failures: [CleanupPreflightFailure] = [],
                        errorCode: String? = nil, space: (before: UInt64, after: UInt64)? = nil,
                        started: Date) -> CleanupItemResult {
        CleanupItemResult(approvalID: item.approval.id, operation: item.approval.operation, target: item.approval.target,
                          label: item.candidate.label, location: item.candidate.location, outcome: outcome,
                          failures: failures, errorCode: errorCode, estimatedBytes: item.candidate.reclaimableUpperBytes,
                          freeBytesBefore: space?.before, freeBytesAfter: space?.after, startedAt: started, finishedAt: system.now().wallClock)
    }
}

/// Reconciliation of stored uncertain operations (M7-B.1, hardened in M7-B.2). Observes, puts the verified
/// staged object back when its name is free, and reports; never deletes, never retries an operation. Runs
/// only while this app instance is not executing a cleanup (the caller guarantees it).
public enum CleanupReconciler {
    public struct Summary: Sendable, Hashable {
        public var resolved: Int
        public var remaining: [CleanupReservation]
        public var preservedLocations: [String]
        /// Why an operation could not be resolved (operation id → stable code), for actionable guidance.
        public var attention: [String: String]
        /// The service could not read its stored operations: workloads stay blocked, nothing is cleared.
        public var ledgerUnavailable: Bool
    }

    /// Writes the result into the record; false when it could not be saved.
    ///
    /// A continued removal has two records to change. The first operation's one is written first and its own one last: until
    /// then its phase stays `removing`, which is what makes recovery establish the outcome again. Every step can be repeated,
    /// so an interruption between any two of them ends in the same state (M10-R1, D-252).
    static func finish(_ record: inout CleanupJournalRecord, _ result: CleanupItemResult, _ journal: any CleanupJournal) -> Bool {
        let continues = record.token != record.id
        if continues, result.outcome == .deleted {
            guard var first = journal.load(record.token) else { return false }
            if first.hasLeftover {
                first.hasLeftover = false
                guard (try? journal.save(first)) != nil else { return false }
            }
        }
        record.phase = .finished
        record.result = result
        record.updatedAt = result.finishedAt
        // A cache is no leftover: it stays where the tool expects it.
        record.hasLeftover = result.outcome == .partiallyDeleted && !continues && result.operation == .deleteBuildProducts
        return (try? journal.save(record)) != nil
    }

    /// What an interrupted removal turned out to be. Counts stay unknown (nil), never 0.
    private static func close(_ id: String, _ outcome: CleanupOutcome, _ code: String?, _ journal: (any CleanupJournal)?, at: Date) -> Bool {
        guard let journal else { return true }
        // Read again: the owner may have finished it meanwhile.
        guard var record = journal.load(id) else { return true }
        // Finished, but what became of the folder was open: now it is known.
        let open: [CleanupOutcome] = [.preserved, .uncertain]
        if record.phase == .finished {
            guard let known = record.result?.outcome, open.contains(known), !open.contains(outcome) else { return true }
        }
        let r = CleanupItemResult(approvalID: record.approvalID, operation: record.operation, target: record.target, label: record.label,
                                  location: record.location, outcome: outcome, failures: [], errorCode: code,
                                  estimatedBytes: record.identity.content?.allocatedBytes, freeBytesBefore: nil, freeBytesAfter: nil,
                                  startedAt: record.startedAt, finishedAt: at, operationID: id, recordSaved: true)
        return finish(&record, r, journal)
    }

    /// Resolves one interrupted removal from the disk and its record.
    private static func resolve(_ id: String, directory: String, recorded: CleanupIdentityRecord, _ system: any CleanupSystem,
                                _ journal: (any CleanupJournal)?) -> (CleanupResolution?, preserved: String?, attention: String?) {
        let record = journal?.load(id)
        let now = system.now().wallClock
        var project: FileIdentity?
        if let record {
            // The hold and the record must name the same folder, and a continuation the folder of the first operation.
            guard record.identity.fileIdentities.map(CleanupIdentityRecord.init) == recorded else { return (nil, nil, "identity_changed") }
            if case .buildProducts(_, let p, _, _, _, _) = record.identity { project = p }
            if record.token != id {
                guard let first = journal?.load(record.token)?.identity.fileIdentities, CleanupIdentityRecord(first) == recorded else {
                    return (nil, nil, "identity_changed")
                }
            }
        }
        if let record, case .packageCache(let tool) = record.target {
            // Started without a note of where: nobody can say whether the tool still runs.
            if record.phase == .removing, record.toolFolder == nil { return (nil, nil, "identity_missing") }
            switch system.reconcilePackageCache(tool, recorded: record.identity, folder: record.toolFolder) {
            case .unknown(let code): return (nil, nil, code)
            case .ended(let changed):
                let ran = record.phase != .prepared && changed
                return close(id, ran ? .partiallyDeleted : .refused, "interrupted", journal, at: now) ? (ran ? .completed : .notApplied, nil, nil)
                    : (nil, nil, "journal_failed")
            }
        }
        switch system.reconcileBuildProducts(directory, recorded: recorded, project: project, token: record?.token ?? id,
                                             committed: record.map { $0.phase != .prepared } ?? false) {
        // Nothing would remember what is left.
        case .partial(let location) where record == nil: return (nil, location, "identity_missing")
        // The continuation had not started to delete; what is left is the first operation's.
        case .partial where record?.phase == .prepared && record?.token != id:
            return close(id, .refused, "interrupted", journal, at: now) ? (.notApplied, nil, nil) : (nil, nil, "journal_failed")
        case .completed:
            return close(id, .deleted, "interrupted", journal, at: now) ? (.completed, nil, nil) : (nil, nil, "journal_failed")
        case .partial(let location):
            return close(id, .partiallyDeleted, "interrupted", journal, at: now) ? (.completed, location, nil) : (nil, location, "journal_failed")
        case .notApplied, .restored:
            return close(id, .refused, "interrupted", journal, at: now) ? (.notApplied, nil, nil) : (nil, nil, "journal_failed")
        case .preserved(let location):
            return close(id, .preserved, "interrupted", journal, at: now) ? (.preserved, location, nil) : (nil, location, "journal_failed")
        case .unknown(let code): return (nil, nil, code)
        }
    }

    /// TD-M7B-01: after a restart of the service, the owner first says through `finish` that its operation has ended; the
    /// service refuses to release the hold otherwise. Only call while this process runs no cleanup.
    private static func endOwn(_ op: CleanupReservation, _ coordination: any CleanupCoordination) async {
        guard op.appInstanceId == coordination.appInstanceID, op.uncertainReason == "daemon_restart" else { return }
        _ = await coordination.finish(op.id, outcome: .uncertain, reason: "owner_ended")
    }

    /// The user reviewed the item and releases the hold. Only call while this process runs no cleanup.
    public static func acknowledge(_ op: CleanupReservation, coordination: any CleanupCoordination) async -> Result<Void, CleanupReservationRefusal> {
        await endOwn(op, coordination)
        return await coordination.reconcile(op.id, resolution: .acknowledged)
    }

    public static func run(system: any CleanupSystem, coordination: any CleanupCoordination, pending: [CleanupPendingFinish],
                           journal: (any CleanupJournal)? = nil, settlers: CleanupSettlers = CleanupSettlers()) async -> (Summary?, [CleanupPendingFinish]) {
        // It writes records too. Without a records folder there is nothing to protect.
        var use: CleanupJournalLock?
        defer { withExtendedLifetime(use) {} }
        if let journal {
            switch await CleanupExecutor.beginUse(journal, create: false) {
            case .held(let l): use = l
            case .busy: return (nil, pending)
            case .unavailable: break
            }
        }
        // Read before the ledger: a record written for a running operation is then always listed in it.
        let unfinished = journal?.all().records.filter { $0.phase != .finished } ?? []
        let artifacts = settlers.artifacts?.unsettled() ?? []
        // Retried reports: only "no answer" stays pending. An applied, already resolved or refused report is
        // dropped, so a pending report can never keep an operation from being reconciled (M7-B.2).
        var stillPending: [CleanupPendingFinish] = []
        for p in pending {
            if case .unreachable = await coordination.finish(p.reservationID, outcome: p.outcome, reason: p.reason) {
                stillPending.append(p)
            }
        }
        guard let ledger = await coordination.ledger() else { return (nil, stillPending) }
        var resolved = 0
        var remaining: [CleanupReservation] = []
        var preserved: [String] = []
        var attention: [String: String] = [:]
        let waiting = Set(stillPending.map(\.reservationID))
        for op in ledger.operations where op.state == .uncertain && !waiting.contains(op.id) {
            // H1: another app instance that may still be running the operation owns it; leave everything as is.
            if op.appInstanceId != coordination.appInstanceID, (op.ownerState ?? .unknown) != .exited {
                attention[op.id] = "owner_active"
                remaining.append(op)
                continue
            }
            var resolution: CleanupResolution?
            // M21: these have their own evidence. An operation that stays open waits for the user (`acknowledge`).
            let own = op.operation.needsQuietSimulators || op.operation == .deleteDeveloperArtifact
            if own, case .open(let code) = await settlers.settle(op, into: &resolution, &preserved) {
                attention[op.id] = code
                remaining.append(op)
                continue
            }
            await endOwn(op, coordination)
            switch op.kind {
            case _ where own: break
            case .derivedData:
                // H4: recovery acts only against the identity persisted at begin.
                guard let recorded = op.identity else {
                    attention[op.id] = "identity_missing"
                    break
                }
                // Without its record nobody can say which program ran; the user reviews it.
                if op.operation == .cleanPackageCache, journal?.load(op.id) == nil {
                    attention[op.id] = "identity_missing"
                    break
                }
                if op.operation != .trashDerivedData {
                    let r = resolve(op.id, directory: op.target, recorded: recorded, system, journal)
                    resolution = r.0
                    if let p = r.preserved { preserved.append(p) }
                    if let a = r.attention { attention[op.id] = a }
                    break
                }
                switch system.reconcileDerivedData(op.target, recorded: recorded, token: op.id) {
                case .completed: resolution = .completed
                case .notApplied, .restored: resolution = .notApplied
                case .preserved(let location):
                    resolution = .preserved
                    preserved.append(location)
                case .unknown(let code): attention[op.id] = code
                }
            case .simulator:
                switch await system.lookupSimulator(op.target) {
                case .absent: resolution = .completed
                case .found: resolution = .notApplied
                case .unknown: attention[op.id] = "simulator_state_unknown"
                }
            }
            if let resolution {
                switch await coordination.reconcile(op.id, resolution: resolution) {
                case .success:
                    resolved += 1
                    continue
                case .failure(let r):
                    attention[op.id] = r.code == .cleanupOwnerActive ? "owner_active" : (r.code?.rawValue ?? "coordination_unreachable")
                }
            }
            remaining.append(op)
        }
        remaining += ledger.operations.filter { $0.state == .executing }
        // Records without a hold: the process ended before `begin`, or after the service had already been told.
        if ledger.ledger != .unavailable {
            let held = Set(ledger.operations.map(\.id))
            for record in unfinished where !held.contains(record.id) && !waiting.contains(record.id) {
                guard let ids = record.identity.fileIdentities else { continue }
                let r = resolve(record.id, directory: record.directory, recorded: CleanupIdentityRecord(ids), system, journal)
                if let p = r.preserved { preserved.append(p) }
                if let a = r.attention { attention[record.id] = a } else { resolved += 1 }
            }
            for record in artifacts where !held.contains(record.id) && record.finishing.map(held.contains) != true {
                switch settlers.artifacts?.settle(record) {
                case .settled(_, let kept):
                    resolved += 1
                    if let kept { preserved.append(kept) }
                case .open(let code): attention[record.id] = code
                case nil: break
                }
            }
        }
        return (Summary(resolved: resolved, remaining: remaining, preservedLocations: preserved, attention: attention,
                        ledgerUnavailable: ledger.ledger == .unavailable), stillPending)
    }
}

extension CleanupIdentity {
    /// The object an operation acts on and the DerivedData root it lives in.
    var fileIdentities: (target: FileIdentity, root: FileIdentity)? {
        switch self {
        case .directory(_, let t, let r), .buildProducts(_, _, let t, let r, _, _), .buildLeftover(_, let t, let r, _), .packageCache(_, _, let t, let r, _, _): (t, r)
        case .simulator: nil
        }
    }
}

extension CleanupIdentityRecord {
    init(_ ids: (target: FileIdentity, root: FileIdentity)) {
        self.init(rootDevice: ids.root.device, rootInode: ids.root.inode, targetDevice: ids.target.device, targetInode: ids.target.inode)
    }
}

// MARK: - Live adapters

/// Real host adapter. It observes whatever home it is given and changes something only where `CleanupFeatureGate.mayExecute`
/// says so: inside a marked test home of a development build, or where the release gate allows it. The gate cannot be injected here. Release builds contain
/// the build output remover but no Trash mover (D-290).
public struct LiveCleanupSystem: CleanupSystem {
    let resolver: StorageRootResolver
    let testHome: CleanupTestHome?
    let pilot: CleanupPilot?
    let standstill: ProductionStandstill?
    let toolchain: @Sendable () async -> BuildToolchain?
    let runner: any CommandRunner
    let clock: any SRMClock = SystemClock()
    /// Test seams (temporary directories, fake Trash); nil in the app: the resolved DerivedData root, the
    /// system Trash and the Trash lookup.
    var rootOverride: String?
    var deliverOverride: (@Sendable (String) throws -> String)?
    var locateOverride: (@Sendable (FileIdentity) -> TrashLookup)?
    /// Test seam: the programs of the package tools; nil finds the installed ones of this Mac.
    var toolOverrides: [PackageTool: PackageToolProgram] = [:]
    /// Test seam: running builds as the test says, because a test run is a build itself; nil reads the processes of this Mac.
    var activityOverride: ActivityObservation?
    /// Test seam: the memory pressure as the test says; nil reads the one of this Mac.
    var pressureOverride: MemoryPressureState?

    /// - Parameters:
    ///   - testHome: nil observes the user's own home; changes follow the release gate.
    ///   - pilot: observes the user's own home and may change only this folder, and only together with `testHome`.
    ///   - standstill: proof that the user's own service does not run (D-297). Without it a pilot changes nothing.
    public init(runner: any CommandRunner = ProcessCommandRunner(), testHome: CleanupTestHome? = nil, pilot: CleanupPilot? = nil,
                standstill: ProductionStandstill? = nil, toolchain: (@Sendable () async -> BuildToolchain?)? = nil) {
        self.runner = runner
        self.testHome = testHome
        self.pilot = pilot
        self.standstill = standstill
        resolver = pilot?.resolver ?? testHome.map { StorageRootResolver(homeDirectory: $0.path) } ?? StorageRootResolver()
        self.toolchain = toolchain ?? {
            let x = await XcodeLocator(runner: runner, clock: SystemClock()).environment()
            guard let v = x.xcodeVersion, let b = x.buildVersion else { return nil }
            return BuildToolchain(version: v, build: b)
        }
    }

    #if LOADVIAN_CLEANUP_DEVELOPMENT
    /// Same adapter over a disposable root with a fake Trash (tests of the product reconciliation path).
    init(derivedDataRoot: String, deliver: @escaping @Sendable (String) throws -> String,
         locate: @escaping @Sendable (FileIdentity) -> TrashLookup) {
        self.init()
        self.rootOverride = derivedDataRoot
        self.deliverOverride = deliver
        self.locateOverride = locate
    }

    /// Only with the test seams: the whole-folder Trash operation is not offered (D-242).
    func stager() -> DerivedDataStager? {
        guard let rootOverride, let deliverOverride, let locateOverride else { return nil }
        return DerivedDataStager(rootPath: rootOverride, deliver: deliverOverride, locate: locateOverride)
    }

    #endif

    /// - Parameter busy: only asked by a first removal, while it holds the build database.
    func remover(_ directory: String?, busy: @escaping @Sendable () -> String? = { "activity_unknown" }) -> BuildProductsRemover? {
        if let pilot { guard testHome != nil, pilot.tool == nil, directory == pilot.folder, standstill?.isCurrent == true else { return nil } }
        guard CleanupFeatureGate.mayExecute(testHome: testHome), case .success(let root) = resolver.resolve(.derivedData) else { return nil }
        return BuildProductsRemover(rootPath: root, busy: busy)
    }

    /// What stands in the way of a removal right before the first change: a running build tool, or a use of the project that
    /// the user did not see. No build of this folder can start or end meanwhile, because its database is locked.
    func busyCode(_ a: ActivityObservation, _ directory: String, approved: ProjectActivity?) -> String? {
        let builds = [a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning]
        if builds.contains(true) { return "active_build_or_test" }
        if builds.contains(nil) { return "activity_unknown" }
        if pilot != nil, standstill?.isCurrent != true { return ProductionStandstill.Problem.unknown.rawValue }
        return ProjectActivity.problem(readActivity(directory), approved: approved, at: clock.now().wallClock)?.rawValue
    }

    private func readActivity(_ directory: String) -> ProjectActivity? {
        ProjectActivityProbe.observe(directory, resolver: resolver, shouldStop: {
            Task.isCancelled ? .cancelled : ScanPolicy.detailedScanRefusal(pressure()) == nil ? nil : .pressureUnsafe
        })
    }

    public func projectActivity(_ directory: String) async -> ProjectActivity? { readActivity(directory) }

    public func observeDerivedData(_ directory: String) -> Result<CleanupIdentity, CleanupPathProblem> {
        DerivedDataPathGuard.observe(directory, resolver: resolver)
    }

    public func stageToTrash(_ directory: String, approved: CleanupIdentity, token: String) -> DerivedDataStagingResult {
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        guard let stager = stager() else { return .refused("active_use_unproven") }
        return stager.trash(directory: directory, approved: approved, token: token)
        #else
        return .refused("feature_disabled")
        #endif
    }

    public func reconcileDerivedData(_ directory: String, recorded: CleanupIdentityRecord,
                                     token: String) -> DerivedDataReconcileResult {
        #if LOADVIAN_CLEANUP_DEVELOPMENT
        guard let stager = stager() else { return .unknown("active_use_unproven") }
        return stager.reconcile(directory: directory,
                                approved: FileIdentity(device: recorded.targetDevice, inode: recorded.targetInode),
                                root: FileIdentity(device: recorded.rootDevice, inode: recorded.rootInode), token: token)
        #else
        return .unknown("feature_disabled")
        #endif
    }

    public func observeBuildProducts(_ directory: String) async -> Result<CleanupIdentity, CleanupPathProblem> {
        BuildProductsGuard.observe(directory, resolver: resolver, toolchain: await toolchain(), isCancelled: { Task.isCancelled })
    }

    public func observeLeftover(_ operationID: String, original: OriginalBuild) -> Result<CleanupIdentity, CleanupPathProblem> {
        remover(pilot?.folder)?.observeLeftover(token: operationID, original: original) ?? .failure(.rootUnavailable)
    }

    public func removeBuildProducts(_ directory: String, approved: CleanupIdentity, project: ProjectActivity?, token: String, original: OriginalBuild?,
                                    saveManifest: (Data) -> Bool, commit: () -> Bool, isCancelled: () -> Bool) -> BuildRemovalResult {
        guard let remover = remover(directory, busy: { busyCode(activity(at: clock.now()), directory, approved: project) }) else { return .refused("production_execution_locked") }
        if case .buildLeftover = approved {
            guard let original else { return .refused("identity_changed") }
            return remover.finishRemoving(token: token, approved: approved, original: original, commit: commit, isCancelled: isCancelled)
        }
        return remover.remove(directory: directory, approved: approved, token: token, saveManifest: saveManifest, commit: commit,
                              isCancelled: isCancelled)
    }

    public func reconcileBuildProducts(_ directory: String, recorded: CleanupIdentityRecord, project: FileIdentity?, token: String,
                                       committed: Bool) -> BuildReconcileResult {
        guard let remover = remover(directory) else { return .unknown("production_execution_locked") }
        return remover.reconcile(directory: directory, approved: FileIdentity(device: recorded.targetDevice, inode: recorded.targetInode),
                                 project: project, root: FileIdentity(device: recorded.rootDevice, inode: recorded.rootInode), token: token,
                                 committed: committed)
    }

    /// The programs are the ones of this Mac, also for a test home: only the folder is another one.
    private var packageCaches: PackageCacheCleaner {
        PackageCacheCleaner(home: resolver.homeDirectory, runner: runner,
                            locator: PackageToolLocator(home: StorageRootResolver().homeDirectory, overrides: toolOverrides), toolchain: toolchain)
    }

    public func observePackageCache(_ tool: PackageTool) async -> Result<CleanupIdentity, CleanupPathProblem> {
        await packageCaches.observe(tool, isCancelled: { Task.isCancelled })
    }

    public func cleanPackageCache(_ tool: PackageTool, approved: CleanupIdentity, commit: (String) -> Bool) async -> PackageCacheCleanResult {
        if let pilot { guard testHome != nil, pilot.tool == tool, standstill?.isCurrent == true else { return .refused("production_execution_locked") } }
        guard CleanupFeatureGate.mayClean(tool, testHome: testHome) else { return .refused("production_execution_locked") }
        return await packageCaches.clean(tool, approved: approved, busy: {
            if pilot != nil, standstill?.isCurrent != true { return ProductionStandstill.Problem.unknown.rawValue }
            guard tool == .swiftpm else { return nil }
            let a = activityOverride ?? activity(at: clock.now())
            let builds = [a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning]
            return builds.contains(true) ? "active_build_or_test" : builds.contains(nil) ? "activity_unknown" : nil
        }, commit: commit)
    }

    public func reconcilePackageCache(_ tool: PackageTool, recorded: CleanupIdentity, folder: String?) -> PackageCacheReconcileResult {
        packageCaches.reconcile(tool, recorded: recorded, folder: folder)
    }

    public func freeSpace(for target: CleanupTarget) -> VolumeSpace? {
        guard case .packageCache(let t) = target else { return freeSpace() }
        return VolumeSpace.read((resolver.homeDirectory + "/" + t.relativePath as NSString).deletingLastPathComponent)
    }

    public func settle() async { try? await Task.sleep(for: .seconds(1)) }

    public func lookupSimulator(_ udid: String) async -> DeviceLookup {
        let discovery = SimulatorDiscovery(runner: runner, clock: clock)
        guard let inv = try? await discovery.inventory(), !inv.isPartial else { return .unknown }
        guard let d = inv.devices.first(where: { $0.udid.uppercased() == udid.uppercased() }) else { return .absent }
        return .found(state: d.state.rawValue, availability: d.availability.statusString, name: d.name,
                      runtimeIdentifier: d.runtimeIdentifier)
    }

    public func freeSpace() -> VolumeSpace? {
        guard case .success(let root) = resolver.resolve(.derivedData) else { return nil }
        return VolumeSpace.read(root)
    }

    public func activity(at: MeasurementTimestamp) -> ActivityObservation {
        ActivitySampler.observe(probe: DarwinProcessProbe(), at: at)
    }

    public func pressure() -> MemoryPressureState {
        if let pressureOverride { return pressureOverride }
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown(rawLevel: nil)
        }
        return MemoryPressureState(rawLevel: Int(level))
    }

    public func now() -> MeasurementTimestamp { clock.now() }
}

/// The daemon as the coordination service, over one short-lived connection. Unreachable or refusing means "no reservation"
/// (blocks). Ownership is the verified process plus `appInstanceID`, not the connection.
public struct DaemonCleanupCoordination: CleanupCoordination {
    enum CallFailure: Error {
        case refused(IPCErrorBody)
        case noAnswer
    }

    private let connection: Connection
    let surface: ApprovalSurface
    /// Identifies this running app or CLI instance to the service (with its verified process identity).
    public let appInstanceID: String

    public init(socketPath: String, surface: ApprovalSurface, appInstanceID: String) {
        connection = Connection(socketPath: socketPath)
        self.surface = surface
        self.appInstanceID = appInstanceID
    }

    private func call<P: Encodable & Sendable, R: Codable & Sendable>(_ method: IPCMethod, _ params: P, as: R.Type) async -> Result<R, CallFailure> {
        let connection = connection
        return await withCheckedContinuation { continuation in
            connection.queue.async { continuation.resume(returning: connection.call(method, params, as: R.self)) }
        }
    }

    /// One connection for a sequence of calls: a cleanup asks a dozen questions, and the service limits how often a process
    /// may connect. An older or failed connection is replaced; a failed call is never repeated here.
    private final class Connection: @unchecked Sendable {
        static let reuseNanoseconds: UInt64 = 5_000_000_000
        let queue = DispatchQueue(label: "loadvian.cleanup.coordination", qos: .userInitiated)
        private let socketPath: String
        // Used on `queue` only.
        private var client: IPCClient?
        private var lastUse: UInt64 = 0

        init(socketPath: String) { self.socketPath = socketPath }
        deinit { client?.close() }

        func call<P: Encodable, R: Codable>(_ method: IPCMethod, _ params: P, as: R.Type) -> Result<R, CallFailure> {
            if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- lastUse > Self.reuseNanoseconds { drop() }
            do {
                let c = try client ?? IPCClient(socketPath: socketPath)
                client = c
                let r = try c.call(method, params, as: R.self)
                lastUse = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                return r.mapError { .refused($0) }
            } catch {
                drop()
                return .failure(.noAnswer)
            }
        }

        private func drop() {
            client?.close()
            client = nil
        }
    }

    /// What the service says about itself; nil without an answer.
    public func service() async -> CleanupServiceState? {
        guard case .success(let h) = await call(.daemonHello, EmptyParams(), as: HelloResult.self), let namespace = h.namespaceKind else { return nil }
        if namespace == .test { return CleanupServiceState(namespace: .test, executionAvailable: true) }
        return CleanupServiceState(namespace: namespace, executionAvailable: await ledger()?.executionAvailable == true)
    }

    static func operation(_ o: CleanupOperation) -> CleanupReservationOperation {
        switch o {
        case .trashDerivedData: .trashDerivedData
        case .deleteUnavailableSimulator: .deleteUnavailableSimulator
        case .deleteBuildProducts: .deleteBuildProducts
        case .cleanPackageCache: .cleanPackageCache
        }
    }

    public func reserve(_ operation: CleanupOperation, target: String, planID: String) async
        -> Result<CleanupReservation, CleanupReservationRefusal> {
        await reserve(raw: Self.operation(operation), target: target, planID: planID)
    }

    func reserve(raw op: CleanupReservationOperation, target: String, planID: String) async
        -> Result<CleanupReservation, CleanupReservationRefusal> {
        let p = CleanupReserveParams(kind: op.kind, target: target, planId: planID, operation: op,
                                     appInstanceId: appInstanceID, ttlSeconds: 120, surface: surface)
        switch await call(.cleanupReserve, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation)
        case .failure(.refused(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async
        -> Result<CleanupReservation, CleanupReservationRefusal> {
        let p = CleanupBeginParams(reservationId: r.id, appInstanceId: appInstanceID, generation: r.generation, kind: r.kind,
                                   target: r.target, operation: r.operation, identity: identity, surface: surface)
        switch await call(.cleanupBegin, p, as: CleanupReservationResult.self) {
        case .success(let r): return .success(r.reservation)
        case .failure(.refused(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    static func ack(_ body: IPCErrorBody) -> CleanupReportAck {
        // Not found: already finished (an earlier report arrived) or reconciled after a daemon restart.
        if body.code == .cleanupReservationNotFound { return .alreadyResolved }
        // TD-M7B-02: the service kept the hold because it could not write. Keep the report and send it again.
        return body.retryable || [.persistenceFailure, .storeUnavailable].contains(body.code) ? .unreachable : .refused(body.code)
    }

    public func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
        let p = CleanupFinishParams(reservationId: id, appInstanceId: appInstanceID, outcome: outcome, reason: reason, surface: surface)
        switch await call(.cleanupFinish, p, as: CleanupFinishResult.self) {
        case .success: return .acknowledged
        // Not found: already finished (an earlier report arrived) or reconciled after a daemon restart.
        case .failure(.refused(let body)): return Self.ack(body)
        case .failure: return .unreachable
        }
    }

    public func release(_ id: String) async -> Bool {
        let p = CleanupReleaseParams(reservationId: id, appInstanceId: appInstanceID, surface: surface)
        if case .success = await call(.cleanupRelease, p, as: CleanupReleaseResult.self) { return true }
        return false
    }

    public func ledger() async -> CleanupListResult? {
        if case .success(let r) = await call(.cleanupList, EmptyParams(), as: CleanupListResult.self) { return r }
        return nil
    }

    public func reconcile(_ id: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal> {
        let p = CleanupReconcileParams(reservationId: id, appInstanceId: appInstanceID, resolution: resolution, surface: surface)
        switch await call(.cleanupReconcile, p, as: CleanupReleaseResult.self) {
        case .success: return .success(())
        case .failure(.refused(let body)): return .failure(CleanupReservationRefusal(code: body.code))
        case .failure: return .failure(CleanupReservationRefusal(code: nil))
        }
    }

    public func facts(udid: String?) async -> CoordinationFacts {
        var leased: Bool?
        var managed: Bool?
        if let udid {
            if case .success(let r) = await call(.leasesList, ListParams(state: "active", deviceId: udid, limit: 1),
                                                           as: LeasesListResult.self) {
                leased = !r.leases.isEmpty
            }
            if case .success(let r) = await call(.poolList, EmptyParams(), as: PoolListResult.self) {
                managed = r.devices.contains { $0.device.id.uppercased() == udid.uppercased() }
            }
        }
        var running: Int?
        var total = 0
        var known = true
        for state in ["admitted", "running"] {
            if case .success(let r) = await call(.workloadsList, WorkloadsListParams(state: state, limit: 500),
                                                           as: WorkloadsListResult.self) {
                total += r.workloads.count
            } else {
                known = false
            }
        }
        if known { running = total }
        return CoordinationFacts(leased: leased, managed: managed, runningWorkloads: running)
    }
}

/// Removes records and lists that nothing needs any more, on the user's request only (TD-M10-02, D-292).
public enum CleanupPruner {
    /// The project folders of everything the service lists. Nil unless it could read its ledger.
    static func heldFolders(_ coordination: any CleanupCoordination) async -> Set<String>? {
        guard let l = await coordination.ledger(), l.ledger == .ok else { return nil }
        return Set(l.operations.map(\.target))
    }

    /// What could be removed now. Reads only.
    public static func plan(_ scope: CleanupRetentionPlan.Scope, journal: FileCleanupJournal, coordination: any CleanupCoordination,
                            resolver: StorageRootResolver) async -> Result<CleanupRetentionPlan, CleanupRetentionProblem> {
        guard let held = await heldFolders(coordination) else { return .failure(.holdsUnknown) }
        return journal.retentionPlan(scope, heldFolders: held, resolver: resolver)
    }

    /// Removes what the user approved and what is still not needed. Everything is asked again under the exclusive lock.
    public static func run(_ approved: CleanupRetentionPlan, journal: FileCleanupJournal, coordination: any CleanupCoordination,
                           resolver: StorageRootResolver) async -> Result<CleanupRetentionResult, CleanupRetentionProblem> {
        let lock: CleanupJournalLock
        switch journal.beginRetention() {
        case .held(let l): lock = l
        case .busy: return .failure(.busy)
        case .unavailable: return .failure(.unavailable)
        }
        defer { withExtendedLifetime(lock) {} }
        guard let held = await heldFolders(coordination) else { return .failure(.holdsUnknown) }
        return journal.prune(approved, heldFolders: held, resolver: resolver, under: lock)
    }
}
