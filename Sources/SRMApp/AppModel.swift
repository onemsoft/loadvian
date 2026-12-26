import AdvisorKit
import AppKit
import Foundation
import HostIntelKit
import IPCKit
import LeaseKit
import Observation
import PolicyKit
import ProviderKit
import SimulatorKit
import SRMAppCore
import SRMCLI
import SRMCore
import StorageKit

/// Messages about daemon lifecycle actions, rendered by the views.
enum LaunchMessage: Hashable {
    case executableNotFound
    case directoryRejected
    case spawnFailed
    case exited(DaemonTarget, DaemonExit)
    case stopTimedOut
}

/// The single shared model: one host sampler, one daemon poller, one set of snapshots that every
/// view reads (no per-view polling). All blocking work runs off the main actor; every loop is
/// bounded, cancellable and slows down when no window is visible.
@MainActor
@Observable
final class AppModel {
    /// The one model of the process: the main window, the menu bar extra, settings and the
    /// notification delegate all read this instance (no duplicate collectors or pollers).
    static let shared = AppModel()

    // MARK: Preferences and navigation

    var preferences: AppPreferences {
        didSet {
            preferences.save()
            if preferences.language != oldValue.language { applyLanguage() }
            if preferences.appearance != oldValue.appearance { applyAppearance() }
            if preferences.refreshInterval != oldValue.refreshInterval { restartLoops() }
            if preferences.notifications != oldValue.notifications { notificationsChanged(from: oldValue.notifications) }
        }
    }
    private(set) var languageCode = "en"
    var selection: Destination = .overview {
        didSet { updateAttributionLoop() }
    }
    /// True while the main window is on screen or the menu bar panel is open (foreground cadence).
    private(set) var isVisible = true
    private var windowVisible = true
    /// False between closing the main window and opening it again. SwiftUI keeps a closed window with all its views, and each new
    /// value lays them out again although nobody sees them (TD-4020): `RootView` drops its content instead.
    private(set) var windowOpen = true
    private(set) var panelOpen = false
    /// Opens (or brings forward) the main window; provided by a SwiftUI view's `openWindow`.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    // MARK: Menu bar (derived; assigned only when changed so the status item redraws rarely)

    private(set) var menuBarLevel: MenuBarLevel = .unavailable
    private(set) var hostCondition: HostCondition = .unavailable
    private(set) var menuBarMemoryPercent: Int?
    private(set) var menuBarCPUPercent: Int?
    private(set) var menuBarPressure: MemoryPressureState?

    // MARK: Notifications

    let notifier = NotificationService()
    private var notificationEngine = NotificationEngine()

    // MARK: Daemon

    private(set) var target: DaemonTarget = .standard
    private(set) var connection: DaemonConnectionState = .idle
    private(set) var daemonStatus: DaemonStatusResult?
    private(set) var pool: PoolListResult?
    private(set) var sessions: [SessionRecord] = []
    private(set) var leases: [LeaseRecord] = []
    private(set) var policy: PolicyStatusResult?
    private(set) var workloads: WorkloadsListResult?
    /// M4-B: production activation and approvals (protocol v4).
    private(set) var production: ProductionStatusResult?
    private(set) var approvals: [ApprovalRecord] = []
    private(set) var approvalMessage: String?
    private(set) var deciding = false
    private(set) var daemonObservedAt: Date?
    /// Only the answers of the last poll. The lists above keep their last value when one request fails; decisions must not.
    private(set) var coordinationFacts: AdvisorCoordination?
    private(set) var lastPollSucceeded = false
    private(set) var launchedStandard: LaunchedDaemon?
    private(set) var launchedDemo: LaunchedDaemon?
    private(set) var launchMessage: LaunchMessage?
    private(set) var startingDaemon = false
    let demoPaths = DemoPaths.standard()
    private(set) var demoCondition: DemoFixtures.Condition = .normal
    private(set) var demoScenarioRunning = false
    private(set) var demoSubmitted = 0

    // MARK: Host observation

    private(set) var environment: HostEnvironment?
    private(set) var reading: HostReading?
    private(set) var history = RingBuffer<HostHistoryPoint>(capacity: 300)
    private(set) var volume: VolumeReading?
    private(set) var attribution: AttributionScan?
    private(set) var simulatorLoads = SimulatorLoadHistory()
    private(set) var appLoads = AppLoadHistory()
    private(set) var attributionUnavailable = false

    // MARK: Simulators and storage (on demand)

    private(set) var simulators: SimulatorInventory?
    private(set) var simulatorsError: DiagnosticError?
    private(set) var simulatorsLoading = false
    private(set) var simulatorsAt: Date?
    private(set) var provider: ProviderStatus?
    /// M9: simulator optimization (one running operation per app).
    let optimization = OptimizationModel(service: AppModel.optimizationService())
    private(set) var storage: StorageInventory?
    private(set) var storageErrors: [DiagnosticError] = []
    private(set) var storageLoading = false

    // MARK: M7-A simulator browser (D-134, D-135)

    /// Persisted filter, runtime/device-type filter and sort (search text is transient).
    var simulatorQuery = SimulatorQuery.load() {
        didSet { if simulatorQuery != oldValue { simulatorQuery.save() } }
    }
    var simulatorSearch = ""
    /// Cached per-device storage from the last on-demand scan (persisted; never refreshed automatically).
    private(set) var deviceStorage: DeviceStorageCache? = Showcase.isActive ? nil : DeviceStorageCache.load()
    private(set) var deviceStorageMeasuring = false
    private(set) var deviceStorageProblem: DiagnosticError?
    /// Last run's statistics (duration, entries), for diagnostics only.
    private(set) var lastDeviceStorageScan: SRMCommandLine.DeviceStorageScan?
    @ObservationIgnored private var deviceStorageTask: Task<Void, Never>?

    // M7-C installed applications (D-144, D-146): lazy, on demand, in memory only.
    /// Lightweight app presence of every device and the separate device-set census.
    var appPresence: AppPresenceSnapshot?
    var appPresenceProbing = false
    var appInventories = AppInventoryCache()
    /// UDID whose metadata is being read, or whose sizes are being measured.
    var appInventoryLoading: String?
    var appInventoryMeasuring: String?
    var appInventoryProblem: (udid: String, gate: AppInventoryGate?, error: DiagnosticError?)?
    @ObservationIgnored var appInventoryTask: Task<Void, Never>?

    // M7-B: developer storage scan, cleanup review, pins and limited execution.
    /// Last on-demand detailed scan (persisted in Caches; never refreshed automatically).
    var developerStorage: StorageInventory? = AppModel.cleanupTestHome == nil && !Showcase.isActive ? StorageScanCache.load(StorageScanCache.url()) : nil
    /// TD-M7B-03: the last scan could not be kept for the next launch.
    var developerStorageNotSaved = false
    /// Fixed timestamp of the synthetic demo inventory (stable plan ids while the app runs).
    let demoStorageEpoch = Date()
    var developerStorageScanning = false
    var developerStorageProblem: DiagnosticError?
    @ObservationIgnored var developerStorageTask: Task<Void, Never>?
    // M8-E AI Workspace (AppModel+AIWorkspace.swift). Nothing here starts a traversal by itself.
    var aiTab: AIWorkspaceTab = .overview
    var aiDiscovery: AIStorageReport?
    var aiResult: AIWorkspaceScanResult?
    var aiPhase: AIScanPhase = .idle
    var aiProblem: DiagnosticError?
    var aiProgress: ScanProgress?
    var aiProviderFilter: Set<AIProviderFamily> = []
    var aiThresholdDays = AIWorkspaceService.defaultThresholdDays
    var aiReviewFilter = AIReviewFilter()
    var aiHistory: AIWorkspaceHistoryState?
    var aiHistoryProblem: DiagnosticError?
    var aiHistoryBusy = false
    var aiSaveStatus: AIHistorySaveStatus?
    @ObservationIgnored var aiScanTask: Task<Void, Never>?
    @ObservationIgnored var aiGeneration = AIScanGeneration()
    var pins = DevicePins.load() { didSet { pins.save() } }
    /// Selected cleanup candidate ids. Empty after a scan; only Smart Optimize fills it, with its own proposal (D-295).
    var cleanupSelection: Set<String> = []
    var smartChoice = SmartGoalChoice.recommended
    var smartCustomGigabytes = 15.0
    var smartOptimizeRequested = false
    var discoveryRequested = false
    var mapRequested = false
    var cleanupExecuting = false
    /// The item being cleaned, counted from 1.
    var cleanupProgress: (item: Int, of: Int, label: String)?
    /// Goal of the run that gave `cleanupResults`.
    var cleanupRunGoal: UInt64?
    var cleanupResults: [CleanupItemResult] = []
    var cleanupHistory: [OperationHistory.Entry] = []
    /// Records that could not be read (shown, never hidden).
    var cleanupHistoryUnreadable = 0
    var cleanupHistoryUnreadableFolders = 0
    /// What interrupted removals left; deleting it needs a new approval.
    var cleanupLeftovers: [CleanupCandidate] = []
    /// Staging folders that are not what the recorded operation left. Loadvian does not touch them.
    var cleanupUnrecognized: [String] = []
    var cleanupProblem: String?
    @ObservationIgnored let cleanupApprovals = CleanupApprovalBook()
    @ObservationIgnored let singleApprovals = SingleUseApprovals()
    /// What interrupted removals of build output left in projects (M21).
    var artifactLeftovers: [ArtifactLeftover] = []
    /// The open question of M21. The window shows it, not the row it came from: that row goes away with what is deleted, and the
    /// result would go with it.
    var approving: ApprovalTarget?
    /// M19: folders the user added, open apps, and totals of earlier scans.
    @ObservationIgnored let discovery = DiscoveryModel()
    @ObservationIgnored let storageMap = StorageMapModel()
    @ObservationIgnored let openApps = OpenAppsModel()
    var storageGrowth = Showcase.isActive ? StorageGrowth() : StorageGrowth.load(AppModel.growthURL)
    @ObservationIgnored let cleanupSequence = CleanupSequence()
    /// M7-B.1 (H1): identifies this app launch to the coordination service (ownership, with the process).
    @ObservationIgnored let cleanupAppInstanceID = "app-" + UUID().uuidString.lowercased()
    /// Completion reports the service has not acknowledged yet; retried on reconciliation (the hold stays).
    @ObservationIgnored var cleanupPendingFinishes: [CleanupPendingFinish] = []
    /// Started cleanup operations whose outcome is not established yet (they keep blocking).
    var cleanupUnresolved: [CleanupReservation] = []
    var cleanupRetentionMessage: String?
    /// M7-B.2: why an unresolved operation could not be reconciled (operation id → stable code).
    var cleanupAttention: [String: String] = [:]
    /// M7-B.2: the service could not read its stored cleanup operations (explicit recovery state).
    var cleanupLedgerUnavailable = false
    /// Objects Loadvian kept in its staging folder instead of deleting them.
    var cleanupPreserved: [String] = []
    var daemonTransport: DaemonTransport? { transport }

    // MARK: Recommendations (M11; see AppModel+Advisor.swift)

    var advice: AdvisorReport?
    @ObservationIgnored var adviceFacts = AdviceFactsCache()
    @ObservationIgnored var adviceAt = Date.distantPast
    @ObservationIgnored var storedMapAsked = false
    /// What a recommendation asked a page to open; the page clears it when it appears.
    var simulatorToShow: String?
    var cleanupReviewRequested = false

    // MARK: Shell (M13)

    /// The ⌘K panel: pages, simulators and harmless commands.
    var paletteOpen = false
    var welcomeOpen = false

    // MARK: Private

    private let sampler = LocalHostSampler()
    private let scanner = AttributionScanner()
    private var transport: DaemonTransport?
    private var hostTask: Task<Void, Never>?
    private var daemonTask: Task<Void, Never>?
    private var attributionTask: Task<Void, Never>?
    @ObservationIgnored private var attributionOften = false
    private var demoTask: Task<Void, Never>?
    private var scenario: DemoScenario?
    private var started = false

    init() {
        preferences = AppPreferences.load()
        applyLanguage()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        applyAppearance()
        #if DEBUG
        if Showcase.isActive { return ShowcaseDriver.start(self) }
        #endif
        let sampler = sampler
        Task {
            let env = await Task.detached(priority: .utility) { sampler.environment() }.value
            self.environment = env
        }
        restartLoops()
        refreshSimulators(force: true)
        if !UserDefaults.standard.bool(forKey: "loadvian.welcomeSeen") {
            UserDefaults.standard.set(true, forKey: "loadvian.welcomeSeen")
            welcomeOpen = true
        }
        // M5-C: opt-in only. startDaemon() probes the socket first and never starts a second authority.
        if preferences.startServiceOnLaunch, target == .standard {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if self.target == .standard, !self.connection.isConnected { self.startDaemon() }
            }
        }
    }

    func setVisible(_ visible: Bool) {
        windowVisible = visible
        updateVisibility()
    }

    func setWindowOpen(_ open: Bool) {
        if open != windowOpen { windowOpen = open }
    }

    func setPanelOpen(_ open: Bool) {
        panelOpen = open
        updateVisibility()
    }

    private func updateVisibility() {
        let visible = windowVisible || panelOpen
        guard visible != isVisible else { return }
        isVisible = visible
        restartLoops()
    }

    /// Navigates the main window to `destination`, opening and activating it if needed.
    func show(_ destination: Destination) {
        selection = destination
        setWindowOpen(true)
        NSApp.setActivationPolicy(.regular)
        openMainWindow?()
        NSApp.activate()
    }

    var cadence: RefreshCadence { .make(interval: preferences.refreshInterval, active: isVisible) }

    func restartLoops() {
        guard !Showcase.isActive else { return }
        startHostLoop()
        startDaemonLoop()
        updateAttributionLoop()
    }

    /// Ends app-owned activity. The demo daemon belongs to the app and is always stopped; a
    /// standard daemon the app started is stopped only if the preference says so; a daemon the app
    /// did not start is never touched.
    func shutdown() {
        hostTask?.cancel()
        daemonTask?.cancel()
        attributionTask?.cancel()
        demoTask?.cancel()
        launchedDemo?.terminate(waitSeconds: 3)
        if preferences.stopLaunchedDaemonOnQuit { launchedStandard?.terminate(waitSeconds: 3) }
    }

    // MARK: Appearance and language

    private func applyLanguage() {
        Loc.apply(preferences.language)
        languageCode = Loc.code
    }

    private func applyAppearance() {
        NSApp?.appearance = switch preferences.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Host loop

    private func startHostLoop() {
        hostTask?.cancel()
        let sampler = sampler
        hostTask = Task { [weak self] in
            var lastVolume = Date.distantPast
            while !Task.isCancelled {
                let needVolume = Date().timeIntervalSince(lastVolume) >= 30
                let (r, v) = await Task.detached(priority: .utility) {
                    (sampler.read(), needVolume ? sampler.volume() : nil)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.reading = r
                self.history.append(HostHistoryPoint(r))
                if let v {
                    self.volume = v
                    lastVolume = Date()
                }
                self.updateMenuBar()
                self.evaluateNotifications()
                self.refreshAdvice()
                // `simctl list` is a subprocess: refresh it at most once a minute, and only while
                // a visible page shows simulators (keeps the 120 s stale label honest).
                if self.isVisible, [.overview, .simulators, .recommendations].contains(self.selection),
                   Date().timeIntervalSince(self.simulatorsAt ?? .distantPast) >= 60 {
                    self.refreshSimulators()
                }
                try? await Task.sleep(for: .seconds(self.cadence.hostSampleSeconds))
            }
        }
    }

    var hostFreshness: DataFreshness {
        if Showcase.isActive { return reading == nil ? .unavailable : .live }
        return DataFreshness.evaluate(observedAt: reading?.collectedAt, now: Date(),
                               staleAfterSeconds: cadence.hostSampleSeconds * 3 + 2)
    }

    // MARK: Daemon loop

    var socketPath: String { target == .demo ? demoPaths.socketPath : Self.cleanupTestHome?.socketPath ?? SRMPaths.defaultSocketPath() }
    var isDemo: Bool { target == .demo }

    var daemonFreshness: DataFreshness {
        guard let at = daemonObservedAt else { return .unavailable }
        if lastPollSucceeded && connection.isConnected { return isDemo ? .demo : .live }
        return .stale(ageSeconds: Date().timeIntervalSince(at))
    }

    private func startDaemonLoop(initialDelay: Double = 0) {
        guard !Showcase.isActive else { return }
        daemonTask?.cancel()
        let transport = DaemonTransport(socketPath: socketPath)
        self.transport = transport
        daemonTask = Task { [weak self] in
            if initialDelay > 0 { try? await Task.sleep(for: .seconds(initialDelay)) }
            var backoff = ReconnectBackoff()
            while !Task.isCancelled {
                guard let self else { return }
                if case .idle = self.connection { self.connection = .connecting }
                let failure = await self.pollDaemon(transport)
                guard !Task.isCancelled else { return }
                let delay: Double
                if let failure {
                    delay = backoff.recordFailure()
                    self.connection = .failed(failure, retryIn: delay)
                    self.lastPollSucceeded = false
                } else {
                    backoff.reset()
                    delay = self.cadence.daemonPollSeconds
                }
                self.evaluateNotifications()
                try? await Task.sleep(for: .seconds(delay))
            }
            await transport.disconnect()
        }
    }

    /// One coalesced refresh of every daemon snapshot. Returns the failure that ended it, if any.
    private func pollDaemon(_ t: DaemonTransport) async -> DaemonCallFailure? {
        let negotiated: NegotiatedProtocol
        switch await t.connect() {
        case .success(let n): negotiated = n
        case .failure(let f): return f
        }
        switch await t.call(.daemonStatus, EmptyParams(), as: DaemonStatusResult.self) {
        case .success(let s):
            daemonStatus = s
            connection = .connected(negotiated, mode: s.mode)
        case .failure(let f): return f
        }
        var devices: [PoolDeviceView]?, active: [LeaseRecord]?, state: PolicyStatusResult?, work: WorkloadsListResult?, requests: Int?
        if case .success(let p) = await t.call(.poolList, EmptyParams(), as: PoolListResult.self) {
            pool = p
            devices = p.devices
        }
        if case .success(let s) = await t.call(.sessionsList, ListParams(limit: 100), as: SessionsListResult.self) {
            sessions = s.sessions
        }
        if case .success(let l) = await t.call(.leasesList, ListParams(limit: AdvisorCoordination.leasePage), as: LeasesListResult.self) {
            active = l.leases
            // The page holds ended leases too; a full one can hide an active lease.
            if l.leases.count >= AdvisorCoordination.leasePage {
                active = try? await t.call(.leasesList, ListParams(state: "active", limit: AdvisorCoordination.leasePage),
                                           as: LeasesListResult.self).get().leases
            }
            let shown = Set(l.leases.map(\.id))
            leases = l.leases + (active ?? []).filter { !shown.contains($0.id) }
        }
        if negotiated.supportsCoordination {
            if case .success(let p) = await t.call(.policyStatus, EmptyParams(), as: PolicyStatusResult.self) {
                policy = p
                state = p
                updateMenuBar()
            }
            if case .success(let w) = await t.call(.workloadsList, WorkloadsListParams(limit: AdvisorCoordination.workloadPage),
                                                   as: WorkloadsListResult.self) {
                work = w
                // Ended work can push older open work out of the page; the lists must still show it.
                var all = w
                if w.workloads.count >= AdvisorCoordination.workloadPage {
                    var shown = Set(w.workloads.map(\.id))
                    for s in [WorkloadState.queued, .admitted, .running] {
                        if case .success(let more) = await t.call(.workloadsList, WorkloadsListParams(state: s.rawValue, limit: AdvisorCoordination.workloadPage),
                                                                  as: WorkloadsListResult.self) {
                            all.workloads += more.workloads.filter { shown.insert($0.id).inserted }
                        }
                    }
                }
                workloads = all
            }
        } else {
            policy = nil
            workloads = nil
        }
        if negotiated.supportsProduction {
            if case .success(let p) = await t.call(.productionStatus, EmptyParams(), as: ProductionStatusResult.self) {
                production = p
                requests = p.pendingApprovals
            }
            if case .success(let a) = await t.call(.approvalList, ApprovalListParams(limit: 100), as: ApprovalListResult.self) {
                approvals = a.approvals
            }
        } else {
            production = nil
            approvals = []
        }
        let at = Date()
        coordinationFacts = daemonStatus.map {
            .make(at: at, mode: $0.mode, devices: devices, leases: active, policy: state, workloads: work, pendingApprovals: requests)
        }
        daemonObservedAt = at
        lastPollSucceeded = true
        return nil
    }

    func refreshNow() {
        startDaemonLoop()
        if selection == .simulators { refreshSimulators(force: true) }
    }

    /// Dry-run policy evaluation (creates nothing; available in every namespace).
    func evaluate(category: WorkloadCategory, project: String) async -> Result<PolicyEvaluateResult, DaemonCallFailure> {
        guard let transport else { return .failure(.notRunning) }
        return await transport.call(.policyEvaluate, PolicyEvaluateParams(category: category, project: project),
                                    as: PolicyEvaluateResult.self)
    }

    // MARK: Approvals (trusted surface: an explicit user action in this app)

    /// Decides a pending approval, or creates and decides a user-initiated one (activation,
    /// enrollment, quarantine release). The daemon verifies that this request comes from SRMApp.
    func decide(approvalId: String? = nil, request: ApprovalRequestParams? = nil, approve: Bool) {
        guard let transport, !deciding else { return }
        deciding = true
        approvalMessage = nil
        Task { @MainActor in
            let params = ApprovalDecideParams(approvalId: approvalId, request: request,
                                              decision: approve ? .approve : .deny, surface: .app)
            switch await transport.call(.approvalDecide, params, as: ApprovalResult.self) {
            case .success(let r):
                approvalMessage = L("approvals.result", r.approval.operation.rawValue, L("approval.state.\(r.approval.state.rawValue)"))
            case .failure(.protocolError(let body)):
                approvalMessage = ReasonText.lease(body.code)
            case .failure:
                approvalMessage = L("approvals.failed")
            }
            deciding = false
            startDaemonLoop()
        }
    }

    func userRequest(_ operation: ApprovalOperation, target: String, scope: ApprovalScope = ApprovalScope())
        -> ApprovalRequestParams {
        ApprovalRequestParams(requestId: "app-" + UUID().uuidString.lowercased(), operation: operation, target: target,
                              scope: scope)
    }

    private func clearDaemonData() {
        production = nil
        approvals = []
        daemonStatus = nil
        pool = nil
        sessions = []
        leases = []
        policy = nil
        workloads = nil
        daemonObservedAt = nil
        coordinationFacts = nil
        lastPollSucceeded = false
        connection = .idle
    }

    // MARK: Daemon lifecycle (explicit user action only)

    var launchedForTarget: LaunchedDaemon? { target == .demo ? launchedDemo : launchedStandard }

    /// Starts `loadviand` for the current target unless a daemon already answers on its socket.
    func startDaemon() {
        guard !Showcase.isActive else { return }
        guard !startingDaemon else { return }
        if connection.isConnected { return }
        if let l = launchedForTarget, l.isRunning { return }
        // With a cleanup test home the isolated service is started by hand; never one on the user's own state.
        guard isDemo || Self.cleanupTestHome == nil, let exe = DaemonLocator.locate() else {
            launchMessage = .executableNotFound
            return
        }
        startingDaemon = true
        launchMessage = nil
        let target = target
        let demo = demoPaths
        let condition = demoCondition
        Task {
            defer { self.startingDaemon = false }
            // Re-check on the socket right before spawning: never start a duplicate authority (the
            // daemon's instance lock refuses one anyway).
            let probe = DaemonTransport(socketPath: self.socketPath, timeoutMilliseconds: 1_000)
            if case .success = await probe.connect() {
                await probe.disconnect()
                self.startDaemonLoop()
                return
            }
            do throws(DaemonLaunchError) {
                if target == .demo { try DaemonLauncher.prepareDemo(demo, condition: condition) }
                let launched = try DaemonLauncher.launch(executable: exe, target: target, demo: demo,
                                                         appLogDirectory: DaemonLauncher.defaultLogDirectory()) { exit in
                    Task { @MainActor [weak self] in self?.daemonExited(target, exit) }
                }
                if target == .demo { self.launchedDemo = launched } else { self.launchedStandard = launched }
                self.startDaemonLoop(initialDelay: 0.4)
            } catch {
                self.launchMessage = switch error {
                case .executableNotFound: .executableNotFound
                case .directoryRejected: .directoryRejected
                case .spawnFailed: .spawnFailed
                }
            }
        }
    }

    /// Stops only a daemon this app started (SIGTERM, graceful shutdown).
    func stopLaunchedDaemon() {
        guard let l = launchedForTarget else { return }
        notificationEngine.resetCoordination()
        if target == .demo { stopScenario() }
        Task {
            let stopped = await Task.detached { l.terminate(waitSeconds: 3) }.value
            if !stopped { self.launchMessage = .stopTimedOut }
            self.startDaemonLoop(initialDelay: 0.2)
        }
    }

    private func daemonExited(_ target: DaemonTarget, _ exit: DaemonExit) {
        if target == .demo { launchedDemo = nil } else { launchedStandard = nil }
        if exit != .stopped { launchMessage = .exited(target, exit) }
        if target == self.target { startDaemonLoop(initialDelay: 0.2) }
    }

    // MARK: Demo mode (isolated test namespace, synthetic data only)

    func enterDemo() {
        guard !Showcase.isActive else { return }
        guard target != .demo else { return }
        // M7-B.1: no new cleanup item starts after the switch (an operation in progress finishes and reports).
        cleanupSequence.cancelCleaning()
        target = .demo
        notificationEngine.resetCoordination()
        clearDaemonData()
        launchMessage = nil
        startDaemon()
        startDaemonLoop(initialDelay: 0.4)
    }

    func exitDemo() {
        guard target == .demo else { return }
        stopScenario()
        let demo = launchedDemo
        launchedDemo = nil
        target = .standard
        notificationEngine.resetCoordination()
        clearDaemonData()
        Task {
            if let demo { _ = await Task.detached { demo.terminate(waitSeconds: 3) }.value }
            self.startDaemonLoop()
        }
    }

    func setDemoCondition(_ c: DemoFixtures.Condition) {
        demoCondition = c
        guard target == .demo else { return }
        try? DaemonLauncher.writeCondition(c, demoPaths)
    }

    func startScenario() {
        guard target == .demo, connection.negotiated?.hello.namespaceKind == .test, scenario == nil else { return }
        let s = DemoScenario(socketPath: demoPaths.socketPath)
        scenario = s
        demoScenarioRunning = true
        demoTask = Task { [weak self] in
            guard case .success = await s.begin() else {
                self?.stopScenario()
                return
            }
            while !Task.isCancelled {
                await s.tick()
                let n = await s.submitted
                self?.demoSubmitted = n
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stopScenario() {
        demoTask?.cancel()
        demoTask = nil
        if let s = scenario { Task { await s.end() } }
        scenario = nil
        demoScenarioRunning = false
    }

    // MARK: Process attribution (often while the Resources or Recommendations page is visible, otherwise once a minute, which is
    // enough to notice an app that keeps the processor busy; one look takes some hundredths of a second)

    private func updateAttributionLoop() {
        guard !Showcase.isActive else { return }
        let shouldRun = (selection == .resources || selection == .recommendations) && isVisible
        guard attributionTask == nil || attributionOften != shouldRun else { return }
        attributionTask?.cancel()
        attributionOften = shouldRun
        let scanner = scanner
        attributionTask = Task { [weak self] in
            if !shouldRun { try? await Task.sleep(for: .seconds(60)) }
            while !Task.isCancelled {
                guard let self else { return }
                let booted = Set(self.simulators?.devices.filter { $0.state == .booted }.map(\.udid) ?? [])
                let result = await scanner.scan(bootedUDIDs: booted)
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let s):
                    self.attribution = s
                    self.simulatorLoads.add(s)
                    self.appLoads.add(s)
                    self.attributionUnavailable = false
                case .failure:
                    self.attributionUnavailable = true
                }
                // Scan less often under memory pressure (same stretch as `loadvian resources watch`).
                let stretch: Double = switch self.reading?.pressure {
                case .warning?: 2
                case .critical?: 4
                default: 1
                }
                try? await Task.sleep(for: .seconds(shouldRun ? self.cadence.attributionSeconds * stretch : 60))
            }
        }
    }

    // MARK: Simulators (read-only `simctl list -j`)

    func refreshSimulators(force: Bool = false) {
        guard !Showcase.isActive else { return }
        guard !simulatorsLoading else { return }
        if !force, let at = simulatorsAt, Date().timeIntervalSince(at) < 20 { return }
        simulatorsLoading = true
        Task {
            let result = await Task.detached(priority: .utility) { () -> Result<SimulatorInventory, DiagnosticError> in
                let discovery = SimulatorDiscovery(runner: ProcessCommandRunner(), clock: SystemClock())
                do throws(DiagnosticError) { return .success(try await discovery.inventory()) } catch { return .failure(error) }
            }.value
            switch result {
            case .success(let inv):
                self.simulators = inv
                self.simulatorsError = nil
            case .failure(let e):
                self.simulatorsError = e
            }
            self.simulatorsAt = Date()
            self.simulatorsLoading = false
            if self.selection == .simulators { self.probeAppPresence(force: force) }
            if self.provider == nil {
                self.provider = await Task.detached(priority: .utility) {
                    await SimSlimProvider(runner: ProcessCommandRunner()).status(includeCatalog: false)
                }.value
            }
        }
    }

    /// Whether management and lease data come from a successful service poll.
    var daemonObserved: Bool { connection.isConnected && lastPollSucceeded }

    var simulatorRows: [SimulatorRow] {
        guard let inv = simulators else { return [] }
        return SimulatorBrowser.rows(inventory: inv, pool: pool?.devices ?? [], daemonObserved: daemonObserved,
                                     leases: leases, sessions: sessions, cache: deviceStorage, now: Date(),
                                     appPresence: appPresence?.devices ?? [:])
    }

    /// Opens the Simulators page data: simctl inventory (20 s debounce) and, once, the lightweight
    /// storage summary for runtime image sizes. Never a detailed scan.
    func openSimulators() {
        refreshSimulators()
        if simulators != nil { probeAppPresence(force: false) }
        if storage == nil { refreshStorage() }
    }

    /// One bounded, cancellable per-device scan of the simulator device set (D-135). Never in demo mode;
    /// refused while memory pressure is not normal or the host is constrained. Devices completed before a
    /// stop or cancellation keep their measurement; incomplete devices never replace an earlier complete one.
    func measureDeviceStorage() {
        guard !Showcase.isActive else { return }
        guard !deviceStorageMeasuring, appInventoryMeasuring == nil else { return }
        if let gate = DeviceMeasurementGate.refusal(isDemo: isDemo, hostCondition: hostCondition,
                                                    policyConstrained: policy?.constrained) {
            deviceStorageProblem = DiagnosticError(code: gate == .demo ? .operationDisabled : .unsafeConditions,
                                                   message: "device measurement not started", context: ["gate": gate.rawValue])
            return
        }
        deviceStorageMeasuring = true
        deviceStorageProblem = nil
        deviceStorageTask = Task {
            let inner = Task.detached(priority: .utility) {
                await SRMCommandLine.measureDeviceStorage(.live(runner: ProcessCommandRunner()), CLIDependencies.live())
            }
            let result = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            self.deviceStorageMeasuring = false
            self.deviceStorageTask = nil
            self.lastDeviceStorageScan = result
            if let refusal = result.refusal {
                self.deviceStorageProblem = refusal
                return
            }
            if !result.measurements.isEmpty || result.stopReason == nil {
                let cache = (self.deviceStorage ?? .empty(at: Date()))
                    .merging(result.measurements, at: Date(), stopReason: result.stopReason?.rawValue)
                self.deviceStorage = cache
                cache.save()
            }
            if let stop = result.stopReason {
                self.deviceStorageProblem = stop == .cancelled
                    ? DiagnosticError(code: .commandCancelled, message: "measurement cancelled")
                    : DiagnosticError(code: .partialData, message: "scan stopped early", context: ["reason": stop.rawValue])
            }
        }
    }

    func cancelDeviceStorageMeasurement() {
        deviceStorageTask?.cancel()
    }

    var bootedSimulatorCount: Int? { simulators.map { $0.devices.filter { $0.state == .booted }.count } }

    // MARK: Storage (lightweight summary only; never a detailed scan)

    func refreshStorage() {
        guard !Showcase.isActive else { return }
        guard !storageLoading else { return }
        storageLoading = true
        Task {
            let result = await Task.detached(priority: .utility) {
                let deps = CLIDependencies.live()
                return await SRMCommandLine.observeStorageSummary(.live(runner: ProcessCommandRunner()), deps)
            }.value
            self.storage = result.inventory
            self.storageErrors = result.errors
            self.storageLoading = false
        }
    }

    // MARK: Derived

    private var isUnreachable: Bool {
        switch connection {
        case .notRunning, .unreachable: true
        default: false
        }
    }

    /// Counts for the menu bar panel; nil without a successful poll (never shown as zero).
    var coordinationSummary: CoordinationSummary? {
        guard connection.isConnected, daemonObservedAt != nil else { return nil }
        var s = CoordinationSummary.make(workloads: workloads?.workloads ?? [], leases: leases, approvals: approvals,
                                         devices: pool?.devices ?? [])
        if pool == nil { s.quarantinedDevices = nil }
        s.activeWorkloads = coordinationFacts?.activeWorkloads
        s.waitingWorkloads = coordinationFacts?.queuedWorkloads
        s.pendingApprovals = coordinationFacts?.pendingApprovals
        return s
    }

    // MARK: Menu bar and notifications (M4-C)

    private func updateMenuBar() {
        let fresh = hostFreshness == .live
        let condition = MenuBarStatus.condition(reading: reading, hostFresh: fresh, volume: volume,
                                                policyConstrained: connection.isConnected ? policy?.constrained : nil,
                                                thresholds: policy?.configuration ?? .standard)
        if condition != hostCondition { hostCondition = condition }
        let level = condition.level
        if level != menuBarLevel { menuBarLevel = level }
        let mem = fresh ? MenuBarStatus.memoryPercent(reading).map { Int($0.rounded()) } : nil
        if mem != menuBarMemoryPercent { menuBarMemoryPercent = mem }
        let cpu = fresh ? reading?.cpuBusyPercent.map { Int($0.rounded()) } : nil
        if cpu != menuBarCPUPercent { menuBarCPUPercent = cpu }
        let p = fresh ? reading?.pressure : nil
        if p != menuBarPressure { menuBarPressure = p }
    }

    /// Feeds the shared observations to the notification state machine. Stale or unavailable
    /// values are passed as unknown, so they never count as a change or a recovery.
    private func evaluateNotifications() {
        let fresh = hostFreshness == .live
        let reachable: Bool? = connection.isConnected ? true : (isUnreachable ? false : nil)
        let coordination: CoordinationObservation? = (connection.isConnected && lastPollSucceeded)
            ? CoordinationObservation.from(workloads: workloads?.workloads ?? [], devices: pool?.devices ?? [],
                                           approvals: approvals)
            : nil
        let events = notificationEngine.observe(
            NotificationObservation(now: Date(), pressure: fresh ? reading?.pressure : nil, daemonReachable: reachable,
                                    coordination: coordination),
            settings: preferences.notifications)
        guard !events.isEmpty else { return }
        notifier.deliver(events, demo: isDemo)
    }

    private func notificationsChanged(from old: NotificationSettings) {
        if preferences.notifications.enabled && !old.enabled {
            Task { await notifier.requestAuthorization() }
        }
    }

    /// Managed-device availability by device id (from the daemon's pool view).
    var managedAvailability: [String: DeviceAvailability] {
        Dictionary((pool?.devices ?? []).map { ($0.device.id, $0.effectiveAvailability) }, uniquingKeysWith: { a, _ in a })
    }

    #if DEBUG
    /// Replaces every observation with synthetic data. Only for the showcase; no loop runs next to it.
    func applyShowcase(_ scene: ShowcaseScene) async {
        guard Showcase.isActive else { return }
        let d = await ShowcaseFactory.make(scene, now: Date())
        environment = d.environment
        history = RingBuffer(capacity: 300)
        d.history.forEach { history.append(HostHistoryPoint($0)) }
        reading = d.history.last
        volume = d.volume
        attribution = d.attribution
        connection = d.connection
        daemonStatus = d.status
        pool = d.pool
        sessions = d.sessions
        leases = d.leases
        policy = d.policy
        workloads = d.workloads
        production = d.production
        approvals = d.approvals
        lastPollSucceeded = d.status != nil
        daemonObservedAt = d.status == nil ? nil : Date()
        coordinationFacts = d.status.map {
            .make(at: Date(), mode: $0.mode, devices: d.pool?.devices, leases: d.leases, policy: d.policy, workloads: d.workloads, pendingApprovals: 1)
        }
        simulators = d.simulators
        simulatorsAt = d.simulators == nil ? nil : Date()
        provider = d.provider
        storage = d.storage
        developerStorage = d.storage
        ShowcaseFactory.m19(self)
        deviceStorage = d.deviceStorage
        appPresence = d.presence
        appInventories = AppInventoryCache()
        d.apps.forEach { appInventories.put($0) }
        optimization.showcase(d.optimization)
        aiDiscovery = d.ai?.report
        aiResult = d.ai
        aiPhase = d.ai.map { AIScanPhase.outcome($0.report) } ?? .idle
        aiHistory = d.aiHistory
        aiHistoryProblem = nil
        adviceFacts = AdviceFactsCache()
        updateMenuBar()
        advice = AdvisorEngine.evaluate(adviceInput())
    }
    #endif
}
