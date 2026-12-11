import Foundation
import SRMAppCore
import SRMCLI
import IPCKit
import SRMCore
import StorageKit

/// Sub-views of the single AI Workspace destination (M8-E, D-191).
enum AIWorkspaceTab: String, CaseIterable, Identifiable, Hashable {
    case overview, providers, growth, projects, cleanup, compatibility
    var id: String { rawValue }
    var titleKey: String { "ai.tab.\(rawValue)" }
}

/// Forwards traversal progress to the main actor at most every 0.4 s (no high-frequency UI refresh).
final class AIProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var last: UInt64 = 0
    private let deliver: @Sendable (ScanProgress) -> Void

    init(deliver: @escaping @Sendable (ScanProgress) -> Void) { self.deliver = deliver }

    func report(_ p: ScanProgress) {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let send = lock.withLock { () -> Bool in
            guard now &- last >= 400_000_000 else { return false }
            last = now
            return true
        }
        if send { deliver(p) }
    }
}

// M8-E: AI Workspace state transitions. Every traversal is explicitly user-initiated, runs detached at
// utility priority through the shared detailed-scan admission (D-190) and can be cancelled; nothing starts
// on launch, on view appearance or on tab switches. History is touched only in the isolated development
// namespace; the production store is never opened (D-193).
extension AppModel {
    var aiHistoryAvailability: AIHistoryAvailability {
        AIHistoryFeatureGate.availability(demo: isDemo, socketPath: socketPath)
    }

    /// The report currently shown: the last scan, else discovery only (no measurements).
    var aiShownReport: AIStorageReport? { aiResult?.report ?? aiDiscovery }

    /// Provider discovery: bundle metadata and `lstat` of known roots, no traversal. Cheap enough for the
    /// first appearance of the page; never repeated automatically afterwards.
    func discoverAIProviders(force: Bool = false) {
        guard !isDemo, !aiPhase.isRunning, force || aiDiscovery == nil else { return }
        aiPhase = .discovering
        let families = aiProviderFilter
        Task {
            let report = await Task.detached(priority: .utility) {
                AIWorkspaceService.discover(.live(runner: ProcessCommandRunner()), families: families, now: Date())
            }.value
            self.aiDiscovery = report
            if self.aiPhase == .discovering { self.aiPhase = self.aiResult == nil ? .idle : AIScanPhase.outcome(self.aiResult!.report) }
        }
    }

    /// One bounded, cancellable metadata scan at the selected threshold. Refusals (busy, pressure) are final
    /// for this request: never retried automatically.
    func startAIScan() {
        guard !isDemo, !aiPhase.isRunning else { return }
        if let gate = DeviceMeasurementGate.refusal(isDemo: isDemo, hostCondition: hostCondition,
                                                    policyConstrained: policy?.constrained), gate != .demo {
            let denial = AIResourceDenial.classify(memoryPressure: menuBarPressure, hostCondition: hostCondition)
            aiProblem = DiagnosticError(code: .unsafeConditions, message: "AI scan not started",
                                        context: ["gate": gate.rawValue, AIResourceDenial.contextKey: denial.rawValue])
            aiPhase = .pressureDenied
            return
        }
        let generation = aiGeneration.next()
        aiPhase = .scanning
        aiProblem = nil
        aiProgress = nil
        aiSaveStatus = nil
        let families = aiProviderFilter
        let threshold = aiThresholdDays
        let availability = aiHistoryAvailability
        let relay = AIProgressRelay { p in Task { @MainActor in
            if self.aiGeneration.isCurrent(generation), self.aiPhase == .scanning { self.aiProgress = p }
        } }
        aiScanTask = Task {
            let inner = Task.detached(priority: .utility) { () -> Result<AIWorkspaceScanResult, DiagnosticError> in
                // Registered projects feed attribution where history is available (service or isolated namespace).
                var projects: [AIRegisteredProject]?
                if let history = availability.history, case .success(let p) = history.projects() { projects = p }
                return await AIWorkspaceService.scan(.live(runner: ProcessCommandRunner()), families: families,
                                                     thresholdDays: threshold, projects: projects,
                                                     progress: { relay.report($0) })
            }
            let r = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            // A newer scan or a reset owns the state now: a stale result never overwrites it.
            guard self.aiGeneration.isCurrent(generation) else { return }
            self.aiScanTask = nil
            switch r {
            case .success(let result):
                self.aiResult = result
                self.aiDiscovery = result.report
                self.aiPhase = AIScanPhase.outcome(result.report)
            case .failure(let e):
                self.aiProblem = e
                self.aiPhase = AIScanPhase.refusal(e)
            }
        }
    }

    /// Cooperative cancellation: the traversal stops at its next check and reports `cancelled`.
    func cancelAIScan() { aiScanTask?.cancel() }

    // MARK: History (the service in production; an isolated namespace in development, D-204)

    func loadAIHistory() {
        guard let history = aiHistoryAvailability.history, !aiHistoryBusy else { return }
        aiHistoryBusy = true
        Task {
            let r = await Task.detached(priority: .utility) { history.load() }.value
            self.aiHistoryBusy = false
            switch r {
            case .success(let h): self.aiHistory = h; self.aiHistoryProblem = nil
            case .failure(let e): self.aiHistory = nil; self.aiHistoryProblem = e
            }
        }
    }

    /// Explicit save of the last scan's aggregate snapshots (brief §11).
    func saveAISnapshot() {
        guard let history = aiHistoryAvailability.history, let result = aiResult, !aiHistoryBusy,
              aiSaveStatus?.saved != true else { return }
        aiHistoryBusy = true
        Task {
            let id = "scan_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(20)
            let r = await Task.detached(priority: .utility) {
                history.save(result, scanID: String(id))
            }.value
            self.aiHistoryBusy = false
            switch r {
            case .success(let s): self.aiSaveStatus = s
            case .failure(let e): self.aiHistoryProblem = e
            }
            self.loadAIHistory()
        }
    }

    func registerAIProject(name: String, root: String, provider: AIProviderFamily?) {
        historyMutation { $0.register(name: name, root: root, provider: provider).map { _ in () } }
    }

    func unregisterAIProject(_ id: String) {
        historyMutation { $0.unregister(id: id) }
    }

    /// Deletes Loadvian's own measurement history only; called from an explicit confirmation dialog.
    func resetAIHistory() {
        historyMutation { $0.reset().map { _ in () } }
    }

    private func historyMutation(_ body: @escaping @Sendable (AIWorkspaceHistory) -> Result<Void, DiagnosticError>) {
        guard let history = aiHistoryAvailability.history, !aiHistoryBusy else { return }
        aiHistoryBusy = true
        Task {
            let r = await Task.detached(priority: .utility) { body(history) }.value
            self.aiHistoryBusy = false
            if case .failure(let e) = r { self.aiHistoryProblem = e } else { self.aiHistoryProblem = nil }
            self.loadAIHistory()
        }
    }
}
