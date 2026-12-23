import Foundation
import IPCKit
import LeaseKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit

// M7-B: Storage dashboard scan, cleanup review and the limited, gated cleanup executor.
extension AppModel {
    /// Development builds launched with both cleanup variables work on this marked folder instead of the user's home (D-243).
    nonisolated static let cleanupTestHome = CleanupFeatureGate.testHome(demo: false)

    nonisolated static var cleanupJournal: FileCleanupJournal {
        FileCleanupJournal(homeDirectory: cleanupTestHome?.path ?? StorageRootResolver().homeDirectory)
    }

    nonisolated static var cleanupResolver: StorageRootResolver {
        cleanupTestHome.map { StorageRootResolver(homeDirectory: $0.path) } ?? StorageRootResolver()
    }

    nonisolated static func cleanupSystem() -> LiveCleanupSystem { LiveCleanupSystem(testHome: cleanupTestHome) }

    /// With a test home (development builds only) the optimization of this app uses the isolated service started by hand in
    /// that folder and keeps its records there, like cleanup (D-282). Otherwise the user's own service and records.
    nonisolated static func optimizationService() -> SimulatorOptimizationService {
        guard let home = cleanupTestHome else { return .live(.live(), surface: .app) }
        return .live(.live(), surface: .app, socketPath: home.socketPath,
                     journal: FileOptimizationJournal(directory: URL(fileURLWithPath: home.path + "/optimization")))
    }

    private func cleanupCoordination() -> DaemonCleanupCoordination {
        DaemonCleanupCoordination(socketPath: socketPath, surface: .app, appInstanceID: cleanupAppInstanceID)
    }

    /// The one gate (D-290): a test home in a development build, otherwise the release gate, which is closed.
    var cleanupExecutionEnabled: Bool { !isDemo && CleanupFeatureGate.mayExecute(testHome: Self.cleanupTestHome) }

    /// M7-D (D-164): planning only while the release gate is closed (demo included) and in a
    /// development build without the development variable outside demo mode: the review shows estimates
    /// and no approval or run control at all (no disabled "Approve and Run"). Only a development build's
    /// demo keeps the walkthrough of the approval steps.
    var cleanupPlanningOnly: Bool { !cleanupExecutionEnabled && !(isDemo && CleanupFeatureGate.developmentBuild) }

    /// One bounded, cancellable detailed scan of the allow-listed developer roots. Explicit user action only;
    /// never in demo mode; refused under constrained conditions (the scanner also refuses unless memory
    /// pressure is normal and stops when it changes).
    func scanDeveloperStorage() {
        guard !Showcase.isActive else { return }
        guard !developerStorageScanning else { return }
        if let gate = DeviceMeasurementGate.refusal(isDemo: isDemo, hostCondition: hostCondition,
                                                    policyConstrained: policy?.constrained) {
            developerStorageProblem = DiagnosticError(code: gate == .demo ? .operationDisabled : .unsafeConditions,
                                                      message: "storage scan not started", context: ["gate": gate.rawValue])
            return
        }
        developerStorageScanning = true
        developerStorageProblem = nil
        cleanupSelection = []
        developerStorageTask = Task {
            let inner = Task.detached(priority: .utility) {
                let live = (StorageEnvironment.live(runner: ProcessCommandRunner()), CLIDependencies.live())
                let (env, deps) = Self.cleanupTestHome?.scope(live.0, live.1) ?? live
                return await SRMCommandLine.scanDeveloperStorage(env, deps)
            }
            let r = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            self.developerStorageScanning = false
            self.developerStorageTask = nil
            if let refusal = r.refusal {
                self.developerStorageProblem = refusal
                return
            }
            // Partial roots stay marked incomplete inside the inventory; nothing partial is summed.
            self.developerStorage = r.inventory
            self.cleanupSelection = []
            self.developerStorageNotSaved = Self.cleanupTestHome == nil && !StorageScanCache.save(r.inventory, to: StorageScanCache.url())
            if r.inventory.scans.contains(where: { $0.stopReason == .cancelled }) {
                self.developerStorageProblem = DiagnosticError(code: .commandCancelled, message: "scan cancelled")
            } else if r.inventory.scans.contains(where: { $0.stopReason != nil }) {
                self.developerStorageProblem = DiagnosticError(code: .partialData, message: "scan stopped early")
            }
        }
    }

    func cancelDeveloperStorageScan() { developerStorageTask?.cancel() }

    /// Coordination facts from the last successful service poll; unknown without one.
    /// Inventory shown on the Storage page: the synthetic fixture in demo mode (never a real scan or cache),
    /// otherwise the last real scan.
    var shownDeveloperStorage: StorageInventory? {
        isDemo ? DemoStorageFixture.inventory(at: demoStorageEpoch) : developerStorage
    }

    var cleanupContext: CleanupReviewContext {
        // Demo mode pairs the synthetic inventory with the fixture's own synthetic coordination facts.
        if isDemo {
            var c = DemoStorageFixture.context
            c.pinnedDevices = Set(pins.udids.map { $0.uppercased() })
            return c
        }
        // A request that failed in the last poll is unknown, which blocks; an older answer is not used instead.
        let facts = daemonObserved ? coordinationFacts : nil
        return CleanupReviewContext(pinnedDevices: pins.udids, leasedDevices: facts?.leasedDevices, managedDevices: facts?.managedDevices,
                                    runningWorkloads: facts?.activeWorkloads)
    }

    var cleanupReview: CleanupReview? {
        shownDeveloperStorage.map { CleanupReviewBuilder.review($0, context: cleanupContext).withoutDeleted(cleanupResults) }
    }

    func togglePin(_ udid: String) {
        pins = pins.toggling(udid)
        cleanupSelection.remove(CleanupTarget.simulator(udid: udid).key)
    }

    /// Identities bound when the confirmation sheet is displayed (M7-B.1). Approval requires the identity
    /// observed at the moment of approval to be the same object; otherwise the item must be reviewed again.
    func reviewCleanupIdentities(_ selected: [CleanupCandidate]) async -> [String: CleanupIdentity] {
        let system = Self.cleanupSystem()
        var out: [String: CleanupIdentity] = [:]
        for c in selected {
            if case .success(let id) = await system.observe(c.target, journal: Self.cleanupJournal) { out[c.target.key] = id }
        }
        return out
    }

    /// Selecting a project folder and its build output together would clean the same files twice.
    func setCleanupSelected(_ c: CleanupCandidate, _ on: Bool, in review: CleanupReview) {
        guard on else {
            cleanupSelection.remove(c.id)
            return
        }
        cleanupSelection.subtract(review.overlapping(c.target).map(\.id))
        cleanupSelection.insert(c.id)
    }

    /// Mode, gate and pins as they are now; read by the executor at every operation boundary.
    func currentCleanupConditions(_ service: CleanupServiceState?) -> CleanupRunConditions {
        CleanupRunConditions(gateEnabled: cleanupExecutionEnabled, demo: isDemo, pinned: pins.udids,
                             serviceMatches: CleanupFeatureGate.matches(service, testHome: Self.cleanupTestHome))
    }

    /// Approves and runs the selected items. Called only from the explicit confirmation sheet; each item
    /// gets its own single-use approval bound to the plan, operation, the identity shown in the sheet
    /// (`reviewed`), its risk and estimate, and a 5-minute monotonic expiry.
    func executeCleanup(_ selected: [CleanupCandidate], reviewed: [String: CleanupIdentity], planID: String) {
        guard cleanupExecutionEnabled, !cleanupSequence.isCleaning else {
            cleanupProblem = L("cleanup.exec.unavailable")
            return
        }
        cleanupExecuting = true
        cleanupProblem = nil
        cleanupResults = []
        let book = cleanupApprovals
        let coordination = cleanupCoordination()
        cleanupSequence.clean {
            let system = Self.cleanupSystem()
            var work: [CleanupWorkItem] = []
            var refused: [CleanupItemResult] = []
            for c in selected {
                let identity = try? await system.observe(c.target, journal: Self.cleanupJournal).get()
                do throws(CleanupApprovalError) {
                    guard let identity, let shown = reviewed[c.target.key] else { throw CleanupApprovalError.identityMismatch }
                    let a = try book.grant(c, planID: planID, reviewed: shown, identity: identity, surface: .appConfirmation)
                    work.append(CleanupWorkItem(candidate: c, approval: a))
                } catch {
                    let now = Date()
                    refused.append(CleanupItemResult(
                        approvalID: "none-" + UUID().uuidString.lowercased(), operation: c.operation ?? .deleteBuildProducts,
                        target: c.target, label: c.label, location: c.location, outcome: .refused, failures: [],
                        errorCode: error.rawValue, estimatedBytes: c.reclaimableUpperBytes, freeBytesBefore: nil,
                        freeBytesAfter: nil, startedAt: now, finishedAt: now))
                }
            }
            let executor = CleanupExecutor(system: system, coordination: coordination, approvals: book, journal: Self.cleanupJournal)
            let report = await executor.run(work, planID: planID) { @Sendable in
                let service = await coordination.service()
                return await MainActor.run { self.currentCleanupConditions(service) }
            }
            let results = refused + report.results
            self.cleanupPendingFinishes += report.pendingFinishes
            self.cleanupResults = results
            self.adviceFacts.storage = nil
            self.cleanupExecuting = false
            self.cleanupSelection = []
        } then: {
            self.reconcileCleanupOperations()
        }
    }

    func cancelCleanup() { cleanupSequence.cancelCleaning() }

    /// Retries unacknowledged completion reports and reconciles uncertain operations from the observed host
    /// state (M7-B.1). Standard mode only; never deletes, never retries an operation.
    func reconcileCleanupOperations() {
        // A daemon older than protocol v5 refuses `cleanup.list` locally: nothing to reconcile there. Never while
        // this instance is executing a cleanup (its own operation is reported by the executor, M7-B.2).
        guard !isDemo, !Showcase.isActive else { return }
        let coordination = cleanupCoordination()
        cleanupSequence.recover {
            let pending = self.cleanupPendingFinishes
            defer { self.loadCleanupHistory() }
            guard self.daemonObserved else { return }
            let (summary, stillPending) = await CleanupReconciler.run(system: Self.cleanupSystem(), coordination: coordination,
                                                                       pending: pending, journal: Self.cleanupJournal)
            self.cleanupPendingFinishes = stillPending
            guard let summary, !self.isDemo else { return }
            self.cleanupUnresolved = summary.remaining
            self.cleanupAttention = summary.attention
            self.cleanupLedgerUnavailable = summary.ledgerUnavailable
            // What is left of a known deletion has its own card, with the control to delete it.
            let offered = Set(Self.cleanupJournal.all().records.filter(\.hasLeftover).map { $0.token + ".removing" })
            let kept = summary.preservedLocations.filter { !offered.contains(($0 as NSString).lastPathComponent) }
            self.cleanupPreserved = Array(Set(self.cleanupPreserved + kept)).sorted()
        }
    }

    /// Finished operations and what they left, from the durable records.
    func loadCleanupHistory() {
        guard !Showcase.isActive else { return }
        let journal = Self.cleanupJournal
        Task {
            let (all, left, unrecognized) = await Task.detached(priority: .utility) {
                let all = journal.all()
                let system = Self.cleanupSystem()
                var left: [CleanupCandidate] = []
                var unrecognized: [String] = []
                for r in all.records {
                    guard r.hasLeftover else { continue }
                    switch journal.original(r.id).flatMap({ system.observeLeftover(r.id, original: $0) }) {
                    case .success(let id): if let c = CleanupCandidate.leftover(of: r, id, at: Date()) { left.append(c) }
                    case .failure(.identityChanged), .failure(.unexpectedContent), .failure(.manifestMissing), .failure(.manifestInvalid):
                        unrecognized.append(StorageRoot.derivedData.displayLocation + "/.loadvian-cleanup/" + r.id + ".removing")
                    case .failure: break
                    }
                }
                return (all, left, unrecognized)
            }.value
            self.cleanupHistory = all.records.compactMap(\.result)
            self.cleanupHistoryUnreadable = all.unreadable
            self.cleanupLeftovers = left
            self.cleanupUnrecognized = unrecognized
        }
    }

    /// What retention could remove now; the user sees it before anything happens (D-292).
    func planCleanupRetention(_ scope: CleanupRetentionPlan.Scope) async -> CleanupRetentionPlan? {
        cleanupRetentionMessage = nil
        guard cleanupExecutionEnabled, !cleanupSequence.isCleaning else { return nil }
        switch await CleanupPruner.plan(scope, journal: Self.cleanupJournal, coordination: cleanupCoordination(), resolver: Self.cleanupResolver) {
        case .success(let p) where p.items.isEmpty: cleanupRetentionMessage = L("cleanup.retention.nothing")
        case .success(let p): return p
        case .failure(let e): cleanupRetentionMessage = L("cleanup.retention.problem.\(e.rawValue)")
        }
        return nil
    }

    func pruneCleanupRecords(_ approved: CleanupRetentionPlan) {
        guard cleanupExecutionEnabled, !cleanupSequence.isCleaning else { return }
        let coordination = cleanupCoordination()
        Task {
            switch await CleanupPruner.run(approved, journal: Self.cleanupJournal, coordination: coordination, resolver: Self.cleanupResolver) {
            case .success(let r):
                self.cleanupRetentionMessage = r.failed > 0 ? L("cleanup.retention.partial", Fmt.count(r.failed)) : L("cleanup.retention.done", Fmt.diskBytes(r.bytes))
            case .failure(let e): self.cleanupRetentionMessage = L("cleanup.retention.problem.\(e.rawValue)")
            }
            self.loadCleanupHistory()
        }
    }

    /// Explicit user release of an uncertain operation after reviewing it in the app (trusted surface only). Never while
    /// this app runs a cleanup: the hold protects that operation (TD-M7B-01).
    func acknowledgeCleanupOperation(_ id: String) {
        guard !isDemo, let op = cleanupUnresolved.first(where: { $0.id == id }) else { return }
        let coordination = cleanupCoordination()
        cleanupSequence.recover {
            switch await CleanupReconciler.acknowledge(op, coordination: coordination) {
            case .success: self.cleanupUnresolved.removeAll { $0.id == id }
            case .failure(let r) where r.code == .cleanupOwnerActive: self.cleanupAttention[id] = "owner_active"
            case .failure: break
            }
            self.reconcileCleanupOperations()
        }
    }
}
