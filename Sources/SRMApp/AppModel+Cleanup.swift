import Foundation
import IPCKit
import LeaseKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit

// M7-B: Storage dashboard scan, cleanup review and the limited, gated cleanup executor.
extension AppModel {
    static var cleanupHistoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Loadvian/app/cleanup-history.json")
    }

    /// Cleanup execution exists only in development builds launched with the development variable.
    var cleanupExecutionEnabled: Bool { CleanupFeatureGate.isEnabled(demo: isDemo) }

    /// One bounded, cancellable detailed scan of the allow-listed developer roots. Explicit user action only;
    /// never in demo mode; refused under constrained conditions (the scanner also refuses unless memory
    /// pressure is normal and stops when it changes).
    func scanDeveloperStorage() {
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
                await SRMCommandLine.scanDeveloperStorage(.live(runner: ProcessCommandRunner()), CLIDependencies.live())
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
            StorageScanCache.save(r.inventory, to: StorageScanCache.url())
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
        let observed = daemonObserved
        let leased = observed ? Set(leases.filter { $0.state == .active }.map(\.deviceId)) : nil
        let managed = observed ? Set((pool?.devices ?? []).map(\.device.id)) : nil
        let running = observed ? workloads.map { $0.workloads.filter { $0.state == .admitted || $0.state == .running }.count } : nil
        return CleanupReviewContext(pinnedDevices: pins.udids, leasedDevices: leased, managedDevices: managed,
                                    runningWorkloads: running ?? nil)
    }

    var cleanupReview: CleanupReview? {
        shownDeveloperStorage.map { CleanupReviewBuilder.review($0, context: cleanupContext) }
    }

    func togglePin(_ udid: String) {
        pins = pins.toggling(udid)
        cleanupSelection.remove(CleanupTarget.simulator(udid: udid).key)
    }

    /// Approves and runs the selected items. Called only from the explicit confirmation sheet; each item
    /// gets its own single-use approval bound to the plan, operation, exact identity and a 5-minute expiry.
    func executeCleanup(_ selected: [CleanupCandidate], planID: String) {
        guard cleanupExecutionEnabled, !cleanupExecuting, let transport = daemonTransport else {
            cleanupProblem = L("cleanup.exec.unavailable")
            return
        }
        cleanupExecuting = true
        cleanupProblem = nil
        cleanupResults = []
        let book = cleanupApprovals
        let pinned = pins.udids
        let gate = cleanupExecutionEnabled
        cleanupTask = Task {
            let system = LiveCleanupSystem()
            var work: [CleanupWorkItem] = []
            var refused: [CleanupItemResult] = []
            for c in selected {
                let identity: CleanupIdentity?
                switch c.target {
                case .derivedData(let d):
                    if case .success(let id) = system.observeDerivedData(d) { identity = id } else { identity = nil }
                case .simulator(let u):
                    if case .found(_, _, let name, let runtime) = await system.lookupSimulator(u) {
                        identity = .simulator(udid: u, name: name, runtimeIdentifier: runtime)
                    } else {
                        identity = nil
                    }
                case .item: identity = nil
                }
                do throws(CleanupApprovalError) {
                    guard let identity else { throw CleanupApprovalError.identityMismatch }
                    let a = try book.grant(c, planID: planID, identity: identity, surface: .appConfirmation, now: Date())
                    work.append(CleanupWorkItem(candidate: c, approval: a))
                } catch {
                    let now = Date()
                    refused.append(CleanupItemResult(
                        approvalID: "none-" + UUID().uuidString.lowercased(), operation: c.operation ?? .trashDerivedData,
                        target: c.target, label: c.label, location: c.location, outcome: .refused, failures: [],
                        errorCode: error.rawValue, estimatedBytes: c.reclaimableUpperBytes, freeBytesBefore: nil,
                        freeBytesAfter: nil, startedAt: now, finishedAt: now))
                }
            }
            let executor = CleanupExecutor(system: system, coordination: DaemonCleanupCoordination(transport: transport),
                                           approvals: book)
            let results = refused + (await executor.run(work, planID: planID, pinned: pinned, gateEnabled: gate))
            self.cleanupResults = results
            self.cleanupHistory = self.cleanupHistory.appending(results)
            try? self.cleanupHistory.save(to: Self.cleanupHistoryURL)
            self.cleanupExecuting = false
            self.cleanupSelection = []
            self.cleanupTask = nil
        }
    }

    func cancelCleanup() { cleanupTask?.cancel() }
}
