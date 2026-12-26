import AdvisorKit
import Foundation
import IPCKit
import ProviderKit
import SRMCore
import StorageKit

// M21: `loadvian map` and the same run for the app. Read-only. With `--goal` it adds the recovery plan; cleaning stays with
// `loadvian cleanup` and the app, each with its own approval.

public enum StorageMapRun {
    /// Free now, and what macOS says it can free by itself. No scan. Nil: unknown.
    public static func freeSpace(home: String) -> (UInt64, UInt64)? {
        freeSpace(DarwinVolumeCapacityProbe().volume(path: home, label: "~", at: SystemClock().now()))
    }

    static func freeSpace(_ v: StorageVolume?) -> (UInt64, UInt64)? {
        func bytes(_ m: Measured<Int64>?) -> UInt64? { m.flatMap { $0.isValid ? $0.value : nil }.flatMap { UInt64(exactly: $0) } }
        guard let free = bytes(v?.availableBytes) else { return nil }
        let all = bytes(v?.availableForImportantUsageBytes) ?? free
        return (free, all > free ? all - free : 0)
    }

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
        /// Nil only with a stored look that holds no map.
        var map: StorageMap?
        var complete: Bool
        var plan: RecoveryPlan?
        /// Set when this is an earlier look: its age, and why there was no new one.
        var dated: Dated?
    }

    struct Dated: Codable {
        var measuredAt: Date
        var ageSeconds: Double
        /// `asked`, or the code of the refusal such as `memory_pressure`.
        var reason: String
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies) async -> CLIOutput {
        var folders: [String] = []
        var json = false
        var goal: UInt64?
        var last = false
        var rest = arguments[...]
        if let i = rest.firstIndex(of: group) { rest.remove(at: i) }
        while let a = rest.popFirst() {
            switch a {
            case "--json": json = true
            case "--last": last = true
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
        let store = StorageSnapshotStore(home: env.resolver.homeDirectory)
        if last { return await stored(store, "asked", goal, json, env, deps, now) ?? CLIOutput(exitCode: .tempFailure, stderr: "No earlier look is stored. Run '\(SRMIdentity.cliName) map' when memory pressure is normal.\n") }
        var images: [RuntimeImage]?
        if case .success(let i) = await env.runtimeImages() { images = i }
        let map: StorageMap
        switch await StorageMapRun.run(checked, environment: env, runtimes: images, now: now) {
        case .success(let m): map = m
        case .failure(let e):
            // Under memory pressure the last look is still of use; it is never taken for a new one.
            if let old = await stored(store, e.code.rawValue, goal, json, env, deps, now) { return old }
            return CLIOutput(exitCode: .tempFailure, stderr: Render.errorLine(e))
        }
        var plan: RecoveryPlan?
        if let goal {
            guard let free = map.freeBytes else { return CLIOutput(exitCode: .tempFailure, stderr: "The free space could not be read.\n") }
            let c = await SRMCommandLine.collectStorage(env, deps, detailed: true, categories: DerivedDataLayout.categories.union([.packageCache]), budget: .standard, interactive: false)
            var context = CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: nil)
            context.cleanableTools = CleanupFeatureGate.cleanableTools(testHome: nil)
            var review = c.refusal == nil ? CleanupReviewBuilder.review(c.inventory, context: context) : nil
            review?.candidates.removeAll { !DerivedDataLayout.categories.contains($0.category) && $0.category != .packageCache }
            let simulators = try? await deps.inventory()
            var found: DiscoveryReport?
            if !checked.isEmpty, case .success(let r) = await Self.discover(checked, env, now) { found = r.report }
            store.save(review: review, discovery: found, now: now)
            plan = RecoveryPlanner.plan(targetBytes: goal, freeBytes: free, purgeableBytes: map.purgeableBytes ?? 0, review: review, map: map,
                                        runtimes: RuntimeAssessor.assess(inventory: simulators, images: images, requiredBuilds: OptimizationCompatibility.requiredBuilds), discovery: found,
                                        removable: removable(found), runtimeRemoval: CleanupReleaseGate.runtimeRemoval, now: now)
        }
        store.save(map: map, now: now)
        var out = Phase04CLI.success(Phase04CLI.Parsed(words: [group], json: json, socket: nil), group, deps, Output(map: map, complete: map.isComplete, plan: plan), text)
        if !map.isComplete { out.exitCode = .partial }
        return out
    }

    static func removable(_ d: DiscoveryReport?) -> Set<String> {
        let gate = ArtifactGate()
        return Set((d?.projects.map(\.path) ?? []).flatMap(ArtifactRecognizer.targets).filter(gate.permits).map(\.path))
    }

    /// The stored look, with the free space of now. Reads small files and names only.
    private static func stored(_ store: StorageSnapshotStore, _ reason: String, _ goal: UInt64?, _ json: Bool, _ env: StorageEnvironment, _ deps: CLIDependencies, _ now: Date) async -> CLIOutput? {
        guard let s = store.load(now: now), let at = s.measuredAt else { return nil }
        var plan: RecoveryPlan?
        if let goal, let free = StorageMapRun.freeSpace(env.volume(deps.clock.now())) {
            let images = await env.runtimeImages()
            plan = RecoveryPlanner.plan(targetBytes: goal, freeBytes: free.0, purgeableBytes: free.1, review: s.review, map: s.map,
                                        runtimes: RuntimeAssessor.assess(inventory: try? await deps.inventory(), images: try? images.get(), requiredBuilds: OptimizationCompatibility.requiredBuilds),
                                        discovery: s.discovery, removable: removable(s.discovery), runtimeRemoval: CleanupReleaseGate.runtimeRemoval, dated: true, now: s.review?.createdAt ?? now)
        }
        var out = Phase04CLI.success(Phase04CLI.Parsed(words: [group], json: json, socket: nil), group, deps,
                                     Output(map: s.map, complete: false, plan: plan, dated: Dated(measuredAt: at, ageSeconds: max(now.timeIntervalSince(at), 0), reason: reason)), text)
        out.exitCode = .partial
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
        var s = ""
        if let d = o.dated {
            s += "Earlier look of \(Phase04CLI.Text.date(d.measuredAt)), \(age(d.ageSeconds)) old\(d.reason == "asked" ? "" : ". No new look: \(d.reason)"). It is information only; every cleanup reads again.\n"
        }
        if let m = o.map { s += places(m, dated: o.dated != nil) }
        guard let p = o.plan else { return s }
        return s + text(p)
    }

    static func age(_ s: Double) -> String { s < 7_200 ? "\(Int(s / 60)) min" : s < 172_800 ? "\(Int(s / 3_600)) h" : "\(Int(s / 86_400)) days" }

    private static func places(_ m: StorageMap, dated: Bool) -> String {
        var s = dated ? "" : "Looked at \(m.entries) entries in \(Int(m.seconds.rounded())) s. Nothing was changed.\n"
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
        return s
    }

    static func text(_ p: RecoveryPlan) -> String {
        var s = "\nGoal: \(size(p.targetBytes)) free. Free now: \(size(p.freeBytes)). Needed: \(size(p.neededBytes)).\n"
        if p.purgeableBytes > 0 { s += "macOS may free up to \(size(p.purgeableBytes)) more by itself when it needs the space. Nobody can make it do so, so it does not count here.\n" }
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
