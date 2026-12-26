import AdvisorKit
import Foundation
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit

// M11 (D-259–D-263): feeds the advisor with what the app already holds. No collector, scan or poll of its own.

/// Reduced results of scans, kept until the scan or its context changes, so a refresh never walks an inventory again.
struct AdviceFactsCache {
    struct StorageKey: Equatable {
        var snapshot: String
        var context: CleanupReviewContext
    }

    struct AIKey: Equatable {
        var scanned: Date?
        var discovered: Date?
        var history: Date?
    }

    var storage: (key: StorageKey, facts: StorageFacts)?
    var ai: (key: AIKey, facts: AIFacts?)?
}

extension AppModel {
    static let adviceSeconds: TimeInterval = 5

    /// Called after a host reading; does nothing unless a page that shows recommendations is visible.
    func refreshAdvice(force: Bool = false) {
        guard isVisible, selection == .overview || selection == .recommendations,
              force || Date().timeIntervalSince(adviceAt) >= Self.adviceSeconds else { return }
        adviceAt = Date()
        loadStoredMap()
        let new = AdvisorEngine.evaluate(adviceInput())
        // The time alone redraws nothing.
        var same = advice
        same?.generatedAt = new.generatedAt
        if same != new { advice = new }
    }

    /// One small file, read once; a new look at the disk replaces it in `StorageMapModel`.
    private func loadStoredMap() {
        guard !storedMapAsked, !isDemo, !Showcase.isActive else { return }
        storedMapAsked = true
        Task {
            await storageMap.loadSaved(home: AppModel.cleanupResolver.homeDirectory)
            refreshAdvice(force: true)
        }
    }

    /// Opening the page completes cheap facts once: the installed AI tools (no traversal), saved history and past cleanups.
    func openRecommendations() {
        if !isDemo {
            if simulators == nil { refreshSimulators() }
            if storage == nil { refreshStorage() }
            if aiDiscovery == nil { discoverAIProviders() }
            if aiHistory == nil, aiHistoryProblem == nil { loadAIHistory() }
            if cleanupExecutionEnabled { loadCleanupHistory() }
        }
        refreshAdvice(force: true)
    }

    func open(_ action: RecommendedAction, subjects: [RecommendationSubject] = []) {
        let route = AdvisorRoute.make(action, subjects: subjects)
        if let tab = route.aiTab { aiTab = tab }
        simulatorToShow = route.simulator
        cleanupReviewRequested = route.opensCleanupReview
        (mapRequested, discoveryRequested) = (route.opensMap, route.opensProjects)
        show(route.page)
    }

    func adviceInput(now: Date = Date()) -> AdvisorInput {
        var i = AdvisorInput(now: now)
        i.demo = isDemo
        i.thresholds = policy?.configuration ?? .standard
        if let r = reading {
            let recent = history.elements.filter { $0.time <= r.collectedAt && r.collectedAt.timeIntervalSince($0.time) <= 60 }
            i.host = HostFacts(observedAt: r.collectedAt, pressure: r.pressure, swapUsedBytes: r.swapUsedBytes,
                               windowSeconds: recent.first.map { r.collectedAt.timeIntervalSince($0.time) } ?? 0,
                               swapOutBytesPerSecond: recent.compactMap(\.swapOutBytesPerSecond),
                               cpuBusyPercent: recent.compactMap { p in p.cpuUserPercent.flatMap { u in p.cpuSystemPercent.map { min(100, max(0, u + $0)) } } })
        }
        i.volume = volume.map { .make(at: $0.collectedAt, important: $0.importantUsageBytes, available: $0.availableBytes) }
        if daemonObserved { i.coordination = coordinationFacts }
        i.cleanupExecutable = cleanupExecutionEnabled
        i.runtimeRemovable = maintenanceOffer.runtimeRemoval
        if let inv = shownDeveloperStorage {
            let context = cleanupContext
            let key = AdviceFactsCache.StorageKey(snapshot: inv.snapshotID, context: context)
            if adviceFacts.storage?.key != key {
                adviceFacts.storage = (key, StorageFacts.make(inv, review: CleanupReviewBuilder.review(inv, context: context).withoutDeleted(cleanupResults)))
            }
            i.storage = adviceFacts.storage?.facts
        }
        // The demo shows nothing else of this Mac.
        guard !isDemo else { return i }
        i.processes = attribution.map(ProcessFacts.make)
        i.busyApps = appLoads.busy
        i.simulatorShutdown = maintenanceOffer.shutdown
        i.map = MapFacts.make(storageMap.saved)
        i.simulators = simulators.map {
            SimulatorFacts.make($0, pinned: pins.udids, optimization: optimization.statuses.mapValues(OptimizationFact.make),
                                unfinished: optimization.unfinished, loads: simulatorLoads.loads)
        }
        i.runtimes = (developerStorage ?? storage).map { RuntimeFacts.make($0.runtimes, at: $0.collectedAt.wallClock) }
        if let s = storage, let d = developerStorage, s.collectedAt.wallClock > d.collectedAt.wallClock {
            i.runtimes = RuntimeFacts.make(s.runtimes, at: s.collectedAt.wallClock)
        }
        i.optimizer = provider.map(OptimizerFacts.make)
        i.unfinishedCleanups = Set(cleanupLeftovers.map(\.id)).count + cleanupUnresolved.count
        let key = AdviceFactsCache.AIKey(scanned: aiResult?.completedAt, discovered: aiDiscovery?.generatedAt, history: aiHistory?.loadedAt)
        if adviceFacts.ai?.key != key {
            adviceFacts.ai = (key, AIFacts.make(report: aiShownReport, review: aiResult?.review, history: aiHistory?.summary))
        }
        i.ai = adviceFacts.ai?.facts
        return i
    }
}
