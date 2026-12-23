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
    /// Restore: false when no previous state is recorded and the simulator goes back to the Apple standard.
    public var previousStateRecorded: Bool
    public var providerVersion: String
    /// Same approval content, whatever the identifier.
    func matches(_ o: OptimizationPreview) -> Bool {
        var a = self
        a.id = o.id
        return a == o
    }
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
        if d.booted { s.memory = reading(d).map { footprint([$0]) } }
        if case .record(let r) = entry {
            s.profile = r.profile
            s.comparison = FootprintComparison.compare(before: r.before, after: r.after)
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
            s.state = Self.state(entry, o.disabled)
            s.restorable = Self.restorable(entry, o.disabled)
            if s.state == .needsRecovery { s.refusal = s.refusal ?? OptimizationRefusal.Code.recoveryNeeded.rawValue }
            if !SimSlimOptimizer.canOptimize(version: catalog.providerVersion) {
                s.refusal = s.refusal ?? OptimizationRefusal.Code.providerRestoreOnly.rawValue
            }
            if entry == .unreadable { s.refusal = s.refusal ?? OptimizationRefusal.Code.journalUnreadable.rawValue }
        }
        return .success(s)
    }

    static func state(_ entry: JournalEntry, _ disabled: Set<String>) -> OptimizationDeviceState {
        guard case .record(let r) = entry else { return disabled.isEmpty ? .standard : .external }
        switch r.state {
        case .applying, .restoring: return .needsRecovery
        case .partial: return .partial
        case .optimized:
            if disabled == Set(r.target) { return .optimized }
            return disabled.isEmpty ? .reverted : .changed
        }
    }

    static func restorable(_ entry: JournalEntry, _ disabled: Set<String>) -> Bool {
        switch entry {
        case .record(let r): r.state == .optimized || r.state == .partial
        case .none, .unreadable: !disabled.isEmpty
        }
    }

    // MARK: - Preview

    public func preview(udid: String, profile: OptimizationProfile, keeping: Set<String> = []) async
        -> Result<OptimizationPreview, OptimizationRefusal> {
        await plan(udid: udid, operation: .optimize, profile: profile, keeping: keeping, underHold: nil)
    }

    public func restorePreview(udid: String) async -> Result<OptimizationPreview, OptimizationRefusal> {
        await plan(udid: udid, operation: .restore, profile: nil, keeping: [], underHold: nil)
    }

    /// `underHold`: the hold of this very operation, which must not count as a conflicting one.
    private func plan(udid: String, operation: SimulatorOptimizationOperation, profile: OptimizationProfile?, keeping: Set<String>,
                      underHold: String?) async -> Result<OptimizationPreview, OptimizationRefusal> {
        func refuse(_ c: OptimizationRefusal.Code, _ detail: String? = nil) -> Result<OptimizationPreview, OptimizationRefusal> {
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
        if operation == .optimize, !SimSlimOptimizer.canOptimize(version: catalog.providerVersion) { return refuse(.providerRestoreOnly) }
        guard keeping.isSubset(of: catalog.categories.map(\.id)) else { return refuse(.unknownCategory) }
        let observed: OptimizationObservation
        switch await tool.observe(udid: udid, booted: d.booted, catalog: catalog) {
        case .success(let o): observed = o
        case .failure(let e): return .failure(OptimizationRefusal(e))
        }
        guard observed.disabledAlwaysEnabled.isEmpty else { return refuse(.baselineNotRestorable) }
        let entry = journal.load(udid)
        if case .record(let r) = entry, r.state == .applying || r.state == .restoring { return refuse(.recoveryNeeded) }

        let target: Set<String>
        var recorded = false
        if let profile, operation == .optimize {
            // Optimizing over an unreadable record would lose the previous state for good.
            guard entry != .unreadable else { return refuse(.journalUnreadable) }
            target = profile.target(in: catalog, alsoKeeping: keeping)
        } else if case .record(let r) = entry {
            target = Set(r.baseline)
            recorded = true
            guard target.isSubset(of: catalog.labels) else { return refuse(.baselineNotRestorable) }
        } else {
            target = []
        }
        // A recorded simulator that already has its previous state still needs its record closed: `execute` does that.
        if target == observed.disabled, !recorded { return refuse(.alreadyInState) }
        if operation == .optimize, target == observed.disabled { return refuse(.alreadyInState) }
        return .success(OptimizationPreview(
            id: "plan-" + UUID().uuidString.lowercased(), operation: operation, udid: udid, name: d.device.name, runtime: d.runtimeName,
            booted: d.booted, profile: profile, keptCategories: keeping.sorted(), effects: Self.effects(target, catalog),
            current: observed.disabled.sorted(), target: target.sorted(), previousStateRecorded: recorded,
            providerVersion: catalog.providerVersion))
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
        let plan: OptimizationPreview
        switch await self.plan(udid: approved.udid, operation: approved.operation, profile: approved.profile,
                               keeping: Set(approved.keptCategories), underHold: hold.id) {
        case .success(let p): plan = p
        case .failure(let e): return await giveBack(e)
        }
        guard plan.matches(approved) else { return await giveBack(OptimizationRefusal(.planChanged)) }
        guard case .success(let catalog) = await self.catalog(), catalog.providerVersion == plan.providerVersion else {
            return await giveBack(OptimizationRefusal(.planChanged))
        }
        let current = Set(plan.current), target = Set(plan.target)
        var previous: OptimizationRecord?
        if case .record(let r) = journal.load(plan.udid) { previous = r }

        // Restoring a simulator that already has its previous state changes nothing: only the record is closed.
        if plan.operation == .restore, current == target {
            guard journal.remove(plan.udid) else { return await giveBack(OptimizationRefusal(.journalFailed)) }
            let released = await coordination.finish(hold.id, outcome: .notStarted, reason: nil)
            return .success(OptimizationReport(operation: plan.operation, udid: plan.udid, outcome: .verified, before: nil, after: nil,
                                               comparison: nil, bootStateChanged: false, holdPending: !released))
        }

        progress(.measuringBefore)
        let before = plan.booted ? await readings(plan.udid) : nil

        // The previous state is on disk before anything can change. The first baseline is kept across profiles.
        var record = OptimizationRecord(
            udid: plan.udid, name: plan.name, runtime: plan.runtime, state: plan.operation == .optimize ? .applying : .restoring,
            profile: plan.profile ?? previous?.profile ?? .balanced, keptCategories: plan.keptCategories,
            baseline: previous?.baseline ?? (plan.operation == .optimize ? plan.current : []), target: plan.target,
            providerVersion: plan.providerVersion, updatedAt: now(), before: before, after: nil)
        guard journal.save(record) else { return await giveBack(OptimizationRefusal(.journalFailed)) }
        func rollBackJournal() -> Bool { previous.map(journal.save) ?? journal.remove(plan.udid) }

        if case .failure(let e) = await whileInventoryRefreshes({ await coordination.begin(hold) }) {
            // The answer may have been lost: nothing ran, and `not_started` releases the hold in either state.
            _ = rollBackJournal()
            return await giveBack(e)
        }
        progress(.applying)
        let run = await tool.apply(udid: plan.udid, target: target, catalog: catalog)
        var report = OptimizationReport(operation: plan.operation, udid: plan.udid, outcome: .uncertain, before: before, after: nil,
                                        comparison: nil, bootStateChanged: false, holdPending: false)
        if run == .notStarted {
            report.outcome = .notApplied
            _ = rollBackJournal()
            report.holdPending = await !coordination.finish(hold.id, outcome: .notStarted, reason: nil)
            return .success(report)
        }
        progress(.verifying)
        // An interrupted tool may still have a command running: its state is not final and is never judged here.
        guard run != .interrupted, let end = await observeStable(plan.udid, catalog) else {
            // The record stays `applying`/`restoring`, the hold becomes uncertain; `recover` resolves both.
            report.holdPending = true
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: run == .interrupted ? "tool_interrupted" : "state_unreadable")
            return .success(report)
        }
        report.bootStateChanged = end.booted != plan.booted
        let settled = settleJournal(&record, observed: end.disabled, previous: previous, before: current)
        report.outcome = settled.outcome
        if report.outcome == .verified, end.booted, plan.booted {
            progress(.measuringAfter)
            await sleep(timing.settle)
            report.after = await readings(plan.udid)
            report.comparison = FootprintComparison.compare(before: before, after: report.after)
            if plan.operation == .optimize {
                record.after = report.after
                _ = journal.save(record)
            }
        }
        if !settled.saved {
            // The simulator's state is known but not recorded: keep the hold so that `recover` writes it.
            report.holdPending = true
            _ = await coordination.finish(hold.id, outcome: .uncertain, reason: "journal_failed")
        } else {
            report.holdPending = await !coordination.finish(hold.id, outcome: .completed, reason: nil)
        }
        return .success(report)
    }

    /// Compares the observed state with the record and writes the resulting record.
    private func settleJournal(_ record: inout OptimizationRecord, observed: Set<String>, previous: OptimizationRecord?, before: Set<String>)
        -> (outcome: OptimizationReport.Outcome, saved: Bool) {
        record.updatedAt = now()
        if observed == Set(record.target) {
            if record.state == .restoring { return (.verified, journal.remove(record.udid)) }
            record.state = .optimized
            return (.verified, journal.save(record))
        }
        if observed == before {
            return (.notApplied, previous.map(journal.save) ?? journal.remove(record.udid))
        }
        record.state = .partial
        return (.partial, journal.save(record))
    }

    // MARK: - Recovery

    /// Ends an interrupted operation: reads the real state, records it and releases the hold. Changes no simulator.
    public func recover(udid: String) async -> Result<OptimizationStatus, OptimizationRefusal> {
        let hold: OptimizationHold?
        switch await coordination.holds() {
        case .success(let h): hold = h.first { $0.udid == udid }
        case .failure(let e): return .failure(e)
        }
        if let hold {
            if hold.state == .reserved { return .failure(OptimizationRefusal(.anotherOperation)) }
            let mine = hold.clientInstanceId == coordination.instanceId
            if !mine, hold.ownerState != .exited { return .failure(OptimizationRefusal(.operationStillRunning)) }
        }
        let catalog: OptimizationCatalog
        switch await self.catalog() {
        case .success(let c): catalog = c
        case .failure(let e): return .failure(e)
        }
        guard let end = await observeStable(udid, catalog) else { return .failure(OptimizationRefusal(.stateUnreadable)) }
        // The service checks that no process still works on the simulator before it lets go; only then is the
        // state that was read final.
        if let hold, case .failure(let e) = await coordination.reconcile(hold) { return .failure(e) }
        guard let final = await observeStable(udid, catalog), final.disabled == end.disabled else {
            return .failure(OptimizationRefusal(.stateUnreadable))
        }
        if case .record(var r) = journal.load(udid), r.state == .applying || r.state == .restoring {
            let baseline = Set(r.baseline)
            let saved: Bool
            if final.disabled == baseline {
                saved = journal.remove(udid)
            } else {
                r.updatedAt = now()
                r.state = r.state == .applying && final.disabled == Set(r.target) ? .optimized : .partial
                saved = journal.save(r)
            }
            if !saved { return .failure(OptimizationRefusal(.journalFailed)) }
        }
        return await status(udid: udid)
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
        return out.isEmpty ? nil : footprint(out)
    }

    private func footprint(_ r: [SimulatorMemoryReading]) -> SimulatorFootprint {
        SimulatorFootprint(systemBytes: r.map(\.systemBytes), appBytes: r.last?.appBytes ?? 0, processCount: r.last?.processCount ?? 0,
                           secondsSinceBoot: r.last?.secondsSinceBoot, complete: r.allSatisfy(\.complete), takenAt: now())
    }
}
