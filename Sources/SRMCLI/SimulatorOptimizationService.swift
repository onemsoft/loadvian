import CryptoKit
import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import SRMCore

// M9 (D-215–D-218, D-231): the one pipeline behind the app's Optimize sheet and `loadvian optimize`.
//
//   preview → explicit user approval → reserve → preview again under the hold (must be identical) → measure
//   → journal (previous state) → begin → stop the services, or restart → read the real state back → journal
//   → measure and read again → finish
//
// Services are stopped for the current start of the simulator only; no stored setting is ever written. The way back is a
// restart of the simulator, and it ends running apps, so it needs its own approval.
//
// The result is always what was read from the simulator, never what a command claimed. Nothing is retried automatically,
// and nothing changes without a hold of the running service. The approval is bound to the exact service catalog and to
// this start of the simulator. The hold ends only after the state was read back and durably recorded, never the other way
// round; every journal write happens under the hold of its operation and replaces only what that operation knows
// (D-220–D-222, D-228).
//
// The approval, the hold and every command are for one start of the simulator (D-235). `simctl` cannot be bound to a
// start, so the proof comes afterwards: a result counts only when the approved start is still running. Otherwise a
// command may have reached another start: the result is `uncertain`, and the record and the hold stay for `recover`.

/// Why something was refused. Stable codes; the CLI and the app render them.
public struct OptimizationRefusal: Error, Sendable, Hashable {
    public enum Code: String, Sendable, Hashable, CaseIterable {
        case providerFailed = "provider_failed"
        case deviceNotFound = "device_not_found"
        case deviceNotAvailable = "device_not_available"
        case deviceChanging = "device_changing"
        case runtimeUnsupported = "runtime_unsupported"
        case stateUnreadable = "state_unreadable"
        /// Only a running simulator has services to stop.
        case notRunning = "not_running"
        /// The new choice needs services that are stopped; only a restart brings them back.
        case restoreFirst = "restore_first"
        case journalUnreadable = "journal_unreadable"
        case journalFailed = "journal_failed"
        /// Loadvian stopped nothing here since the simulator's last start.
        case noRecordedState = "no_recorded_state"
        /// An operation was started, but its record is gone: what it changed is unknown.
        case journalMissing = "journal_missing"
        /// The record belongs to another catalog build, whose services may differ.
        case journalIncompatible = "journal_incompatible"
        case memoryPressure = "memory_pressure"
        case unknownCategory = "unknown_category"
        case alreadyInState = "already_in_state"
        case recoveryNeeded = "recovery_needed"
        case planChanged = "plan_changed"
        case serviceUnavailable = "service_unavailable"
        case serviceOutdated = "service_outdated"
        case serviceRefused = "service_refused"
        case untrustedSurface = "untrusted_surface"
        /// The service does not optimize simulators in this version (release gate, D-278).
        case notReleased = "not_released"
        case inventoryNotReady = "inventory_not_ready"
        case activeLease = "active_lease"
        case deviceInUse = "device_in_use"
        case activityUnknown = "activity_unknown"
        case anotherOperation = "another_operation"
        case operationStillRunning = "operation_still_running"

        /// Going back is a restart of the simulator: it does not need a possible optimization.
        public var preventsRestore: Bool {
            switch self {
            case .providerFailed, .journalIncompatible, .runtimeUnsupported, .notReleased: false
            default: true
            }
        }
    }

    public var code: Code
    public var detail: String?

    public init(_ code: Code, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }

    init(_ p: OptimizationToolProblem) {
        let code: Code = switch p {
        case .failed: .providerFailed
        case .unreadableState: .stateUnreadable
        }
        self.init(code, detail: p.rawValue)
    }
}

public enum OptimizationDeviceState: String, Codable, Sendable, Hashable, CaseIterable {
    /// Loadvian stopped nothing, and no service of the catalog is turned off in the settings.
    case standard
    /// Exactly what Loadvian applied.
    case optimized
    /// Loadvian's operation ended in between; restore or optimize again.
    case partial
    /// Loadvian optimized it, and it was shut down or restarted since: everything runs again.
    case reverted
    /// Loadvian optimized it and something else changed it since.
    case changed
    /// Services are turned off in the simulator's stored settings, but not by Loadvian.
    case external
    /// An operation is running now.
    case inProgress = "in_progress"
    /// An operation was interrupted; `recover` reads the real state and releases the hold.
    case needsRecovery = "needs_recovery"
    case unknown
}

public struct OptimizationStatus: Codable, Sendable, Hashable {
    public var udid: String
    public var name: String
    /// With its build, e.g. `iOS 26.5 (23F73)`.
    public var runtime: String
    public var deviceFamily: String?
    /// Optimizing was physically verified on exactly this system build and device family.
    public var runtimeVerified = false
    public var bootState: String
    public var state: OptimizationDeviceState
    public var profile: OptimizationProfile?
    /// Categories with at least one service that is stopped or turned off.
    public var affectedCategories: [String]
    public var disabledServices: Int?
    public var providerVersion: String?
    /// Why it cannot be optimized now (stable code), nil when a preview is possible.
    public var refusal: String?
    public var restorable: Bool
    public var memory: SimulatorFootprint?
    public var comparison: FootprintComparison?
    /// Why the last optimization has no before/after difference.
    public var comparisonObstacles: [FootprintComparison.Obstacle] = []
}

public struct OptimizationEffect: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var downside: String
    public var approxMemoryMB: Int?
    public var services: Int
}

/// What the user approves. `execute` recomputes it under the hold and refuses if anything differs.
public struct OptimizationPreview: Codable, Sendable, Hashable, Identifiable {
    /// Digest of everything below. The service records it with the hold, so the hold belongs to this content only.
    public var id: String
    public var operation: SimulatorOptimizationOperation
    public var udid: String
    public var name: String
    public var runtime: String
    public var deviceFamily: String
    public var booted: Bool
    public var profile: OptimizationProfile?
    public var keptCategories: [String]
    /// Functions that will not work after the operation.
    public var effects: [OptimizationEffect]
    /// Services stopped by Loadvian now / afterwards.
    public var current: [String]
    public var target: [String]
    /// The start of the simulator this applies to.
    public var session: SimulatorBootSession
    /// The service list that names the services.
    public var tool: OptimizationToolIdentity

    /// `plan-` and the first 192 bits of the SHA-256 over the content without the identifier.
    static func identifier(_ p: OptimizationPreview) -> String? {
        var content = p
        content.id = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(content) else { return nil }
        return "plan-" + SHA256.hash(data: data).prefix(24).map { String(format: "%02x", $0) }.joined()
    }
}

public struct OptimizationDowngradeCheck: Codable, Sendable, Hashable {
    /// An operation is running or was interrupted: `recover` first.
    public var unresolved: Set<String>
    /// A record that cannot be read.
    public var unreadable: Set<String>
    /// Still optimized: an older version can neither show nor restore this.
    public var changed: Set<String>

    public var isSafe: Bool { unresolved.isEmpty && unreadable.isEmpty && changed.isEmpty }
}

public enum OptimizationPhase: String, Codable, Sendable, Hashable, CaseIterable {
    case checking, measuringBefore = "measuring_before", applying, waitingForRestart = "waiting_for_restart", verifying, measuringAfter = "measuring_after"
}

public struct OptimizationReport: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable, CaseIterable {
        /// The wanted state was read back from the simulator and saved, and the service confirmed the end.
        case verified
        /// It failed, and the simulator is in its previous state.
        case notApplied = "not_applied"
        /// Neither the previous nor the wanted state.
        case partial
        /// The result could not be established, saved or confirmed; the simulator stays held until `recover`.
        case uncertain
    }

    /// Why the operation is `uncertain`.
    public enum Problem: String, Codable, Sendable, Hashable, CaseIterable {
        case commandInterrupted = "command_interrupted"
        /// The simulator was shut down or restarted by something else while commands were running.
        case sessionChanged = "session_changed"
        /// Restore only: the simulator was shut down and not started again in time, so nothing could be verified.
        case restartNotFinished = "restart_not_finished"
        case stateUnreadable = "state_unreadable"
        /// The state was read, but Loadvian's record of it could not be saved.
        case journalFailed = "journal_failed"
        /// The state was read and saved, but the service did not confirm the end of the operation.
        case endNotConfirmed = "end_not_confirmed"
    }

    public var operation: SimulatorOptimizationOperation
    public var udid: String
    public var outcome: Outcome
    public var before: SimulatorFootprint?
    public var after: SimulatorFootprint?
    public var comparison: FootprintComparison?
    /// Why there is no difference although the operation was verified.
    public var comparisonObstacles: [FootprintComparison.Obstacle] = []
    /// Stored settings that changed during the operation. Loadvian writes none, so something else did.
    public var foreignChanges = 0
    /// Restore: services that were loaded before and are not after the restart. Never above 0 when verified.
    public var unrestoredServices = 0
    /// The simulator is not running any more.
    public var bootStateChanged: Bool
    /// `recover` must run before the simulator can be used with Loadvian again. True exactly when `uncertain`.
    public var recoveryRequired: Bool
    public var problem: Problem?
}

public struct SimulatorOptimizationService: Sendable {
    public struct Timing: Sendable {
        public var readings = 5
        public var readingInterval = Duration.seconds(3)
        /// Memory settles, and a service that comes back by itself had time to.
        public var settle = Duration.seconds(45)
        /// `launchctl` answers before a slow service has ended (iOS 27.2, V-2505): how often it is read, a second apart, until
        /// all are gone.
        public var leaveReadings = 15
        /// How often the services are read after a restart until all are back.
        public var returnReadings = 20
        public init() {}
    }

    let tool: any SimulatorOptimizationTool
    let coordination: any OptimizationCoordinating
    let journal: any OptimizationJournaling
    let inventory: @Sendable () async -> SimulatorInventory?
    let pressure: @Sendable () -> MemoryPressureState
    let measure: @Sendable (_ udid: String, _ booted: Set<String>) -> SimulatorMemoryReading?
    let sleep: @Sendable (Duration) async -> Void
    let now: @Sendable () -> Date
    let timing: Timing

    public init(tool: any SimulatorOptimizationTool, coordination: any OptimizationCoordinating,
                journal: any OptimizationJournaling, inventory: @escaping @Sendable () async -> SimulatorInventory?,
                pressure: @escaping @Sendable () -> MemoryPressureState,
                measure: @escaping @Sendable (String, Set<String>) -> SimulatorMemoryReading?,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() }, timing: Timing = Timing()) {
        self.tool = tool
        self.coordination = coordination
        self.journal = journal
        self.inventory = inventory
        self.pressure = pressure
        self.measure = measure
        self.sleep = sleep
        self.now = now
        self.timing = timing
    }

    public static func live(_ deps: CLIDependencies, surface: ApprovalSurface, socketPath: String? = nil,
                            journal: FileOptimizationJournal = .live()) -> SimulatorOptimizationService {
        SimulatorOptimizationService(
            tool: SessionOptimizer(runner: deps.commandRunner, sessions: { udid in
                SimulatorFootprintReader.roots(udid: udid)?.map {
                    SimulatorBootSession(processID: $0.pid, startMicroseconds: $0.startMicroseconds)
                }
            }),
            coordination: DaemonOptimizationCoordination(socketPath: socketPath ?? deps.socketPath(), surface: surface),
            journal: journal,
            inventory: { try? await deps.inventory() },
            pressure: { deps.snapshot().memory.pressure.state },
            measure: { SimulatorFootprintReader.read(udid: $0, bootedUDIDs: $1) })
    }

    // MARK: - Reading

    private struct Device {
        var device: SimulatorDevice
        var runtimeName: String
        var platform: String?
        var family: String?
        var verified: Bool
        var booted: Bool { device.state == .booted }
        var allBooted: Set<String>
    }

    private func device(_ udid: String) async -> Result<Device, OptimizationRefusal> {
        guard let inv = await inventory() else { return .failure(OptimizationRefusal(.inventoryNotReady)) }
        let matches = inv.devices.filter { $0.udid == udid }
        guard matches.count == 1, let d = matches.first else { return .failure(OptimizationRefusal(.deviceNotFound)) }
        let runtime = inv.runtimes.first { $0.identifier == d.runtimeIdentifier }
        let family = inv.deviceTypes.first { $0.identifier == d.deviceTypeIdentifier }?.productFamily
        return .success(Device(
            device: d, runtimeName: (runtime?.name ?? d.runtimeIdentifier) + (runtime?.buildVersion.map { " (\($0))" } ?? ""),
            platform: runtime?.platform, family: family,
            verified: OptimizationCompatibility.isVerified(platform: runtime?.platform, version: runtime?.version, build: runtime?.buildVersion, deviceFamily: family),
            allBooted: Set(inv.devices.filter { $0.state == .booted }.map(\.udid))))
    }

    private func requireStable(_ d: Device, _ operation: SimulatorOptimizationOperation) -> OptimizationRefusal? {
        guard d.device.availability == .available else { return OptimizationRefusal(.deviceNotAvailable) }
        guard d.device.state == .booted || d.device.state == .shutdown else { return OptimizationRefusal(.deviceChanging) }
        // The way back stays open for what Loadvian stopped earlier: a restart is what the user can do as well.
        return d.verified || operation == .restore ? nil : OptimizationRefusal(.runtimeUnsupported)
    }

    public func catalog() async -> Result<OptimizationCatalog, OptimizationRefusal> {
        await tool.catalog().mapError(OptimizationRefusal.init)
    }

    /// Read-only. Never boots or changes a simulator.
    public func status(udid: String) async -> Result<OptimizationStatus, OptimizationRefusal> {
        let d: Device
        switch await device(udid) {
        case .success(let v): d = v
        case .failure(let e): return .failure(e)
        }
        let entry = journal.load(udid)
        var s = OptimizationStatus(udid: udid, name: d.device.name, runtime: d.runtimeName, bootState: d.device.state.rawValue,
                                   state: .unknown, profile: nil, affectedCategories: [], disabledServices: nil,
                                   providerVersion: nil, refusal: nil, restorable: false, memory: nil, comparison: nil)
        s.deviceFamily = d.family
        s.runtimeVerified = d.verified
        if d.booted { s.memory = reading(d).map { footprint([$0], expected: 1) } }
        if let r = entry.active {
            s.profile = r.profile
            s.comparison = FootprintComparison.compare(before: r.before, after: r.after)
            if r.state == .optimized { s.comparisonObstacles = FootprintComparison.obstacles(before: r.before, after: r.after) }
        }
        if let e = requireStable(d, .optimize) { s.refusal = e.code.rawValue }
        // An operation in the service decides first; without the service only the recorded state is known.
        switch await coordination.holds() {
        case .success(let holds):
            if let h = holds.first(where: { $0.udid == udid }) {
                s.state = h.state == .uncertain ? .needsRecovery : .inProgress
                s.refusal = s.state == .needsRecovery ? OptimizationRefusal.Code.recoveryNeeded.rawValue
                    : OptimizationRefusal.Code.anotherOperation.rawValue
                return .success(s)
            }
        case .failure(let e):
            s.refusal = s.refusal ?? e.code.rawValue
        }
        guard s.refusal != OptimizationRefusal.Code.deviceChanging.rawValue else { return .success(s) }
        // Without the catalog a recorded optimization can still be judged and ended.
        let found = await self.catalog()
        let catalog = try? found.get()
        if case .failure(let e) = found { s.refusal = s.refusal ?? e.code.rawValue }
        s.providerVersion = catalog?.providerVersion
        let record = entry.active
        // Reading is allowed on every iOS version; only changing needs a verified one.
        guard d.platform == "iOS", catalog != nil || record != nil else { return .success(s) }
        switch await tool.observe(udid: udid, booted: d.booted, services: (catalog?.labels ?? []).union(record?.original.loaded ?? [])) {
        case .failure(let e): s.refusal = s.refusal ?? OptimizationRefusal(e).code.rawValue
        case .success(let o):
            let labels = catalog?.labels ?? []
            var off = o.overrides.off.intersection(labels)
            if let record, record.isCurrent(o.session) { off.formUnion(record.original.loaded.subtracting(o.loaded)) }
            s.disabledServices = off.count
            s.affectedCategories = (catalog?.categories ?? []).filter { !off.isDisjoint(with: $0.labels) }.map(\.id)
            s.state = Self.state(entry, o, labels)
            s.restorable = record.map { !$0.isUnresolved && $0.isCurrent(o.session) } ?? false
            if s.state == .needsRecovery { s.refusal = s.refusal ?? OptimizationRefusal.Code.recoveryNeeded.rawValue }
            if entry == .unreadable { s.refusal = s.refusal ?? OptimizationRefusal.Code.journalUnreadable.rawValue }
            if let record, let catalog, record.isCurrent(o.session), record.tool != catalog.tool {
                s.refusal = s.refusal ?? OptimizationRefusal.Code.journalIncompatible.rawValue
            }
            if !d.booted { s.refusal = s.refusal ?? OptimizationRefusal.Code.notRunning.rawValue }
        }
        return .success(s)
    }

    static func state(_ entry: JournalEntry, _ o: OptimizationObservation, _ labels: Set<String>) -> OptimizationDeviceState {
        guard let r = entry.active else { return o.overrides.off.isDisjoint(with: labels) ? .standard : .external }
        if r.isUnresolved { return .needsRecovery }
        guard r.isCurrent(o.session) else { return .reverted }
        if r.state == .partial { return .partial }
        return r.matchesTarget(o) ? .optimized : .changed
    }

    // MARK: - Preview

    public func preview(udid: String, profile: OptimizationProfile, keeping: Set<String> = []) async
        -> Result<OptimizationPreview, OptimizationRefusal> {
        await plan(udid: udid, operation: .optimize, profile: profile, keeping: keeping, underHold: nil).map(\.preview)
    }

    public func restorePreview(udid: String) async -> Result<OptimizationPreview, OptimizationRefusal> {
        await plan(udid: udid, operation: .restore, profile: nil, keeping: [], underHold: nil).map(\.preview)
    }

    private struct Plan {
        var preview: OptimizationPreview
        /// Every service the operation reads back.
        var services: Set<String>
        var original: OptimizationRecord.Original
        var observed: OptimizationObservation
        /// What the journal held: the first write of the operation replaces exactly this.
        var entry: JournalEntry
        /// The record of a change that is still in effect: made since the simulator's last start.
        var previous: OptimizationRecord?
    }

    /// `underHold`: the hold of this very operation, which must not count as a conflicting one.
    private func plan(udid: String, operation: SimulatorOptimizationOperation, profile: OptimizationProfile?, keeping: Set<String>,
                      underHold: String?) async -> Result<Plan, OptimizationRefusal> {
        func refuse(_ c: OptimizationRefusal.Code, _ detail: String? = nil) -> Result<Plan, OptimizationRefusal> {
            .failure(OptimizationRefusal(c, detail: detail))
        }
        let d: Device
        switch await device(udid) {
        case .success(let v): d = v
        case .failure(let e): return .failure(e)
        }
        if let e = requireStable(d, operation) { return .failure(e) }
        switch await coordination.holds() {
        case .failure(let e): return .failure(e)
        case .success(let holds):
            if let h = holds.first(where: { $0.id != underHold }) {
                return refuse(h.udid == udid && h.state == .uncertain ? .recoveryNeeded : .anotherOperation)
            }
        }
        if operation == .optimize, !coordination.optimizeAvailable { return refuse(.notReleased) }
        guard d.booted else { return refuse(operation == .optimize ? .notRunning : .noRecordedState) }
        let p = pressure()
        guard p == .normal || p == .warning else { return refuse(.memoryPressure) }
        // An unreadable record hides what was stopped: neither optimizing over it nor guessing a state is allowed.
        let entry = journal.load(udid)
        guard entry != .unreadable else { return refuse(.journalUnreadable) }
        if let r = entry.active, r.isUnresolved { return refuse(.recoveryNeeded) }

        var catalog: OptimizationCatalog?
        if operation == .optimize {
            switch await self.catalog() {
            case .success(let c): catalog = c
            case .failure(let e): return .failure(e)
            }
            guard let catalog, keeping.isSubset(of: catalog.categories.map(\.id)) else { return refuse(.unknownCategory) }
        }
        let services = (catalog?.labels ?? []).union(entry.active?.original.loaded ?? [])
        let observed: OptimizationObservation
        switch await tool.observe(udid: udid, booted: true, services: services) {
        case .success(let o): observed = o
        case .failure(let e): return .failure(OptimizationRefusal(e))
        }
        guard let session = observed.session else { return refuse(.stateUnreadable) }
        // A record from before the simulator's last start describes nothing any more; the next one replaces it.
        let previous = entry.active.flatMap { $0.isCurrent(session) ? $0 : nil }
        let original = OptimizationRecord.Original(session: session, loaded: previous?.original.loaded ?? observed.loaded,
                                                   overrides: observed.overrides)
        let stopped = original.loaded.subtracting(observed.loaded)

        let target: Set<String>, identity: OptimizationToolIdentity
        if let catalog, let profile {
            if let previous, previous.tool != catalog.tool { return refuse(.journalIncompatible) }
            target = profile.target(in: catalog, alsoKeeping: keeping).intersection(original.loaded)
            guard stopped.isSubset(of: target) else { return refuse(.restoreFirst) }
            guard stopped != target else { return refuse(.alreadyInState) }
            identity = catalog.tool
        } else {
            guard let previous else { return refuse(.noRecordedState) }
            (target, identity) = ([], previous.tool)
        }
        var preview = OptimizationPreview(
            id: "", operation: operation, udid: udid, name: d.device.name, runtime: d.runtimeName,
            deviceFamily: d.family ?? "-", booted: d.booted, profile: profile, keptCategories: keeping.sorted(), effects: catalog.map { Self.effects(target, $0) } ?? [],
            current: stopped.sorted(), target: target.sorted(), session: session, tool: identity)
        guard let id = OptimizationPreview.identifier(preview) else { return refuse(.stateUnreadable) }
        preview.id = id
        return .success(Plan(preview: preview, services: services, original: original, observed: observed, entry: entry, previous: previous))
    }

    public static func effects(_ target: Set<String>, _ catalog: OptimizationCatalog) -> [OptimizationEffect] {
        catalog.categories.compactMap { c in
            let n = target.intersection(c.labels).count
            return n == 0 ? nil : OptimizationEffect(id: c.id, name: c.name, downside: c.downside, approxMemoryMB: c.approxMemoryMB, services: n)
        }
    }

    // MARK: - Execution

    /// Runs exactly the approved preview. Call only after the user's explicit approval of `approved`.
    /// Once it started, the operation runs to its end; the caller must not cancel it.
    public func execute(_ approved: OptimizationPreview, progress: @Sendable (OptimizationPhase) -> Void = { _ in }) async
        -> Result<OptimizationReport, OptimizationRefusal> {
        progress(.checking)
        let hold: OptimizationHold
        switch await whileInventoryRefreshes({
            await coordination.reserve(udid: approved.udid, operation: approved.operation, planId: approved.id, session: approved.session)
        }) {
        case .success(let h): hold = h
        case .failure(let e): return .failure(e)
        }
        func giveBack(_ e: OptimizationRefusal) async -> Result<OptimizationReport, OptimizationRefusal> {
            _ = await coordination.finish(hold.id, outcome: .notStarted, reason: nil)
            return .failure(e)
        }
        guard hold.planId == approved.id, OptimizationPreview.identifier(approved) == approved.id else {
            return await giveBack(OptimizationRefusal(.planChanged))
        }
        // A service that does not know the start of the simulator does not check it either.
        guard hold.session == approved.session else { return await giveBack(OptimizationRefusal(.serviceOutdated)) }
        let current: Plan
        switch await self.plan(udid: approved.udid, operation: approved.operation, profile: approved.profile,
                               keeping: Set(approved.keptCategories), underHold: hold.id) {
        case .success(let p): current = p
        case .failure(let e): return await giveBack(e)
        }
        let plan = current.preview
        guard plan == approved else { return await giveBack(OptimizationRefusal(.planChanged)) }
        let previous = current.previous

        var before: SimulatorFootprint?
        if plan.operation == .optimize {
            progress(.measuringBefore)
            before = await readings(plan.udid)
        }

        // What was loaded before is on disk before anything can change. The first state since the start is kept.
        var record = OptimizationRecord(
            udid: plan.udid, name: plan.name, runtime: plan.runtime, state: plan.operation == .optimize ? .applying : .restoring,
            profile: plan.profile ?? previous?.profile ?? .balanced, keptCategories: plan.keptCategories,
            original: current.original, target: plan.target, tool: plan.tool, updatedAt: now(), before: before, after: nil)

        /// Nothing ran. The record must say so again before the hold may end.
        func undo() async -> (recorded: Bool, released: Bool) {
            guard write(unchanged(record, previous), hold, over: current.entry) else {
                // An executing hold stays until `recover`; one that never began expires by itself.
                _ = await coordination.finish(hold.id, outcome: .uncertain, reason: "journal_failed")
                return (false, false)
            }
            return (true, await coordination.finish(hold.id, outcome: .notStarted, reason: nil))
        }

        var report = OptimizationReport(operation: plan.operation, udid: plan.udid, outcome: .uncertain, before: before, after: nil,
                                        comparison: nil, bootStateChanged: false, recoveryRequired: false)
        /// Whatever was read before: without a saved record and a confirmed end nothing is reported as done.
        func unresolved(_ p: OptimizationReport.Problem) -> Result<OptimizationReport, OptimizationRefusal> {
            (report.outcome, report.problem, report.recoveryRequired) = (.uncertain, p, true)
            (report.comparison, report.comparisonObstacles) = (nil, [])
            return .success(report)
        }
        /// This operation's own record is still open on disk.
        func leftOpen() -> Bool {
            if case .record(let r) = journal.load(plan.udid) { r.operationId == hold.id && r.isUnresolved } else { false }
        }

        guard write(record, hold, over: current.entry) else {
            // Not begun: nothing can have changed. If the write did reach the disk, it is taken back.
            if leftOpen() { _ = write(unchanged(record, previous), hold, over: current.entry) }
            let refused = await giveBack(OptimizationRefusal(.journalFailed))
            return leftOpen() ? unresolved(.journalFailed) : refused
        }
        // The service looks for other work once more in `begin`; the first command starts right after its answer.
        if plan.operation == .optimize { progress(.applying) }
        if case .failure(let e) = await whileInventoryRefreshes({ await coordination.begin(hold) }) {
            // The answer may have been lost: nothing ran, and `not_started` releases the hold in either state.
            let undone = await undo()
            if undone.recorded { return undone.released ? .failure(e) : unresolved(.endNotConfirmed) }
            // If the hold did begin, only `recover` ends it. Not said when the record is another operation's by now.
            if case .record(let r) = journal.load(plan.udid), r.operationId != hold.id { return .failure(OptimizationRefusal(.journalFailed)) }
            return unresolved(.journalFailed)
        }
        var run = OptimizationToolRun.finished
        if plan.operation == .restore {
            // No command: the user restarts the simulator, Loadvian holds it and verifies what comes back (D-238).
            progress(.waitingForRestart)
            await tool.awaitRestart(udid: plan.udid, from: plan.session)
        } else {
            run = await tool.stop(udid: plan.udid, services: Set(plan.target).subtracting(plan.current), in: plan.session)
            // Only waiting: what the result is, is read afterwards as before.
            if run == .finished {
                for _ in 1..<max(timing.leaveReadings, 1) {
                    guard let o = await observeStable(plan.udid, current.services), o.session == plan.session, !record.matchesTarget(o) else { break }
                    await sleep(.seconds(1))
                }
            }
        }
        if run == .notStarted || run == .wrongSession {
            let undone = await undo()
            guard undone.recorded else { return unresolved(.journalFailed) }
            guard undone.released else { return unresolved(.endNotConfirmed) }
            // The approval was for a start of the simulator that is over.
            if run == .wrongSession { return .failure(OptimizationRefusal(.planChanged, detail: "session_changed")) }
            report.outcome = .notApplied
            return .success(report)
        }
        /// The record stays as it is on disk, the hold becomes uncertain; `recover` resolves both.
        func uncertain(_ p: OptimizationReport.Problem) async -> Result<OptimizationReport, OptimizationRefusal> {
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: p.rawValue)
            return unresolved(p)
        }
        progress(.verifying)
        // An interrupted command may still be running: the state is not final and is never judged here.
        guard run != .interrupted else { return await uncertain(.commandInterrupted) }
        guard run != .sessionChanged else { return await uncertain(.sessionChanged) }
        guard let observed = plan.operation == .restore ? await observeReturn(plan.udid, current.services, current.original)
            : await observeStable(plan.udid, current.services) else { return await uncertain(.stateUnreadable) }
        /// Only an unbroken start proves which one the commands reached. A restore runs none and expects another start.
        func foreign(_ o: OptimizationObservation) -> Bool { plan.operation == .optimize && o.session != plan.session }
        report.bootStateChanged = observed.session == nil
        guard !foreign(observed) else { return await uncertain(.sessionChanged) }
        guard observed.session != nil else { return await uncertain(.restartNotFinished) }
        let changing = record
        func settle(_ o: OptimizationObservation) -> Bool {
            report.foreignChanges = current.observed.overrides.differences(o.overrides)
            if plan.operation == .restore, !changing.isCurrent(o.session) { report.unrestoredServices = changing.original.missing(in: o).count }
            let after = record.after
            (record, report.outcome) = Self.settle(changing, observed: o, start: current.observed, previous: previous)
            if report.outcome == .verified { record.after = after }
            return write(record, hold, over: current.entry)
        }
        // The simulator's state is known but not recorded: the hold stays, so that `recover` writes it.
        guard settle(observed) else { return await uncertain(.journalFailed) }
        if plan.operation == .optimize, report.outcome == .verified {
            progress(.measuringAfter)
            await sleep(timing.settle)
            report.after = await readings(plan.udid)
            record.after = report.after
            // Read again: verified means that nothing came back by itself either.
            guard let later = await observeStable(plan.udid, current.services) else {
                return await uncertain(.stateUnreadable)
            }
            report.bootStateChanged = later.session == nil
            guard !foreign(later) else { return await uncertain(.sessionChanged) }
            guard settle(later) else { return await uncertain(.journalFailed) }
            if report.outcome == .verified {
                report.comparison = FootprintComparison.compare(before: before, after: report.after)
                report.comparisonObstacles = FootprintComparison.obstacles(before: before, after: report.after)
            }
        }
        // The final entry is on disk. Nothing touches the journal any more: from here on it belongs to the next hold.
        guard await coordination.finish(hold.id, outcome: .completed, reason: nil) else { return unresolved(.endNotConfirmed) }
        return .success(report)
    }

    /// The record when nothing was changed: the one from before, or "nothing of Loadvian's is left".
    private func unchanged(_ record: OptimizationRecord, _ previous: OptimizationRecord?) -> OptimizationRecord {
        var r = previous ?? record
        if previous == nil { r.state = .resolved }
        return r
    }

    /// The only way this service writes the journal, always while it owns `hold`. It replaces `base`, or what this same
    /// operation wrote (also when that write was reported as failed), and never the record of another operation: a
    /// client that was held up until its hold had ended changes nothing.
    private func write(_ record: OptimizationRecord, _ hold: OptimizationHold, over base: JournalEntry) -> Bool {
        let stored = journal.load(record.udid)
        if case .record(let r) = stored, r.operationId == hold.id {} else if !stored.isSameWrite(as: base) { return false }
        var next = record
        next.operationId = hold.id
        next.updatedAt = now()
        return journal.replace(stored, with: next) != nil
    }

    /// The record that describes the observed state, and what the operation achieved.
    private static func settle(_ record: OptimizationRecord, observed: OptimizationObservation, start: OptimizationObservation,
                               previous: OptimizationRecord?) -> (OptimizationRecord, OptimizationReport.Outcome) {
        let r = record.settled(by: observed)
        if record.state == .restoring, !record.isCurrent(observed.session) {
            return (r, observed.session != nil && record.original.missing(in: observed).isEmpty ? .verified : .partial)
        }
        if record.state == .applying, record.matchesTarget(observed) { return (r, .verified) }
        return observed == start ? (previous ?? r, .notApplied) : (r, .partial)
    }

    // MARK: - Recovery

    /// Ends an interrupted operation without changing the simulator. The order is the safety rule: take the hold over
    /// (it keeps blocking) → read the real state → record it durably → only then release. A failure or crash at any
    /// step leaves the simulator held, and `recover` can simply run again.
    public func recover(udid: String) async -> Result<OptimizationStatus, OptimizationRefusal> {
        func refuse(_ c: OptimizationRefusal.Code) -> Result<OptimizationStatus, OptimizationRefusal> { .failure(OptimizationRefusal(c)) }
        let found: OptimizationHold?
        switch await coordination.holds() {
        case .success(let h): found = h.first { $0.udid == udid }
        case .failure(let e): return .failure(e)
        }
        if let found {
            if found.state == .reserved { return refuse(.anotherOperation) }
            if found.clientInstanceId != coordination.instanceId, found.ownerState != .exited { return refuse(.operationStillRunning) }
        }
        if await isDeleted(udid) { return await closeDeleted(udid, found) }

        let entry = journal.load(udid)
        if entry == .unreadable { return refuse(.journalUnreadable) }
        guard case .record(let known) = entry else {
            // Without the record nobody can say what the started operation changed: the hold stays.
            return found == nil ? await status(udid: udid) : refuse(.journalMissing)
        }
        if found == nil, !known.isUnresolved { return await status(udid: udid) }
        // The record of another operation says nothing about what this one changed.
        if let found, known.operationId != found.id { return refuse(.journalMissing) }
        let hold: OptimizationHold
        if let found {
            // The service checks that no process still works on the simulator: only then is what is read next final.
            switch await coordination.takeOver(found) {
            case .success(let h): hold = h
            case .failure(let e): return .failure(e)
            }
        } else {
            // The record is unfinished but the service knows no operation: the check itself needs a hold.
            switch await whileInventoryRefreshes({
                await coordination.reserve(udid: udid, operation: .restore, planId: "recover-" + UUID().uuidString.lowercased(), session: nil)
            }) {
            case .success(let h): hold = h
            case .failure(let e): return .failure(e)
            }
        }
        func stop(_ c: OptimizationRefusal.Code) async -> Result<OptimizationStatus, OptimizationRefusal> {
            if found == nil { _ = await coordination.finish(hold.id, outcome: .notStarted, reason: nil) }
            return refuse(c)
        }
        // A later start may still be loading its services; one that lacks some at the end may have been changed.
        guard let observed = await observeReturn(udid, known.original.loaded, known.original, started: false) else { return await stop(.stateUnreadable) }
        // Read again now that nobody else can write it.
        let current = journal.load(udid)
        guard case .record(let r) = current else { return await stop(.journalUnreadable) }
        if found != nil, r.operationId != hold.id { return await stop(.journalMissing) }
        // Shut down for a restore: its services can be verified only in the next start. Until then it stays protected.
        guard r.state != .restoring || observed.session != nil else { return await stop(.notRunning) }
        guard write(r.settled(by: observed), hold, over: current) else { return await stop(.journalFailed) }
        if found == nil {
            guard await coordination.finish(hold.id, outcome: .notStarted, reason: nil) else { return refuse(.serviceUnavailable) }
        } else if case .failure(let e) = await coordination.release(hold) {
            return .failure(e)
        }
        return await status(udid: udid)
    }

    /// Two complete inventories without the simulator. A partial one proves nothing.
    private func isDeleted(_ udid: String) async -> Bool {
        for attempt in 0..<2 {
            if attempt > 0 { await sleep(.seconds(2)) }
            guard let inv = await inventory(), !inv.isPartial, !inv.devices.contains(where: { $0.udid == udid }) else { return false }
        }
        return true
    }

    /// A deleted simulator has no state left to protect or restore; its identifier is never used again.
    private func closeDeleted(_ udid: String, _ found: OptimizationHold?) async -> Result<OptimizationStatus, OptimizationRefusal> {
        let entry: JournalEntry
        if let found {
            switch await coordination.takeOver(found) {
            case .failure(let e): return .failure(e)
            case .success(let h):
                // Deleted while the hold is still ours: afterwards the file is nobody's.
                entry = journal.load(udid)
                guard entry == .none || journal.remove(udid, expected: entry) else { return .failure(OptimizationRefusal(.journalFailed)) }
                if case .failure(let e) = await coordination.release(h) { return .failure(e) }
            }
        } else {
            entry = journal.load(udid)
            guard entry != .none else { return .failure(OptimizationRefusal(.deviceNotFound)) }
            guard journal.remove(udid, expected: entry) else { return .failure(OptimizationRefusal(.journalFailed)) }
        }
        let name: String, runtime: String
        if case .record(let r) = entry { (name, runtime) = (r.name, r.runtime) } else { (name, runtime) = (udid, "-") }
        return .success(OptimizationStatus(
            udid: udid, name: name, runtime: runtime, bootState: "Deleted", state: .unknown, profile: nil, affectedCategories: [],
            disabledServices: nil, providerVersion: nil, refusal: OptimizationRefusal.Code.deviceNotFound.rawValue, restorable: false,
            memory: nil, comparison: nil))
    }

    // MARK: - Downgrade

    /// What stands between this Mac and an older Loadvian version (D-224). The service enforces the first part by
    /// itself: an unresolved operation closes the store to older versions.
    /// Simulators whose last change did not end (S-3007). Reads the records only.
    public func unfinished() -> Set<String> { journal.unfinished() }

    public func downgradeCheck() async -> Result<OptimizationDowngradeCheck, OptimizationRefusal> {
        let holds: [OptimizationHold]
        switch await coordination.holds() {
        case .success(let h): holds = h
        case .failure(let e): return .failure(e)
        }
        guard let recorded = journal.recorded() else { return .failure(OptimizationRefusal(.journalUnreadable)) }
        var check = OptimizationDowngradeCheck(unresolved: Set(holds.map(\.udid)), unreadable: [], changed: [])
        for udid in recorded {
            switch journal.load(udid) {
            case .none: break
            case .unreadable: check.unreadable.insert(udid)
            case .record(let r) where r.isUnresolved: check.unresolved.insert(udid)
            case .record(let r) where r.state == .resolved: break
            case .record(let r):
                // After a restart of the simulator nothing is left to restore; an unknown state counts as optimized.
                if case .success(let session) = tool.session(udid: udid), !r.isCurrent(session) { break }
                check.changed.insert(udid)
            }
        }
        return .success(check)
    }

    // MARK: - Helpers

    /// The service refreshes its simulator list in the background and refuses to decide on an old one. Nothing has
    /// started when it does, so asking again is safe.
    private func whileInventoryRefreshes<T: Sendable>(_ body: () async -> Result<T, OptimizationRefusal>) async -> Result<T, OptimizationRefusal> {
        for _ in 0..<5 {
            let r = await body()
            guard case .failure(let e) = r, e.code == .inventoryNotReady else { return r }
            await sleep(.seconds(2))
        }
        return await body()
    }

    private func observeStable(_ udid: String, _ services: Set<String>) async -> OptimizationObservation? {
        for attempt in 0..<3 {
            if attempt > 0 { await sleep(.seconds(2)) }
            guard case .success(let d) = await device(udid), d.device.state == .booted || d.device.state == .shutdown else { continue }
            if case .success(let o) = await tool.observe(udid: udid, booted: d.booted, services: services) { return o }
        }
        return nil
    }

    /// After a restart: waits until every service from before is loaded again, or for as long as `timing` allows.
    /// `started`: a start is expected, so a simulator that is shut down is waited for as well.
    private func observeReturn(_ udid: String, _ services: Set<String>, _ original: OptimizationRecord.Original, started: Bool = true) async
        -> OptimizationObservation? {
        var last: OptimizationObservation?
        for attempt in 0..<timing.returnReadings {
            if attempt > 0 { await sleep(.seconds(2)) }
            guard let o = await observeStable(udid, services) else { continue }
            last = o
            if o.session == original.session || (o.session == nil ? !started : original.missing(in: o).isEmpty) { break }
        }
        return last
    }

    private func reading(_ d: Device) -> SimulatorMemoryReading? { measure(d.device.udid, d.allBooted) }

    private func readings(_ udid: String) async -> SimulatorFootprint? {
        guard case .success(let d) = await device(udid), d.booted else { return nil }
        var out: [SimulatorMemoryReading] = []
        for i in 0..<timing.readings {
            if i > 0 { await sleep(timing.readingInterval) }
            if let r = reading(d) { out.append(r) }
        }
        return out.isEmpty ? nil : footprint(out, expected: timing.readings)
    }

    /// A reading that failed is a gap, not a smaller sample.
    private func footprint(_ r: [SimulatorMemoryReading], expected: Int) -> SimulatorFootprint {
        SimulatorFootprint(systemBytes: r.map(\.systemBytes), appBytes: r.last?.appBytes ?? 0,
                           appProcessCounts: r.map(\.appProcessCount), processCount: r.last?.processCount ?? 0,
                           secondsSinceBoot: r.last?.secondsSinceBoot, complete: r.count == expected && r.allSatisfy(\.complete), takenAt: now())
    }
}
