import Foundation
import IPCKit
import SRMCore
import StorageKit

extension SRMCommandLine {
    // MARK: - Shared collection

    struct StorageCollection {
        var inventory: StorageInventory
        /// Errors that make the result partial (sources missing, scan incomplete).
        var errors: [DiagnosticError]
        /// Set when a detailed scan was requested but refused (pressure, concurrent scan).
        var refusal: DiagnosticError?
    }

    /// Prints at most one progress line per second.
    final class ProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0
        private let write: @Sendable (String) -> Void
        private let clock: @Sendable () -> UInt64

        init(write: @escaping @Sendable (String) -> Void, clock: @escaping @Sendable () -> UInt64) {
            self.write = write
            self.clock = clock
        }

        func report(_ p: ScanProgress) {
            let now = clock()
            let due: Bool = lock.withLock {
                if now >= last && now - last < 1_000_000_000 && last != 0 { return false }
                last = now
                return true
            }
            if due {
                write("\(SRMIdentity.cliName): scanning \(p.rootID): \(p.entries) entries, "
                      + "\(Render.decimalBytes(p.allocatedBytes)) allocated, \(String(format: "%.1f", p.elapsedSeconds)) s\n")
            }
        }
    }

    static func collectStorage(_ env: StorageEnvironment, _ deps: CLIDependencies, detailed: Bool,
                               categories: Set<StorageCategory>, budget: ScanBudget,
                               interactive: Bool) async -> StorageCollection {
        let now = deps.clock.now()
        let pressure = env.pressure()
        let level = ScanPolicy.level(for: pressure)
        var errors: [DiagnosticError] = []
        let volume = env.volume(now)
        if volume == nil {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "volume capacity unavailable"))
        }
        var simulators: SimulatorInventory?
        var images: [RuntimeImage]?
        if level == .minimal {
            errors.append(DiagnosticError(
                code: .unsafeConditions,
                message: "memory pressure is \(pressure.label): inventory reduced to existence checks and volume capacity",
                context: ["pressure": pressure.label]))
        } else {
            do throws(DiagnosticError) {
                let inv = try await deps.inventory()
                simulators = inv
                if inv.isPartial { errors.append(DiagnosticError(code: .partialData, message: "simulator inventory is partial")) }
            } catch {
                errors.append(error)
            }
            switch await env.runtimeImages() {
            case .success(let i): images = i
            case .failure(let e): errors.append(e)
            }
        }
        let list = level != .minimal
        let roots = StorageRoot.all.map { env.resolver.observe($0, listEntries: list) }
        var deviceDirs: [String]?
        var ddDirs: [String]?
        var attribution: [DerivedDataAttribution] = []
        if list {
            if case .success(let names) = env.resolver.childNames(of: .simulatorDevices) { deviceDirs = names }
            if case .success(let names) = env.resolver.childNames(of: .derivedData) {
                ddDirs = names
                let rootPath = env.resolver.path(for: .derivedData)
                let projects = names.filter { DerivedDataLayout.projectDirectory($0) != nil }
                var facts: [String: DerivedDataAttributor.PlistFacts?] = [:]
                for p in projects.prefix(2_000) {
                    facts[p] = DerivedDataAttributor.readFacts(rootPath: rootPath, directoryName: p)
                }
                attribution = DerivedDataAttributor().attribute(directories: projects, facts: facts)
            }
        }
        var activity = env.activity(now)
        activity.bootedDeviceCount = simulators.map { s in
            s.devices.filter { $0.state != .shutdown }.count
        }
        var scans: [TreeScanResult] = []
        var refusal: DiagnosticError?
        if detailed {
            if let r = ScanPolicy.detailedScanRefusal(pressure) {
                refusal = r
            } else {
                let requests = StorageRoot.roots(for: categories).compactMap { root -> ScanRequest? in
                    if case .success(let path) = env.resolver.resolve(root) { return ScanRequest(root: root, path: path) }
                    return nil
                }
                let scanner = StorageScanner(pressure: env.pressure, monotonicNanoseconds: env.monotonicNanoseconds)
                let throttle = interactive ? ProgressThrottle(write: env.progress, clock: env.monotonicNanoseconds) : nil
                do throws(DiagnosticError) {
                    scans = try await scanner.scan(requests, budget: budget,
                                                   progress: throttle.map { t in { @Sendable p in t.report(p) } })
                } catch {
                    refusal = error
                }
                for s in scans where !s.isComplete {
                    var reasons = s.incompleteReasons
                    if let stop = s.stopReason { reasons.append(stop.rawValue) }
                    if let e = s.rootError { reasons.append(e) }
                    errors.append(DiagnosticError(code: .partialData, message: "scan of \(s.rootID) is incomplete",
                                                  context: ["reasons": reasons.joined(separator: ",")]))
                }
            }
        }
        let inputs = InventoryInputs(now: now, pressure: pressure, simulators: simulators, runtimeImages: images,
                                     volume: volume, roots: roots, deviceDirectories: deviceDirs,
                                     derivedDataDirectories: ddDirs, derivedDataAttribution: attribution,
                                     scans: scans, activity: activity, issues: errors)
        var inventory = StorageInventoryBuilder.build(inputs, privateMeasured: budget.measurePrivateSize)
        if detailed, refusal == nil, !Task.isCancelled, categories.isEmpty || categories.contains(.packageCache) {
            var entries = 0
            var stop = false
            inventory.packageCaches = PackageCacheInspector.measureAll(
                home: env.resolver.homeDirectory, locator: PackageToolLocator(home: StorageRootResolver().homeDirectory, overrides: env.packageTools),
                tools: env.onlyPackageTool.map { [$0] } ?? PackageTool.allCases, at: now.wallClock) {
                entries += 1
                // Asking for the pressure is a system call; every thousandth entry is often enough.
                if entries % 1_024 == 0 { stop = stop || ScanPolicy.detailedScanRefusal(env.pressure()) != nil }
                return stop || Task.isCancelled
            }
        }
        return StorageCollection(inventory: inventory, errors: errors, refusal: refusal)
    }

    /// `Result` requires `Failure: Error`; `CLIOutput` is a plain value, so use a dedicated either-type.
    enum StorageEnvironmentLookup {
        case success(StorageEnvironment)
        case failure(CLIOutput)
    }

    static func storageEnvironment(_ command: String, _ inv: Invocation,
                                   _ deps: CLIDependencies) -> StorageEnvironmentLookup {
        guard let env = deps.storage else {
            return .failure(failure(command, DiagnosticError(code: .measurementUnavailable, message: "storage observation unavailable"),
                                    inv, deps))
        }
        return .success(env)
    }

    static func budget(_ o: Options) -> ScanBudget {
        ScanBudget(maxDurationSeconds: o.maxDuration ?? 60, maxEntries: o.maxEntries ?? 500_000)
    }

    static func categories(_ o: Options) -> Set<StorageCategory> {
        Set(o.categories.compactMap(StorageCategory.init(rawValue:)))
    }

    static func output<P: Encodable>(_ command: String, _ inv: Invocation, _ deps: CLIDependencies, data: P,
                                     errors: [DiagnosticError], text: () -> String) -> CLIOutput {
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let env = Envelope(command: command, generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty,
                               data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        return CLIOutput(exitCode: exit, stdout: text(), stderr: errors.map(Render.errorLine).joined())
    }

    // MARK: - storage summary

    /// Lightweight storage summary for other presentation layers (M3 app): the same collection as
    /// `loadvian storage summary`. Never runs a detailed scan; the pressure-based observation level applies.
    public static func observeStorageSummary(_ env: StorageEnvironment, _ deps: CLIDependencies) async
        -> (inventory: StorageInventory, errors: [DiagnosticError]) {
        let c = await collectStorage(env, deps, detailed: false, categories: [], budget: .standard, interactive: false)
        return (c.inventory, c.errors)
    }

    /// M7-B: on-demand detailed scan of every allow-listed developer storage root for the app (the same
    /// collection as `loadvian storage scan`). Refused unless memory pressure is normal; stopped by task
    /// cancellation, the budget or a pressure change (partial roots stay marked incomplete).
    public static func scanDeveloperStorage(_ env: StorageEnvironment, _ deps: CLIDependencies,
                                            budget: ScanBudget = ScanBudget(maxDurationSeconds: 180, maxEntries: 2_000_000))
        async -> (inventory: StorageInventory, errors: [DiagnosticError], refusal: DiagnosticError?) {
        let c = await collectStorage(env, deps, detailed: true, categories: [], budget: budget, interactive: false)
        return (c.inventory, c.errors, c.refusal)
    }

    /// Result of an on-demand per-device measurement (M7-A, D-135).
    public struct DeviceStorageScan: Sendable {
        public var collectedAt: MeasurementTimestamp
        /// Complete or incomplete measurement per scanned device (upper-case UDID). Devices that were not
        /// started (budget, cancellation) are absent, so earlier valid measurements can be kept.
        public var measurements: [String: StorageMeasurement]
        /// First stop reason (cancelled, time/entry budget, pressure), if any.
        public var stopReason: ScanStopReason?
        public var refusal: DiagnosticError?
        public var errors: [DiagnosticError]
        public var durationSeconds: Double
        public var entries: Int
    }

    /// M7-A (D-135): on-demand per-device storage for the app. Each listed device directory is its own
    /// bounded scan request (canonical path, no symlinks, `O_NOFOLLOW_ANY`), so a device that finished
    /// before a stop keeps a complete measurement. Refused unless memory pressure is normal; stopped by
    /// task cancellation or a pressure change. Read-only; never DerivedData or any other root.
    public static func measureDeviceStorage(_ env: StorageEnvironment, _ deps: CLIDependencies,
                                            budget: ScanBudget = ScanBudget(maxDurationSeconds: 90, maxEntries: 1_000_000))
        async -> DeviceStorageScan {
        let now = deps.clock.now()
        func done(_ m: [String: StorageMeasurement] = [:], stop: ScanStopReason? = nil, refusal: DiagnosticError? = nil,
                  errors: [DiagnosticError] = [], duration: Double = 0, entries: Int = 0) -> DeviceStorageScan {
            DeviceStorageScan(collectedAt: now, measurements: m, stopReason: stop, refusal: refusal, errors: errors,
                              durationSeconds: duration, entries: entries)
        }
        if let r = ScanPolicy.detailedScanRefusal(env.pressure()) { return done(refusal: r) }
        let inventory: SimulatorInventory
        do throws(DiagnosticError) { inventory = try await deps.inventory() } catch { return done(refusal: error) }
        guard case .success(let names) = env.resolver.childNames(of: .simulatorDevices) else {
            return done(refusal: DiagnosticError(code: .measurementUnavailable, message: "device set is not readable"))
        }
        let present = Set(names.filter(StorageInventoryBuilder.isUUIDLike).map { $0.uppercased() })
        let byUpper = Dictionary(names.map { ($0.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var errors: [DiagnosticError] = []
        let requests = inventory.devices.compactMap { d -> ScanRequest? in
            let key = d.udid.uppercased()
            guard present.contains(key), let dir = byUpper[key] else { return nil }
            let root = StorageRoot(id: "device:" + key,
                                   homeRelativePath: StorageRoot.simulatorDevices.homeRelativePath + "/" + dir,
                                   category: .simulatorDeviceData, ownership: .user, groupDepth: 0)
            switch env.resolver.resolve(root) {
            case .success(let path): return ScanRequest(root: root, path: path)
            case .failure(let p):
                errors.append(DiagnosticError(code: .measurementUnavailable, message: "device directory skipped",
                                              context: ["problem": p.rawValue]))
                return nil
            }
        }
        let scanner = StorageScanner(pressure: env.pressure, monotonicNanoseconds: env.monotonicNanoseconds)
        let results: [TreeScanResult]
        do throws(DiagnosticError) { results = try await scanner.scan(requests, budget: budget) } catch {
            return done(refusal: error)
        }
        var out: [String: StorageMeasurement] = [:]
        var stop: ScanStopReason?
        for r in results {
            if stop == nil { stop = r.stopReason }
            if r.incompleteReasons == ["not_started"] { continue }
            out[String(r.rootID.dropFirst("device:".count))] =
                StorageInventoryBuilder.measurement(r.total, completeness: StorageInventoryBuilder.completeness(of: r),
                                                    privateMeasured: budget.measurePrivateSize)
        }
        return done(out, stop: stop, errors: errors, duration: results.map(\.durationSeconds).max() ?? 0,
                    entries: results.map(\.total.stats.entries).reduce(0, +))
    }

    static func storageSummary(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage summary", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let c = await collectStorage(env, deps, detailed: false, categories: [], budget: .standard, interactive: false)
        return output("storage summary", inv, deps, data: c.inventory, errors: c.errors) {
            Render.storageSummary(c.inventory)
        }
    }

    // MARK: - storage scan

    static func storageScan(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage scan", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let c = await collectStorage(env, deps, detailed: true, categories: categories(inv.options),
                                     budget: budget(inv.options), interactive: !inv.json)
        if let refusal = c.refusal { return failure("storage scan", refusal, inv, deps) }
        return output("storage scan", inv, deps, data: c.inventory, errors: c.errors) {
            Render.storageSummary(c.inventory) + "\n" + Render.storageItems(c.inventory, limit: 20)
        }
    }

    // MARK: - storage devices

    struct StorageDevicesData: Encodable {
        let snapshotID: String
        let collectedAt: MeasurementTimestamp
        let devices: [DeviceStorage]
        let unlistedDirectories: [String]
        let notes: [StorageReasonCode]
    }

    static func storageDevices(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage devices", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let c = await collectStorage(env, deps, detailed: false, categories: [], budget: .standard, interactive: false)
        let unlisted = c.inventory.items.filter { $0.id.hasPrefix("devices:") && $0.ownership == .unknown }.map(\.location)
        let data = StorageDevicesData(
            snapshotID: c.inventory.snapshotID, collectedAt: c.inventory.collectedAt, devices: c.inventory.devices,
            unlistedDirectories: unlisted,
            notes: [.devicesUnmanagedNotDisposable, .reportedSizeIsLogical])
        return output("storage devices", inv, deps, data: data, errors: c.errors) {
            Render.storageDevices(c.inventory, unlisted: unlisted)
        }
    }

    // MARK: - storage runtimes

    static func storageRuntimes(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage runtimes", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let c = await collectStorage(env, deps, detailed: false, categories: [], budget: .standard, interactive: false)
        return output("storage runtimes", inv, deps, data: c.inventory.runtimes, errors: c.errors) {
            Render.storageRuntimes(c.inventory.runtimes)
        }
    }

    // MARK: - storage plan

    static func storagePlan(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage plan", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let cats = categories(inv.options)
        let c = await collectStorage(env, deps, detailed: true, categories: cats, budget: budget(inv.options),
                                     interactive: !inv.json)
        var errors = c.errors
        if let refusal = c.refusal {
            // The plan is still produced from the lightweight inventory: every unmeasured item is
            // insufficient_evidence, so nothing becomes a candidate without a measurement.
            errors.append(refusal)
        }
        let plan = CleanupPlanner.plan(c.inventory, categories: cats)
        return output("storage plan", inv, deps, data: plan, errors: errors) {
            Render.storagePlan(plan)
        }
    }
}

extension Render {
    /// Storage sizes use decimal units (1 GB = 10^9 bytes), like Finder and `df -H`.
    static func decimalBytes(_ value: UInt64?) -> String {
        guard let value else { return "unknown" }
        return formatted(Int64(clamping: value), .file)
    }

    static func measured(_ m: Measured<UInt64>) -> String {
        m.value.map { decimalBytes($0) } ?? (m.validity == .skipped ? "not measured" : "unknown")
    }

    static func storageSummary(_ inv: StorageInventory) -> String {
        var out = "Storage (\(inv.level.rawValue) observation, memory pressure \(inv.pressure); decimal units)\n"
        if let v = inv.volume {
            out += "Volume (\(v.pathLabel)): \(bytes(v.availableBytes.value)) available of \(bytes(v.totalBytes.value))"
            out += "; important-usage \(bytes(v.availableForImportantUsageBytes.value))"
            out += ", opportunistic \(bytes(v.availableForOpportunisticUsageBytes.value))\n"
        } else {
            out += "Volume: unknown\n"
        }
        let rows = inv.categories.map { c in
            [c.label, String(c.itemCount), measured(c.allocatedBytes), c.reportedBytes.value.map { decimalBytes($0) } ?? "-",
             String(c.protectedCount), String(c.reviewCount)]
        }
        out += table(["CATEGORY", "ITEMS", "ALLOCATED", "REPORTED", "PROTECTED", "REVIEW"], rows)
        let booted = inv.devices.filter { $0.state != "Shutdown" }.count
        out += "Simulator devices: \(inv.devices.count) (\(booted) not shut down), all unmanaged\n"
        out += "Runtimes: \(inv.runtimes.runtimes.count) (shared; counted once each; not part of cleanup)\n"
        let projects = inv.derivedData
        if !projects.isEmpty {
            let byLevel = Dictionary(grouping: projects, by: \.level).mapValues(\.count)
            let levels = [AttributionLevel.confirmed, .probable, .ambiguous, .unknown]
                .map { "\($0.rawValue) \(byLevel[$0] ?? 0)" }.joined(separator: ", ")
            out += "DerivedData projects: \(projects.count) (attribution: \(levels))\n"
        }
        for s in inv.scans {
            out += "Scan \(s.rootID): \(s.entries) entries in \(String(format: "%.2f", s.durationSeconds)) s"
            if let stop = s.stopReason { out += ", stopped: \(stop.rawValue)" }
            if !s.incompleteReasons.isEmpty { out += ", incomplete: \(s.incompleteReasons.joined(separator: ", "))" }
            if let e = s.rootError { out += ", root: \(e)" }
            out += "\n"
        }
        if inv.scans.isEmpty {
            out += "Sizes: not measured (lightweight). 'storage scan' measures them when memory pressure is normal.\n"
        }
        out += "Activity: \(inv.activity.source)\n"
        return out
    }

    static func storageItems(_ inv: StorageInventory, limit: Int) -> String {
        let sized = inv.items.filter { $0.measurement.allocatedBytes.value != nil }
            .sorted { ($0.measurement.allocatedBytes.value ?? 0, $1.id) > ($1.measurement.allocatedBytes.value ?? 0, $0.id) }
        let rows = sized.prefix(limit).map { i in
            [decimalBytes(i.measurement.allocatedBytes.value), measured(i.measurement.privateBytes), i.category.rawValue,
             i.attribution.rawValue, i.protection.status.rawValue, i.label]
        }
        var out = "Largest measured items:\n"
        out += table(["ALLOCATED", "PRIVATE", "CATEGORY", "ATTRIBUTION", "PROTECTION", "ITEM"], rows)
        let partial = inv.items.filter { $0.measurement.completeness.status == .partial }.count
        if partial > 0 { out += "\(partial) items measured partially (sizes reported as unknown)\n" }
        return out
    }

    static func storageDevices(_ inv: StorageInventory, unlisted: [String]) -> String {
        let rows = inv.devices.map { d in
            [d.udid, d.state, d.availability, d.runtimeVersion ?? d.runtimeIdentifier,
             d.reportedBytes.value.map { decimalBytes($0) } ?? "unknown",
             d.directoryPresent.map { $0 ? "yes" : "no" } ?? "?", d.protection.status.rawValue, d.name]
        }
        var out = table(["UDID", "STATE", "AVAILABILITY", "RUNTIME", "REPORTED", "DIR", "PROTECTION", "NAME"], rows)
        out += "\(inv.devices.count) devices, all unmanaged. REPORTED = simctl dataPathSize (logical, not reclaimable).\n"
        if !unlisted.isEmpty { out += "\(unlisted.count) device directories are not listed by simctl (ownership unknown).\n" }
        return out
    }

    static func storageRuntimes(_ model: RuntimeDependencyModel) -> String {
        let rows = model.runtimes.map { r in
            [r.name ?? r.runtimeIdentifier, r.version ?? "?", r.availability, String(r.deviceCount),
             String(r.bootedDeviceCount), r.dependency.rawValue, r.reportedBytes.value.map { decimalBytes($0) } ?? "unknown",
             r.protection.status.rawValue]
        }
        var out = table(["RUNTIME", "VERSION", "STATE", "DEVICES", "ACTIVE", "DEPENDENCY", "REPORTED", "PROTECTION"], rows)
        out += "A runtime without discovered devices may still be needed. Cleanup never removes a runtime.\n"
        out += CleanupReleaseGate.runtimeRemoval
            ? "Loadvian can remove one that no simulator uses, after your approval: loadvian maintenance remove-runtime <image-id>\n"
            : "This version of Loadvian does not remove runtimes. Use Xcode: Settings > Components.\n"
        if !model.unknownRuntimeReferences.isEmpty {
            out += "Devices reference unknown runtimes: \(model.unknownRuntimeReferences.joined(separator: ", "))\n"
        }
        return out
    }

    static func storagePlan(_ plan: CleanupPlan) -> String {
        var out = "Cleanup preview \(plan.planID) (executable: \(plan.executable), rules \(plan.rulesVersion))\n"
        let t = plan.totals
        out += "Potential candidates: \(t.candidateCount), manual review: \(t.reviewCount), protected: \(t.protectedCount), "
        out += "insufficient evidence: \(t.insufficientEvidenceCount)\n"
        if let up = t.candidateReclaimable.upperBytes {
            // R-015: only an upper bound is claimed.
            out += "Estimated reclaimable (candidates): up to \(decimalBytes(up)); no guaranteed minimum (estimate, not a promise)\n"
        } else {
            out += "Estimated reclaimable (candidates): unknown (\(StorageReasonText.english(t.candidateReclaimable.basis)))\n"
        }
        for disposition in [PlanDisposition.potentialCandidate, .requiresManualReview, .insufficientEvidence, .protected] {
            let entries = plan.entries.filter { $0.disposition == disposition }
            guard !entries.isEmpty else { continue }
            out += "\n\(disposition.rawValue) (\(entries.count)):\n"
            let rows = entries.prefix(25).map { e in
                [measured(e.allocatedBytes), e.risk.rawValue, e.category.rawValue, e.label]
            }
            out += table(["ALLOCATED", "RISK", "CATEGORY", "ITEM"], rows)
            if entries.count > 25 { out += "… \(entries.count - 25) more (use --json)\n" }
        }
        out += "\n" + plan.notes.map { "- " + StorageReasonText.english($0) }.joined(separator: "\n") + "\n"
        out += "\nThis is a preview. Nothing was deleted; no command can apply it.\n"
        return out
    }
}

/// Valid `--category` values (raw `StorageCategory` names).
enum StorageCategoryNames {
    static let all = Set(StorageCategory.allCases.map(\.rawValue))
}
