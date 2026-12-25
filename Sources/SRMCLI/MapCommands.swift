import AdvisorKit
import Foundation
import ProviderKit
import SRMCore
import StorageKit

// M21: `loadvian map` and the same run for the app. Read-only. With `--goal` it adds the recovery plan; cleaning stays with
// `loadvian cleanup` and the app, each with its own approval.

public enum StorageMapRun {
    public static func run(_ folders: [String], environment env: StorageEnvironment, runtimes: [RuntimeImage]?, now: Date, seconds: Double = StorageMapScanner.maxSeconds,
                           progress: @escaping @Sendable (String, Int) -> Void = { _, _ in }) async -> Result<StorageMap, DiagnosticError> {
        let container = await env.apfsList().flatMap(APFSContainer.parse)
        let volume = env.volume(SystemClock().now())
        func bytes(_ m: Measured<Int64>?) -> UInt64? { m.flatMap { $0.isValid ? $0.value : nil }.flatMap { UInt64(exactly: $0) } }
        let (free, available) = (bytes(volume?.availableBytes), bytes(volume?.availableForImportantUsageBytes))
        let work = Task.detached(priority: .utility) {
            StorageMapScanner(home: env.resolver.homeDirectory, folders: folders, pressure: env.pressure)
                .run(container: container, runtimes: runtimes, freeBytes: free, availableBytes: available, now: now, seconds: seconds, progress: progress) { Task.isCancelled }
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}

enum MapCLI {
    static let group = "map"

    struct Output: Encodable {
        var map: StorageMap
        var complete: Bool
        var plan: RecoveryPlan?
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies) async -> CLIOutput {
        var folders: [String] = []
        var json = false
        var goal: UInt64?
        var rest = arguments[...]
        if let i = rest.firstIndex(of: group) { rest.remove(at: i) }
        while let a = rest.popFirst() {
            switch a {
            case "--json": json = true
            case "--goal":
                guard let v = rest.popFirst(), case .bytes(let b)? = CleanupCLI.goal(v) else { return usage("'--goal' needs the free space you want, like 100GB") }
                goal = b
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(a)'") }
                folders.append(a.hasPrefix("/") ? a : FileManager.default.currentDirectoryPath + "/" + a)
            }
        }
        guard let env = deps.storage else { return usage("storage observation unavailable") }
        var checked: [String] = []
        for f in folders {
            guard case .success(let p) = DiscoveryFolder.check(f, home: env.resolver.homeDirectory) else { return usage("'\(f)' cannot be used: name an own folder inside your home folder or on another disk") }
            checked.append(p)
        }
        checked = DiscoveryFolder.outermost(checked)
        let now = deps.clock.now().wallClock
        var images: [RuntimeImage]?
        if case .success(let i) = await env.runtimeImages() { images = i }
        let map: StorageMap
        switch await StorageMapRun.run(checked, environment: env, runtimes: images, now: now) {
        case .success(let m): map = m
        case .failure(let e): return CLIOutput(exitCode: .tempFailure, stderr: Render.errorLine(e))
        }
        var plan: RecoveryPlan?
        if let goal {
            guard let available = map.availableBytes ?? map.freeBytes else { return CLIOutput(exitCode: .tempFailure, stderr: "The free space could not be read.\n") }
            let c = await SRMCommandLine.collectStorage(env, deps, detailed: true, categories: DerivedDataLayout.categories.union([.packageCache]), budget: .standard, interactive: false)
            var context = CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: nil)
            context.cleanableTools = CleanupFeatureGate.cleanableTools(testHome: nil)
            var review = c.refusal == nil ? CleanupReviewBuilder.review(c.inventory, context: context) : nil
            review?.candidates.removeAll { !DerivedDataLayout.categories.contains($0.category) && $0.category != .packageCache }
            let simulators = try? await deps.inventory()
            var found: DiscoveryReport?
            if !checked.isEmpty, case .success(let r) = await Self.discover(checked, env, now) { found = r.report }
            plan = RecoveryPlanner.plan(targetBytes: goal, availableBytes: available, review: review, map: map,
                                        runtimes: RuntimeAssessor.assess(inventory: simulators, images: images, requiredBuilds: OptimizationCompatibility.requiredBuilds), discovery: found, now: now)
        }
        var out = Phase04CLI.success(Phase04CLI.Parsed(words: [group], json: json, socket: nil), group, deps, Output(map: map, complete: map.isComplete, plan: plan), text)
        if !map.isComplete { out.exitCode = .partial }
        return out
    }

    private static func discover(_ folders: [String], _ env: StorageEnvironment, _ now: Date) async -> Result<DiscoveryRun.Result, DiagnosticError> {
        let work = Task.detached(priority: .utility) { DiscoveryRun.run(folders, options: DiscoveryOptions(), environment: env, now: now) { Task.isCancelled } }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private static func usage(_ m: String) -> CLIOutput {
        CLIOutput(exitCode: .usage, stderr: Render.errorLine(Phase04CLI.usage(m)) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
    }

    private static func size(_ b: UInt64?) -> String { b.map(DiscoveryCLI.size) ?? "unknown" }

    static func text(_ o: Output) -> String {
        let m = o.map
        var s = "Looked at \(m.entries) entries in \(Int(m.seconds.rounded())) s. Nothing was changed.\n"
        if let c = m.container {
            s += "\nDisk \(size(c.capacityBytes)), free \(size(m.freeBytes ?? c.freeBytes)), macOS can free up to \(size(m.purgeableBytes)) more by itself\n"
            for v in c.volumes.sorted(by: { $0.usedBytes > $1.usedBytes }) { s += "  \(size(v.usedBytes))  volume \(v.name)\n" }
        }
        for g in StorageMapGroup.allCases {
            let areas = m.areas.filter { $0.group == g && ($0.state != .complete || ($0.allocatedBytes ?? 0) >= 10_000_000) }.sorted { ($0.allocatedBytes ?? 0) > ($1.allocatedBytes ?? 0) }
            guard !areas.isEmpty else { continue }
            s += "\n\(g.rawValue)\(g == .notRead ? "" : "  \(m.isLowerBound(g) ? "at least " : "")\(size(m.bytes(g)))")\n"
            for a in areas { s += "  \(a.allocatedBytes.map { size($0) + (a.state == .partial ? "+" : "") } ?? "not measured")  \(a.name)  \(a.location)\(a.state == .complete ? "" : "  [\(a.state.rawValue)]")\n" }
        }
        if let e = m.elsewhere { s += "\nNot explained by the places above: \(size(e.lowerBound)) to \(size(e.upperBound)). This is not a cleanup candidate: it holds the places that were not read, snapshots and system data.\n" }
        s += "Sizes are allocated space. Clones count in every place that has one, so the sum can be larger than the disk use.\n"
        guard let p = o.plan else { return s }
        s += "\nGoal: \(size(p.targetBytes)) free. Available now: \(size(p.availableBytes)). Needed: \(size(p.neededBytes)).\n"
        let line = switch p.status {
        case .alreadyFree: "The space is already there.\n"
        case .reachable: "Loadvian can clean up to \(size(p.executableUpperBytes)) after your approval; that covers it.\n"
        case .withManualSteps: "Loadvian can clean up to \(size(p.executableUpperBytes)); together with your own steps up to \(size(p.manualUpperBytes)) more.\n"
        case .notReachable: "Not reachable safely: at least \(size(p.shortfallBytes)) are missing. No rule is relaxed for a goal.\n"
        }
        s += line
        for k in RecoveryKind.allCases {
            let c = p.candidates(k)
            guard !c.isEmpty else { continue }
            s += "\n\(k.rawValue)\n"
            for i in c.prefix(DiscoveryCLI.shown) {
                s += "  \(i.chosen ? "* " : "")\(size(i.measuredBytes))  \(i.name)  \(i.location)\(i.route.map { "  -> \($0.rawValue)" } ?? "")\(i.losesData == true ? "  (loses data)" : "")\(i.reasons.isEmpty ? "" : "  [\(i.reasons.joined(separator: ", "))]")\n"
            }
        }
        return s + "\nAll numbers are upper bounds. The free space is measured again after every cleanup.\n"
    }
}
