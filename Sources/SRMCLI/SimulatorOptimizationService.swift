import CryptoKit
import Foundation
import HostIntelKit
import IPCKit
import ProviderKit
import SRMCore

// M9 (D-215–D-218): the one pipeline behind the app's Optimize sheet and `loadvian optimize`.
//
//   preview → explicit user approval → reserve → preview again under the hold (must be identical) → measure
//   → journal (previous state) → begin → run the tool once → read the real state back → journal → measure → finish
//
// The result is always what was read from the simulator, never what the tool claimed. Nothing is retried
// automatically, and nothing changes without a hold of the running service.
//
// M9-R1 (D-220–D-222): the approval is bound to the exact tool build; the original state is recorded completely; the
// hold ends only after the state was read back and durably recorded, never the other way round.

/// Why something was refused. Stable codes; the CLI and the app render them.
public struct OptimizationRefusal: Error, Sendable, Hashable {
    public enum Code: String, Sendable, Hashable, CaseIterable {
        case providerNotInstalled = "provider_not_installed"
        case providerIncompatible = "provider_incompatible"
        /// Restoring works with this tool version, optimizing does not.
        case providerRestoreOnly = "provider_restore_only"
        case providerFailed = "provider_failed"
        case providerAuto = "provider_auto_active"
        case deviceNotFound = "device_not_found"
        case deviceNotAvailable = "device_not_available"
        case deviceChanging = "device_changing"
        case runtimeUnsupported = "runtime_unsupported"
        case stateUnreadable = "state_unreadable"
        case baselineNotRestorable = "baseline_not_restorable"
        case journalUnreadable = "journal_unreadable"
        case journalFailed = "journal_failed"
        /// Loadvian has no record of an original state to go back to.
        case noRecordedState = "no_recorded_state"
        /// An operation was started, but its record is gone: what it changed is unknown.
        case journalMissing = "journal_missing"
        /// The record belongs to another tool build, whose services may differ.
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
        case inventoryNotReady = "inventory_not_ready"
        case activeLease = "active_lease"
        case deviceInUse = "device_in_use"
        case activityUnknown = "activity_unknown"
        case anotherOperation = "another_operation"
        case operationStillRunning = "operation_still_running"
    }

    public var code: Code
    public var detail: String?

    public init(_ code: Code, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }

    init(_ p: OptimizationToolProblem) {
        let code: Code = switch p {
        case .notInstalled: .providerNotInstalled
        case .incompatible: .providerIncompatible
        case .failed: .providerFailed
        case .unreadableState, .contradictoryState: .stateUnreadable
        case .managedByAuto: .providerAuto
        }
        self.init(code, detail: p.rawValue)
    }
}

public enum OptimizationDeviceState: String, Codable, Sendable, Hashable, CaseIterable {
    /// No managed service is disabled.
    case standard
    /// Exactly what Loadvian applied.
    case optimized
    /// Loadvian's operation ended in between; restore or optimize again.
    case partial
    /// Loadvian optimized it, but nothing is disabled any more (for example after a Mac restart).
    case reverted
    /// Loadvian optimized it and something else changed it since.
    case changed
    /// Services are disabled, but not by Loadvian.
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
    public var runtime: String
    public var bootState: String
    public var state: OptimizationDeviceState
    public var profile: OptimizationProfile?
    /// Categories with at least one disabled service.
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
    public var booted: Bool
    public var profile: OptimizationProfile?
    public var keptCategories: [String]
    /// Functions that will not work after the operation.
    public var effects: [OptimizationEffect]
    /// Services now disabled / disabled afterwards.
    public var current: [String]
    public var target: [String]
    /// The exact tool build that will run, and its catalog.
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
    case checking, measuringBefore = "measuring_before", applying, verifying, measuringAfter = "measuring_after"
}

public struct OptimizationReport: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable, CaseIterable {
        /// The wanted state was read back from the simulator.
        case verified
        /// The tool failed and the simulator still has its previous settings.
        case notApplied = "not_applied"
        /// Neither the previous nor the wanted state.
        case partial
        /// The result could not be established; the simulator stays held until `recover`.
        case uncertain
    }

    public var operation: SimulatorOptimizationOperation
    public var udid: String
    public var outcome: Outcome
    public var before: SimulatorFootprint?
    public var after: SimulatorFootprint?
    public var comparison: FootprintComparison?
    /// Why there is no difference although the operation was verified.
    public var comparisonObstacles: [FootprintComparison.Obstacle] = []
    /// Services outside SimSlim's reach that something else turned on or off since the original state.
    public var foreignChanges = 0
    /// Restore: services that are on as before, but now through an explicit "enabled" override the tool leaves behind.
    public var remainingEnabledOverrides = 0
    /// The simulator is not in the boot state it had before.
    public var bootStateChanged: Bool
    /// The service did not confirm the end of the operation; `recover` releases the hold.
    public var holdPending: Bool
}

public struct SimulatorOptimizationService: Sendable {
    public struct Timing: Sendable {
        public var readings = 5
        public var readingInterval = Duration.seconds(3)
        /// Services keep starting for a while after a boot.
        public var settle = Duration.seconds(45)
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

    public static func live(_ deps: CLIDependencies, surface: ApprovalSurface, socketPath: String? = nil) -> SimulatorOptimizationService {
        SimulatorOptimizationService(
            tool: SimSlimOptimizer(runner: deps.commandRunner),
            coordination: DaemonOptimizationCoordination(socketPath: socketPath ?? deps.socketPath(), surface: surface),
            journal: FileOptimizationJournal.live(),
            inventory: { try? await deps.inventory() },
            pressure: { deps.snapshot().memory.pressure.state },
            measure: { SimulatorFootprintReader.read(udid: $0, bootedUDIDs: $1) })
    }

    // MARK: - Reading

    private struct Device {
        var device: SimulatorDevice
        var runtimeName: String
        var supported: Bool
        var booted: Bool { device.state == .booted }
        var allBooted: Set<String>
    }

    private func device(_ udid: String) async -> Result<Device, OptimizationRefusal> {
        guard let inv = await inventory() else { return .failure(OptimizationRefusal(.inventoryNotReady)) }
        let matches = inv.devices.filter { $0.udid == udid }
        guard matches.count == 1, let d = matches.first else { return .failure(OptimizationRefusal(.deviceNotFound)) }
        let runtime = inv.runtimes.first { $0.identifier == d.runtimeIdentifier }
        return .success(Device(
            device: d, runtimeName: runtime?.name ?? d.runtimeIdentifier,
            supported: OptimizationRuntimeGate.isSupported(platform: runtime?.platform, version: runtime?.version),
            allBooted: Set(inv.devices.filter { $0.state == .booted }.map(\.udid))))
    }

    private func requireStable(_ d: Device) -> OptimizationRefusal? {
        guard d.device.availability == .available else { return OptimizationRefusal(.deviceNotAvailable) }
        guard d.device.state == .booted || d.device.state == .shutdown else { return OptimizationRefusal(.deviceChanging) }
        return d.supported ? nil : OptimizationRefusal(.runtimeUnsupported)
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
        if d.booted { s.memory = reading(d).map { footprint([$0], expected: 1) } }
        if let r = entry.active {
            s.profile = r.profile
            s.comparison = FootprintComparison.compare(before: r.before, after: r.after)
            if r.state == .optimized { s.comparisonObstacles = FootprintComparison.obstacles(before: r.before, after: r.after) }
        }
        if let e = requireStable(d) { s.refusal = e.code.rawValue }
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
        let catalog: OptimizationCatalog
        switch await self.catalog() {
        case .success(let c): catalog = c
        case .failure(let e):
            s.refusal = s.refusal ?? e.code.rawValue
            return .success(s)
        }
        s.providerVersion = catalog.providerVersion
        guard d.supported else { return .success(s) }
        switch await tool.observe(udid: udid, booted: d.booted, catalog: catalog) {
        case .failure(let e): s.refusal = s.refusal ?? OptimizationRefusal(e).code.rawValue
        case .success(let o):
            s.disabledServices = o.disabled.count
            s.affectedCategories = catalog.categories.filter { !o.disabled.isDisjoint(with: $0.labels) }.map(\.id)
            s.state = Self.state(entry, o)
            s.restorable = entry.active.map { !$0.isUnresolved && $0.tool == catalog.tool } ?? false
            if s.state == .needsRecovery { s.refusal = s.refusal ?? OptimizationRefusal.Code.recoveryNeeded.rawValue }
            if catalog.restoreOnly {
                s.refusal = s.refusal ?? OptimizationRefusal.Code.providerRestoreOnly.rawValue
            }
            if entry == .unreadable { s.refusal = s.refusal ?? OptimizationRefusal.Code.journalUnreadable.rawValue }
            if let r = entry.active, r.tool != catalog.tool {
                s.refusal = s.refusal ?? OptimizationRefusal.Code.journalIncompatible.rawValue
            }
        }
        return .success(s)
    }

    static func state(_ entry: JournalEntry, _ o: OptimizationObservation) -> OptimizationDeviceState {
        let standard = o.affectedDisabled.isEmpty
        guard let r = entry.active else { return standard ? .standard : .external }
        switch r.state {
        case .applying, .restoring: return .needsRecovery
        case .partial: return .partial
        case .optimized, .resolved:
            if o.affectedDisabled == Set(r.target) { return .optimized }
            return standard ? .reverted : .changed
        }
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
        var catalog: OptimizationCatalog
        var observed: OptimizationObservation
        /// The record of a change that is still in effect.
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
        if let e = requireStable(d) { return .failure(e) }
        switch await coordination.holds() {
        case .failure(let e): return .failure(e)
        case .success(let holds):
            if let h = holds.first(where: { $0.id != underHold }) {
                return refuse(h.udid == udid && h.state == .uncertain ? .recoveryNeeded : .anotherOperation)
            }
        }
        // A shut-down simulator is booted for verification, which needs memory; a booted one is only restarted.
        let p = pressure()
        guard d.booted ? (p == .normal || p == .warning) : p == .normal else { return refuse(.memoryPressure) }
        let catalog: OptimizationCatalog
        switch await self.catalog() {
        case .success(let c): catalog = c
        case .failure(let e): return .failure(e)
        }
        if operation == .optimize, catalog.restoreOnly { return refuse(.providerRestoreOnly) }
        guard keeping.isSubset(of: catalog.categories.map(\.id)) else { return refuse(.unknownCategory) }
        let observed: OptimizationObservation
        switch await tool.observe(udid: udid, booted: d.booted, catalog: catalog) {
        case .success(let o): observed = o
        case .failure(let e): return .failure(OptimizationRefusal(e))
        }
        // An unreadable record hides the original state: neither optimizing over it nor guessing a state is allowed.
        let entry = journal.load(udid)
        guard entry != .unreadable else { return refuse(.journalUnreadable) }
        let previous = entry.active
        if let previous {
            guard !previous.isUnresolved else { return refuse(.recoveryNeeded) }
            guard previous.tool == catalog.tool else { return refuse(.journalIncompatible) }
        }

        let target: Set<String>
        if let profile, operation == .optimize {
            // The tool turns these on again whatever was asked: as an original state they would be lost.
            guard previous != nil || observed.disabledAlwaysEnabled.isEmpty else { return refuse(.baselineNotRestorable) }
            target = profile.target(in: catalog, alsoKeeping: keeping)
            guard target != observed.affectedDisabled else { return refuse(.alreadyInState) }
        } else {
            guard let previous else { return refuse(.noRecordedState) }
            target = Set(previous.original.disabled)
            guard target.isSubset(of: catalog.labels), previous.original.disabledAlwaysEnabled.isEmpty else {
                return refuse(.baselineNotRestorable)
            }
        }
        var preview = OptimizationPreview(
            id: "", operation: operation, udid: udid, name: d.device.name, runtime: d.runtimeName,
            booted: d.booted, profile: profile, keptCategories: keeping.sorted(), effects: Self.effects(target, catalog),
            current: observed.affectedDisabled.sorted(), target: target.sorted(), tool: catalog.tool)
        guard let id = OptimizationPreview.identifier(preview) else { return refuse(.stateUnreadable) }
        preview.id = id
        return .success(Plan(preview: preview, catalog: catalog, observed: observed, previous: previous))
    }

    public static func effects(_ target: Set<String>, _ catalog: OptimizationCatalog) -> [OptimizationEffect] {
        catalog.categories.compactMap { c in
            let n = target.intersection(c.labels).count
            return n == 0 ? nil : OptimizationEffect(id: c.id, name: c.name, downside: c.downside, approxMemoryMB: c.approxMemoryMB, services: n)
        }
    }

    // MARK: - Execution

    /// Runs exactly the approved preview. Call only after the user's explicit approval of `approved`.
    /// Once the tool started, the operation runs to its end; the caller must not cancel it.
    public func execute(_ approved: OptimizationPreview, progress: @Sendable (OptimizationPhase) -> Void = { _ in }) async
        -> Result<OptimizationReport, OptimizationRefusal> {
        progress(.checking)
        let hold: OptimizationHold
        switch await whileInventoryRefreshes({
            await coordination.reserve(udid: approved.udid, operation: approved.operation, planId: approved.id)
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
        let current: Plan
        switch await self.plan(udid: approved.udid, operation: approved.operation, profile: approved.profile,
                               keeping: Set(approved.keptCategories), underHold: hold.id) {
        case .success(let p): current = p
        case .failure(let e): return await giveBack(e)
        }
        let plan = current.preview
        guard plan == approved else { return await giveBack(OptimizationRefusal(.planChanged)) }
        let previous = current.previous

        // Restoring a simulator that already has its original state changes nothing: only the record is closed.
        if plan.operation == .restore, var record = previous, record.original.matches(current.observed) {
            record.state = .resolved
            record.updatedAt = now()
            guard journal.save(record) else { return await giveBack(OptimizationRefusal(.journalFailed)) }
            var report = OptimizationReport(operation: plan.operation, udid: plan.udid, outcome: .verified, before: nil, after: nil,
                                            comparison: nil, comparisonObstacles: [.notMeasured], bootStateChanged: false, holdPending: false)
            Self.compareOverrides(&report, record.original, current.observed)
            report.holdPending = await !end(hold, record, .notStarted)
            return .success(report)
        }

        progress(.measuringBefore)
        let before = plan.booted ? await readings(plan.udid) : nil

        // The original state is on disk before anything can change. The first one is kept across profiles.
        var record = OptimizationRecord(
            udid: plan.udid, name: plan.name, runtime: plan.runtime, state: plan.operation == .optimize ? .applying : .restoring,
            profile: plan.profile ?? previous?.profile ?? .balanced, keptCategories: plan.keptCategories,
            original: previous?.original ?? OptimizationRecord.Original(current.observed), target: plan.target,
            tool: plan.tool, updatedAt: now(), before: before, after: nil)

        /// Nothing ran. The record must say so again before the hold may end.
        func undo() async -> (recorded: Bool, released: Bool) {
            var back = previous ?? record
            if previous == nil { back.state = .resolved }
            guard journal.save(back) else {
                // An executing hold stays until `recover`; one that never began expires by itself.
                _ = await coordination.finish(hold.id, outcome: .uncertain, reason: "journal_failed")
                return (false, false)
            }
            return (true, await end(hold, back, .notStarted))
        }

        guard journal.save(record) else {
            // Not begun: nothing can have changed, whichever of the two records is on disk.
            var back = previous ?? record
            if previous == nil { back.state = .resolved }
            _ = journal.save(back)
            return await giveBack(OptimizationRefusal(.journalFailed))
        }
        // The service looks for other work once more in `begin`; the tool starts right after its answer.
        progress(.applying)
        if case .failure(let e) = await whileInventoryRefreshes({ await coordination.begin(hold) }) {
            // The answer may have been lost: nothing ran, and `not_started` releases the hold in either state.
            return .failure(await undo().recorded ? e : OptimizationRefusal(.journalFailed))
        }
        let run = await tool.apply(udid: plan.udid, target: Set(plan.target), catalog: current.catalog)
        var report = OptimizationReport(operation: plan.operation, udid: plan.udid, outcome: .uncertain, before: before, after: nil,
                                        comparison: nil, bootStateChanged: false, holdPending: false)
        if run == .notStarted {
            let undone = await undo()
            report.outcome = undone.recorded ? .notApplied : .uncertain
            report.holdPending = !undone.released
            return .success(report)
        }
        progress(.verifying)
        // An interrupted tool may still have a command running: its state is not final and is never judged here.
        guard run != .interrupted, let observed = await observeStable(plan.udid, current.catalog) else {
            // The record stays `applying`/`restoring`, the hold becomes uncertain; `recover` resolves both.
            report.holdPending = true
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: run == .interrupted ? "tool_interrupted" : "state_unreadable")
            return .success(report)
        }
        report.bootStateChanged = observed.booted != plan.booted
        Self.compareOverrides(&report, record.original, observed)
        record = Self.settle(record, observed: observed, start: current.observed, previous: previous, outcome: &report.outcome)
        record.updatedAt = now()
        guard journal.save(record) else {
            // The simulator's state is known but not recorded: the hold stays, so that `recover` writes it.
            report.holdPending = true
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: "journal_failed")
            return .success(report)
        }
        if report.outcome == .verified {
            if observed.booted, plan.booted {
                progress(.measuringAfter)
                await sleep(timing.settle)
                report.after = await readings(plan.udid)
                if plan.operation == .optimize {
                    // Only the measurement is added: without it the record is still complete.
                    record.after = report.after
                    _ = journal.save(record)
                }
            }
            report.comparison = FootprintComparison.compare(before: before, after: report.after)
            report.comparisonObstacles = FootprintComparison.obstacles(before: before, after: report.after)
        }
        report.holdPending = await !end(hold, record, .completed)
        return .success(report)
    }

    /// Ends the hold; only then is the record of a simulator that is back in its original state deleted.
    private func end(_ hold: OptimizationHold, _ record: OptimizationRecord, _ outcome: CleanupFinishOutcome) async -> Bool {
        guard await coordination.finish(hold.id, outcome: outcome, reason: nil) else { return false }
        if record.state == .resolved { _ = journal.remove(record.udid) }
        return true
    }

    /// The record that describes the observed state, and what the operation achieved.
    private static func settle(_ record: OptimizationRecord, observed: OptimizationObservation, start: OptimizationObservation,
                               previous: OptimizationRecord?, outcome: inout OptimizationReport.Outcome) -> OptimizationRecord {
        var r = record
        let wanted = observed.affectedDisabled == Set(record.target)
        if observed.disabledOther != start.disabledOther {
            // The tool never touches these: something else happened meanwhile, so nothing is called verified.
            outcome = .partial
            r.state = .partial
        } else if wanted {
            outcome = .verified
            r.state = record.settled(by: observed)
        } else if observed.affectedDisabled == start.affectedDisabled {
            outcome = .notApplied
            r = previous ?? record
            if previous == nil { r.state = .resolved }
        } else {
            outcome = .partial
            r.state = .partial
        }
        return r
    }

    private static func compareOverrides(_ report: inout OptimizationReport, _ original: OptimizationRecord.Original,
                                         _ observed: OptimizationObservation) {
        report.foreignChanges = Set(original.disabledOther).symmetricDifference(observed.disabledOther).count
        if report.operation == .restore {
            report.remainingEnabledOverrides = observed.explicitlyEnabled.subtracting(original.explicitlyEnabled).count
        }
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
        if found == nil, !known.isUnresolved {
            if known.state == .resolved { _ = journal.remove(udid) }
            return await status(udid: udid)
        }
        let catalog: OptimizationCatalog
        switch await self.catalog() {
        case .success(let c): catalog = c
        case .failure(let e): return .failure(e)
        }
        guard known.tool == catalog.tool else { return refuse(.journalIncompatible) }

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
                await coordination.reserve(udid: udid, operation: .restore, planId: "recover-" + UUID().uuidString.lowercased())
            }) {
            case .success(let h): hold = h
            case .failure(let e): return .failure(e)
            }
        }
        func stop(_ c: OptimizationRefusal.Code) async -> Result<OptimizationStatus, OptimizationRefusal> {
            if found == nil { _ = await coordination.finish(hold.id, outcome: .notStarted, reason: nil) }
            return refuse(c)
        }
        guard let observed = await observeStable(udid, catalog) else { return await stop(.stateUnreadable) }
        // Read again now that nobody else can write it.
        guard case .record(var r) = journal.load(udid) else { return await stop(.journalUnreadable) }
        r.state = r.settled(by: observed)
        r.updatedAt = now()
        guard journal.save(r) else { return await stop(.journalFailed) }
        if found == nil {
            guard await coordination.finish(hold.id, outcome: .notStarted, reason: nil) else { return refuse(.serviceUnavailable) }
        } else if case .failure(let e) = await coordination.release(hold) {
            return .failure(e)
        }
        if r.state == .resolved { _ = journal.remove(udid) }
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
        let entry = journal.load(udid)
        guard found != nil || entry != .none else { return .failure(OptimizationRefusal(.deviceNotFound)) }
        if let found {
            switch await coordination.takeOver(found) {
            case .failure(let e): return .failure(e)
            case .success(let h): if case .failure(let e) = await coordination.release(h) { return .failure(e) }
            }
        }
        guard journal.remove(udid) else { return .failure(OptimizationRefusal(.journalFailed)) }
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
            case .record(let r): if r.state != .resolved { check.changed.insert(udid) }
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

    private func observeStable(_ udid: String, _ catalog: OptimizationCatalog) async -> OptimizationObservation? {
        for attempt in 0..<3 {
            if attempt > 0 { await sleep(.seconds(2)) }
            guard case .success(let d) = await device(udid), d.device.state == .booted || d.device.state == .shutdown else { continue }
            if case .success(let o) = await tool.observe(udid: udid, booted: d.booted, catalog: catalog) { return o }
        }
        return nil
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
