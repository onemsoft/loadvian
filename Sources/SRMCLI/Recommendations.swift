import AdvisorKit
import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import ProviderKit
import ResourceKit
import SRMCore
import StorageKit

// M11 (D-259–D-263): turns existing results into advisor facts, and `loadvian recommendations`. The app uses the same
// mapping. Nothing here scans the disk, starts the service or changes anything.

extension AdvisorCoordination {
    /// Page sizes of the requests below. A full page can hide older entries, also active ones.
    public static let leasePage = 100, workloadPage = 200

    /// One read of the service. An answer that failed or is not offered is nil and stays unknown.
    /// - `leases`: a page of at most `leasePage`; a full one proves nothing about other simulators.
    /// - `workloads`: the newest `workloadPage` with ended ones. The policy counts all reserved work, so its number is used.
    /// - `pendingApprovals`: the service's own count.
    public static func make(at: Date, mode: AuthorityMode, devices: [PoolDeviceView]?, leases: [LeaseRecord]?, policy: PolicyStatusResult?,
                            workloads: WorkloadsListResult?, pendingApprovals: Int?) -> AdvisorCoordination {
        let listIsComplete = workloads.map { $0.workloads.count < workloadPage } ?? false
        let listed = workloads?.workloads.filter(\.state.holdsReservation).count
        // Two reads at slightly different times: the larger number is the careful one.
        let active: Int? = if let p = policy { max(p.reserved.values.reduce(0, +), listed ?? 0) } else { listIsComplete ? listed : nil }
        let queued = (workloads?.workloads ?? []).filter { $0.state == .queued }.sorted { ($0.queuePosition ?? .max, $0.id) < ($1.queuePosition ?? .max, $1.id) }
        return AdvisorCoordination(
            observedAt: at, recovery: mode == .recovery || policy?.health == .recovery, constrained: policy?.constrained,
            activeWorkloads: active, queuedWorkloads: [workloads?.queueLength, policy?.queueLength].compactMap { $0 }.max(),
            waitReasons: queued.first.flatMap { listIsComplete || $0.queuePosition == 1 ? $0 : nil }?.lastEvaluation.reasons.filter(\.blocking).map(\.code) ?? [],
            pendingApprovals: pendingApprovals,
            quarantinedDevices: devices.map { $0.filter { $0.effectiveAvailability == .quarantined }.count },
            leasedDevices: leases.flatMap { $0.count < leasePage ? $0 : nil }.map { Set($0.filter { $0.state == .active }.map(\.deviceId)) },
            managedDevices: devices.map { Set($0.map(\.device.id)) })
    }
}

extension OptimizationFact {
    public static func make(_ s: OptimizationStatus) -> OptimizationFact {
        OptimizationFact(alreadyChanged: s.state != .standard && s.state != .reverted, needsRecovery: s.state == .needsRecovery, refusal: s.refusal)
    }
}

extension VolumeFacts {
    /// Space macOS makes available for important use, like the free-disk limit of the policy engine.
    public static func make(at: Date, important: Int64?, available: Int64?) -> VolumeFacts {
        VolumeFacts(observedAt: at, freeBytes: (important ?? available).flatMap { $0 >= 0 ? UInt64($0) : nil })
    }
}

enum RecommendationsCLI {
    static let group = "recommendations"

    static func run(_ arguments: [String], _ deps: CLIDependencies, cache: URL? = StorageScanCache.url()) async -> CLIOutput {
        let p: Phase04CLI.Parsed
        switch Phase04CLI.parse(arguments) {
        case .success(let v) where v == Phase04CLI.Parsed(words: [group], json: v.json, socket: v.socket): p = v
        case .success:
            let e = Phase04CLI.usage("'\(group)' accepts only --json and --socket <path>")
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        let input = await collect(deps, socket: p.socket ?? deps.socketPath(), cache: cache)
        return Phase04CLI.success(p, group, deps, AdvisorEngine.evaluate(input), text)
    }

    /// Light, read-only observations and results that already exist.
    static func collect(_ deps: CLIDependencies, socket: String, cache: URL?) async -> AdvisorInput {
        var deps = deps
        let snapshot = deps.snapshot()
        var host = HostFacts(observedAt: snapshot.collectedAt.wallClock, pressure: snapshot.memory.pressure.state,
                             swapUsedBytes: snapshot.memory.swap.isValid ? snapshot.memory.swap.value?.usedBytes : nil)
        if let sample = deps.sample {
            let first = sample(1)
            try? await deps.sleeper.sleep(nanoseconds: 1_000_000_000)
            let second = sample(2)
            let r = RateCalculator().rates(previous: first, current: second)
            host.observedAt = second.collectedAt.wallClock
            host.pressure = second.pressure.state
            host.windowSeconds = r.intervalSeconds.isValid ? r.intervalSeconds.value ?? 0 : 0
            if r.swapOutBytesPerSecond.isValid, let v = r.swapOutBytesPerSecond.value { host.swapOutBytesPerSecond = [v] }
            if r.cpuUserPercent.isValid, r.cpuSystemPercent.isValid, let u = r.cpuUserPercent.value, let s = r.cpuSystemPercent.value {
                host.cpuBusyPercent = [min(100, max(0, u + s))]
            }
        }
        let v = snapshot.volume
        let volume = VolumeFacts.make(at: snapshot.collectedAt.wallClock,
                                      important: v.availableForImportantUsageBytes.isValid ? v.availableForImportantUsageBytes.value : nil,
                                      available: v.availableBytes.isValid ? v.availableBytes.value : nil)

        let coordination = observe(socket, deps)
        // One `simctl list` for the simulators and for the runtime overview.
        let listed: Result<SimulatorInventory, DiagnosticError>
        do throws(DiagnosticError) { listed = .success(try await deps.inventory()) } catch { listed = .failure(error) }
        deps.inventory = { () async throws(DiagnosticError) -> SimulatorInventory in try listed.get() }
        let provider = await deps.providers().first?.status(includeCatalog: false)

        var input = AdvisorInput(now: deps.clock.now().wallClock)
        input.cleanupExecutable = CleanupFeatureGate.mayExecute(testHome: nil)
        input.runtimeRemovable = CleanupReleaseGate.runtimeRemoval
        input.simulatorShutdown = CleanupReleaseGate.simulatorShutdown
        input.host = host
        input.volume = volume
        input.coordination = coordination
        input.simulators = (try? listed.get()).map { SimulatorFacts.make($0, unfinished: deps.unfinishedOptimizations()) }
        input.optimizer = provider.map(OptimizerFacts.make)
        // Which program uses the most memory matters only when memory is short.
        if host.pressure != .normal, let scanner = deps.makeScanner?() {
            let booted = Set(((try? listed.get())?.devices ?? []).filter { $0.state == .booted }.map(\.udid))
            if case .success(let s) = await scanner.scan(bootedUDIDs: booted) { input.processes = ProcessFacts.make(s) }
        }
        if let env = deps.storage {
            input.map = MapFacts.make(StorageSnapshotStore(home: env.resolver.homeDirectory).load(now: input.now))
            let summary = await SRMCommandLine.observeStorageSummary(env, deps).inventory
            input.runtimes = RuntimeFacts.make(summary.runtimes, at: summary.collectedAt.wallClock)
            if let saved = StorageScanCache.load(cache) {
                var context = CleanupReviewContext(leasedDevices: coordination?.leasedDevices, managedDevices: coordination?.managedDevices,
                                                   runningWorkloads: coordination?.activeWorkloads)
                context.cleanableTools = CleanupFeatureGate.cleanableTools(testHome: nil)
                input.storage = StorageFacts.make(saved, review: CleanupReviewBuilder.review(saved, context: context))
            }
            let found = AIWorkspaceService.discover(env, families: [], now: input.now)
            // Saved measurements come from the service only; without it nothing else is opened.
            let history = coordination == nil ? nil : try? AIHistoryServiceSession.summary(socketPath: socket).get()
            input.ai = AIFacts.make(report: found, review: nil, history: history)
        }
        input.now = max(input.now, deps.clock.now().wallClock)
        return input
    }

    /// Read-only requests. Without a running service the result is nil; a failed request leaves only its own part unknown.
    static func observe(_ socket: String, _ deps: CLIDependencies) -> AdvisorCoordination? {
        guard case .success(let client) = Phase04CLI.connect(socket) else { return nil }
        defer { client.close() }
        func call<P: Encodable, R: Decodable>(_ m: IPCMethod, _ params: P, _: R.Type) -> R? {
            guard case .success(let r)? = try? client.call(m, params, as: R.self) else { return nil }
            return r
        }
        guard let status = call(.daemonStatus, EmptyParams(), DaemonStatusResult.self) else { return nil }
        return .make(at: deps.clock.now().wallClock, mode: status.mode, devices: call(.poolList, EmptyParams(), PoolListResult.self)?.devices,
                     leases: call(.leasesList, ListParams(state: "active", limit: AdvisorCoordination.leasePage), LeasesListResult.self)?.leases,
                     policy: call(.policyStatus, EmptyParams(), PolicyStatusResult.self),
                     workloads: call(.workloadsList, WorkloadsListParams(limit: AdvisorCoordination.workloadPage), WorkloadsListResult.self),
                     pendingApprovals: call(.productionStatus, EmptyParams(), ProductionStatusResult.self)?.pendingApprovals)
    }

    // MARK: Text

    static func value(_ e: RecommendationEvidence) -> String {
        switch e.value {
        case .bytes(let v): return Render.bytes(Int64(clamping: v))
        case .bytesPerSecond(let v): return Render.bytes(Int64(v)) + "/s"
        case .percent(let v): return "\(Int(v.rounded())) %"
        case .count(let v): return String(v)
        case .date(let v): return v.formatted(.iso8601)
        case .text(let v): return DiagnosticSanitizer(maxCharacters: 120).sanitize(v)
        case .unavailable: return "unknown"
        case .code(let c):
            if e.key == .waitReason, let r = PolicyReasonCode(rawValue: c) { return PolicyReasonText.english(r) }
            return AdvisorText.table["advice.value." + c] ?? c
        }
    }

    static func text(_ r: AdvisorReport) -> String {
        func t(_ k: String) -> String { AdvisorText.english("advice." + k) }
        var out = t("state.\(r.state.rawValue).title") + ". " + t("state.\(r.state.rawValue).body") + "\n"
        for (n, x) in r.recommendations.enumerated() {
            out += "\n\(n + 1). [\(t("priority." + x.priority.rawValue))] \(t("rule.\(x.rule.rawValue).title"))  (\(x.id))\n"
            out += "   " + t("rule.\(x.rule.rawValue).body") + "\n"
            for e in x.evidence { out += "   - \(t("evidence." + e.key.rawValue)): \(value(e)) [\(t("kind." + e.kind.rawValue))]\n" }
            if !x.subjects.isEmpty {
                let names = x.subjects.map { DiagnosticSanitizer(maxCharacters: 80).sanitize($0.name) }.joined(separator: ", ")
                out += "   About: " + names + (x.subjectCount > x.subjects.count ? " and \(x.subjectCount - x.subjects.count) more" : "") + "\n"
            }
            let upper = x.benefit.upperBoundBytes.map { Render.bytes(Int64(clamping: $0)) } ?? ""
            out += "   Expected benefit: " + t("benefit." + x.benefit.code.rawValue).replacingOccurrences(of: "%@", with: upper) + "\n"
            out += "   Evidence: \(t("confidence." + x.confidence.rawValue)); observed \(x.observedAt.formatted(.iso8601))\n"
            if !x.limitations.isEmpty { out += "   Keep in mind: " + x.limitations.map { t("limit." + $0.rawValue) }.joined(separator: " ") + "\n" }
            if !x.includes.isEmpty { out += "   Also covers: " + x.includes.map { t("rule.\($0.rawValue).title") }.joined(separator: "; ") + "\n" }
            out += "   \(t("action." + x.action.kind.rawValue)) (\(t("availability." + x.action.availability.rawValue))): \(x.action.command)\n"
            if !x.action.reasons.isEmpty { out += "     " + x.action.reasons.map { t("reason." + $0.rawValue) }.joined(separator: " ") + "\n" }
        }
        if r.omitted > 0 { out += "\n\(r.omitted) more recommendations are not shown.\n" }
        if !r.gaps.isEmpty {
            out += "\nNot known:\n"
            for g in r.gaps {
                out += "- " + t("gap." + g.code.rawValue) + (g.observedAt.map { " Observed \($0.formatted(.iso8601))." } ?? "")
                if let a = g.action { out += " " + (a.availability == .blocked ? "Not possible now: " + a.reasons.map { t("reason." + $0.rawValue) }.joined(separator: " ") : a.command) }
                out += "\n"
            }
        }
        return out + "\nAdvice only. Nothing was changed.\n"
    }
}
