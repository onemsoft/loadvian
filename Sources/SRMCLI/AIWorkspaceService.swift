import Foundation
import IPCKit
import SRMCore
import StateStore
import StorageKit

// M8-E (D-189–D-196): one entry point for the native app over the existing M8-B/C/D engines. It adds no
// storage engine, no persistence authority and no execution path: discovery, the single bounded metadata
// traversal, the M8-D review and the non-executable preview are the same code the CLI runs, and history
// uses the same access as the CLI (M8-F.2A): the running service in production, or the offline,
// instance-locked `AIHistorySession` for an isolated development namespace.

/// Result of one user-initiated AI workspace scan: inventory, review and preview from the same traversal.
public struct AIWorkspaceScanResult: Sendable {
    public var report: AIStorageReport
    public var review: AICleanupReviewReport
    public var preview: AICleanupPlanPreview
    public var thresholdDays: Int
    public var families: Set<AIProviderFamily>
    public var startedAt: Date
    public var completedAt: Date
    public var budget: ScanBudget
}

public enum AIWorkspaceService {
    public static let defaultThresholdDays = SRMCommandLine.defaultReviewThresholdDays

    /// Provider discovery and compatibility only: bundle metadata and `lstat` of known roots, no traversal.
    public static func discover(_ env: StorageEnvironment, families: Set<AIProviderFamily>, now: Date) -> AIStorageReport {
        let ctx = SRMCommandLine.aiContext(env, families: families, now: now)
        return AIStorageReportBuilder.build(.init(
            now: now, families: families, discoveries: ctx.discoveries, overrides: ctx.overrides, roots: ctx.roots,
            scans: nil, refusal: "not requested", budget: ScanBudget()))
    }

    /// One bounded metadata traversal through the shared detailed-scan admission (D-190): the pressure gate,
    /// the in-process flag and the cross-process lock all apply. The exact age threshold is collected in the
    /// same traversal; a different threshold needs a new, explicitly started scan.
    public static func scan(_ env: StorageEnvironment, families: Set<AIProviderFamily>, thresholdDays: Int,
                            projects: [AIRegisteredProject]?, budget: ScanBudget = ScanBudget(),
                            now: @Sendable () -> Date = { Date() },
                            admission: ScanAdmission = .shared,
                            progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> Result<AIWorkspaceScanResult, DiagnosticError> {
        guard AIAgeThreshold.isValid(thresholdDays) else {
            return .failure(DiagnosticError(code: .usage, message: "threshold must be 1-3650 days"))
        }
        let started = now()
        let ctx = SRMCommandLine.aiContext(env, families: families, now: started)
        let scanner = AIStorageInventoryScanner(pressure: env.pressure, monotonicNanoseconds: env.monotonicNanoseconds,
                                                admission: admission)
        let scans: [AIRootScan]
        do {
            scans = try await scanner.scan(ctx.roots, budget: budget, progress: progress, ageReference: started,
                                           ageThresholdDays: thresholdDays)
        } catch {
            return .failure(error)
        }
        let excluded = await scanner.excludedNestedEntries
        let tableFull = await scanner.hardLinkTableFull
        let input = AIStorageReportBuilder.Input(
            now: started, families: families, discoveries: ctx.discoveries, overrides: ctx.overrides, roots: ctx.roots,
            scans: scans, refusal: nil, budget: budget, excludedNestedEntries: excluded, hardLinkTableFull: tableFull,
            ageReference: started, projects: projects)
        let report = AIStorageReportBuilder.build(input)
        let runtimes = AIRuntimeInventory.observe(homeDirectory: env.resolver.homeDirectory, discoveries: ctx.discoveries,
                                                  reference: started, thresholdDays: thresholdDays)
        // Repository rule catalog only; synthetic rules exist in tests alone.
        let rules = AICleanupRuleCatalog.repository
        let review = AICleanupReviewBuilder.review(.init(report: input, thresholdDays: thresholdDays, rules: rules,
                                                          runtimes: runtimes))
        let preview = AICleanupPlanner.plan(review, rules: rules, discoveries: ctx.discoveries)
        return .success(AIWorkspaceScanResult(report: report, review: review, preview: preview, thresholdDays: thresholdDays,
                                              families: families, startedAt: started, completedAt: max(now(), started),
                                              budget: budget))
    }

    /// Validates a project root for registration: `realpath`/`lstat` only, never listed or read.
    /// Same rules as the service (`AIProjectRootValidation`), for early feedback.
    public static func validatedProjectRoot(_ raw: String) -> Result<String, DiagnosticError> {
        switch AIProjectRootValidation.canonical(raw) {
        case .success(let c): return .success(c)
        case .failure(.notAbsolute): return .failure(DiagnosticError(code: .usage, message: "root must be an absolute path"))
        case .failure(.notADirectory): return .failure(DiagnosticError(code: .usage, message: "root must be an existing directory"))
        case .failure(.tooLong): return .failure(DiagnosticError(code: .usage, message: "root path is too long"))
        case .failure(.tooBroad):
            return .failure(DiagnosticError(code: .usage,
                                            message: "root is too broad (the file system root or the home folder or above)"))
        }
    }
}

/// Snapshot of the history store for presentation (aggregates only; bounded by retention).
public struct AIWorkspaceHistoryState: Sendable {
    public var snapshots: [AIProviderFamily: [AIFamilySnapshot]]
    /// Latest against previous comparable, 7-day and 30-day windows, per family.
    public var growth: [AIProviderFamily: [AIGrowthResult]]
    public var versionEvents: [AIVersionEvent]
    public var projects: [AIRegisteredProject]
    public var undecodableSnapshots: Int
    public var loadedAt: Date

    public init(snapshots: [AIProviderFamily: [AIFamilySnapshot]], growth: [AIProviderFamily: [AIGrowthResult]],
                versionEvents: [AIVersionEvent], projects: [AIRegisteredProject], undecodableSnapshots: Int, loadedAt: Date) {
        self.snapshots = snapshots
        self.growth = growth
        self.versionEvents = versionEvents
        self.projects = projects
        self.undecodableSnapshots = undecodableSnapshots
        self.loadedAt = loadedAt
    }

    /// Everything a reset deletes.
    public var savedMeasurements: Int { snapshots.values.reduce(undecodableSnapshots) { $0 + $1.count } }

    /// The same totals that the CLI and MCP get from the service.
    public var summary: AIHistorySummary {
        .make(snapshots: snapshots.values.flatMap { $0 }, projects: projects, undecodable: undecodableSnapshots)
    }
}

/// The app's access to the authoritative history store. Each call opens one access, does one bounded
/// operation and closes it again:
/// - `.service`: the running `loadviand` (protocol 6), which owns the production store (M8-F.2A, D-204);
/// - `.isolated`: an isolated test-namespace store held offline (instance lock) for development and tests.
/// The production store is never opened directly by the app.
public struct AIWorkspaceHistory: Sendable {
    public enum Backend: Sendable, Hashable {
        case service(socketPath: String)
        case isolated(stateDirectory: String)
    }

    public let backend: Backend
    public static let growthWindows = AIHistorySummary.growthWindows

    public init(stateDirectory: String) { backend = .isolated(stateDirectory: stateDirectory) }
    public init(socketPath: String) { backend = .service(socketPath: socketPath) }

    private func withSession<T>(now: Date, _ body: (any AIHistoryAccess) throws -> T) -> Result<T, DiagnosticError> {
        let opened: Result<any AIHistoryAccess, DiagnosticError>
        switch backend {
        case .isolated(let dir): opened = AIHistoryAccessFactory.open(testNamespace: true, stateDirectory: dir, socketPath: "", now: now)
        case .service(let socket): opened = AIHistoryAccessFactory.open(testNamespace: false, stateDirectory: nil, socketPath: socket, now: now)
        }
        switch opened {
        case .failure(let e): return .failure(e)
        case .success(let s):
            defer { s.close() }
            do { return .success(try body(s)) } catch let e as AIHistoryStoreError {
                return .failure(DiagnosticError(code: .usage, message: e.description))
            } catch let e as DiagnosticError {
                return .failure(e)
            } catch {
                return .failure(DiagnosticError(code: .internalError, message: "history store error"))
            }
        }
    }

    public func load(now: Date = Date()) -> Result<AIWorkspaceHistoryState, DiagnosticError> {
        withSession(now: now) { s in
            var snaps: [AIProviderFamily: [AIFamilySnapshot]] = [:]
            var growth: [AIProviderFamily: [AIGrowthResult]] = [:]
            var events: [AIVersionEvent] = []
            var bad = 0
            for f in AIProviderFamily.allCases {
                let (list, b) = try s.snapshots(family: f)
                bad += b
                snaps[f] = list
                growth[f] = Self.growthWindows.map { AIGrowthAnalyzer.growth(family: f, snapshots: list, windowDays: $0) }
                events += AIVersionTracker.events(list)
            }
            return AIWorkspaceHistoryState(snapshots: snaps, growth: growth,
                                           versionEvents: events.sorted { $0.at > $1.at }, projects: try s.registeredProjects(),
                                           undecodableSnapshots: bad, loadedAt: now)
        }
    }

    public func projects(now: Date = Date()) -> Result<[AIRegisteredProject], DiagnosticError> {
        withSession(now: now) { try $0.registeredProjects() }
    }

    /// Explicit save of one scan's aggregate family snapshots (bounded retention, one transaction).
    public func save(_ result: AIWorkspaceScanResult, scanID: String) -> Result<AIHistorySaveStatus, DiagnosticError> {
        withSession(now: result.completedAt) { s in
            let snaps = AISnapshotBuilder.snapshots(from: result.report, scanID: scanID, startedAt: result.startedAt,
                                                    completedAt: result.completedAt,
                                                    privateMeasured: result.budget.measurePrivateSize)
            let (ids, pruned) = try s.save(snaps, now: result.completedAt)
            let partial = snaps.filter { !$0.isComplete }.map(\.family.rawValue)
            return AIHistorySaveStatus(saved: true, snapshotIDs: ids, prunedSnapshots: pruned,
                                       detail: partial.isEmpty ? "aggregate snapshots saved"
                                           : "saved; partial families kept apart: " + partial.joined(separator: ", "))
        }
    }

    public func register(name: String, root: String, provider: AIProviderFamily?, now: Date = Date())
        -> Result<String, DiagnosticError> {
        if case .failure(let e) = AIWorkspaceService.validatedProjectRoot(root) { return .failure(e) }
        return withSession(now: now) { try $0.register(name: name, root: root, provider: provider, now: now).id }
    }

    /// Ends a registration only; no project or provider file is touched.
    public func unregister(id: String, now: Date = Date()) -> Result<Void, DiagnosticError> {
        withSession(now: now) { _ = try $0.unregister(id: id, now: now) }
    }

    /// Deletes Loadvian's own measurement history only (explicitly authorized by the caller).
    public func reset(now: Date = Date()) -> Result<Int, DiagnosticError> {
        withSession(now: now) { try $0.reset() }
    }
}
