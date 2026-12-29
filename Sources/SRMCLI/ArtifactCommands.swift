import Foundation
import HostIntelKit
import IPCKit
import SRMCore
import StorageKit

/// M21: `loadvian artifacts <folder>...`. Build output inside projects, linked worktrees and marked build copies, each with what
/// speaks against removing it. `--remove` and `--finish` delete one approved folder after a typed confirmation, for the kinds the
/// release gate names.
enum ArtifactCLI {
    static let group = "artifacts"

    struct Report: Codable {
        var folders: [String]
        /// False when the search for projects ended early: there can be more.
        var complete: Bool
        var artifacts: [ArtifactReview]
        var worktrees: [WorktreeReview]
        /// Repositories whose worktrees could not be read.
        var unreadRepositories: [String]
        var buildCopies: [BuildCopy]
    }

    static func guardian(_ deps: CLIDependencies, staleSwift: Bool = CleanupReleaseGate.staleSwiftOutput) async -> ArtifactGuard {
        let x = await deps.xcode()
        let verified = x.xcodeVersion.flatMap { v in x.buildVersion.map { BuildToolchain(version: v, build: $0).isVerified } } == true
        var g = ArtifactGuard(busy: { provider in
            guard provider == .xcodeBuild else { return nil }
            guard verified else { return ArtifactBlocker.toolchainUnverified.rawValue }
            let a = ActivitySampler.observe(probe: DarwinProcessProbe(), at: SystemClock().now())
            return a.xcodeRunning == false && a.xcodebuildRunning == false && a.xctestRunning == false ? nil : "build_running"
        })
        g.makesSwiftLock = staleSwift && verified
        return g
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies, guardian injected: ArtifactGuard? = nil, temporary: String = "/private/tmp", coordination: (any ArtifactCoordination)? = nil,
                    standstill: () -> Result<ProductionStandstill, ProductionStandstill.Problem> = { ProductionStandstill.acquire() }, approvals: SingleUseApprovals = SingleUseApprovals(),
                    confirm: (String) -> Bool = { ProductionCLI.confirm($0, approve: true) }) async -> CLIOutput {
        func usage(_ m: String) -> CLIOutput { CLIOutput(exitCode: .usage, stderr: "loadvian: \(m)\n") }
        var p = Phase04CLI.Parsed()
        var folders: [String] = []
        var act = Action()
        var rest = arguments[...]
        while let a = rest.popFirst() {
            switch a {
            case "--json": p.json = true
            case "--deep": act.deep = true
            case "--leftovers": act.verb = .leftovers
            case "--finish":
                guard let v = rest.popFirst(), !v.hasPrefix("-") else { return usage("--finish needs the id that --leftovers shows") }
                act.verb = .finish(v)
            case "--remove", "--socket", "--test-home", "--trial-project":
                guard let v = rest.popFirst(), v.hasPrefix("/") else { return usage("\(a) needs an absolute path") }
                switch a {
                case "--remove": act.verb = .remove(v)
                case "--socket": p.socket = v
                case "--test-home": act.testHome = v
                default: act.trialProject = v
                }
            case group where folders.isEmpty && p.words.isEmpty: p.words = [group]
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(a)'") }
                folders.append(a.hasPrefix("/") ? a : FileManager.default.currentDirectoryPath + "/" + a)
            }
        }
        if act.verb != nil {
            guard folders.isEmpty else { return usage("--remove, --finish and --leftovers take no other folder") }
            return await perform(act, p, deps, guardian: injected, coordination: coordination, standstill: standstill, approvals: approvals, confirm: confirm)
        }
        guard act == Action(deep: act.deep), p.socket == nil else { return usage("--test-home, --trial-project and --socket belong to --remove, --finish or --leftovers") }
        guard !folders.isEmpty else { return usage("use: loadvian artifacts <folder>... [--json]") }
        guard let env = deps.storage else { return usage("storage observation unavailable") }
        for f in folders {
            guard case .success = DiscoveryFolder.check(f, home: env.resolver.homeDirectory) else { return usage("'\(f)' cannot be used: name an own folder inside your home folder or on another disk") }
        }
        var g: ArtifactGuard
        if let injected { g = injected } else { g = await guardian(deps) }
        g.deep = act.deep
        let reviewer = g
        guard env.pressure() == .normal else { return CLIOutput(exitCode: .tempFailure, stderr: "The memory of this Mac is under pressure. Try again later.\n") }
        let home = env.resolver.homeDirectory
        let pressure = env.pressure
        let report = await Task.detached(priority: .utility) { () -> Report in
            var options = DiscoveryOptions()
            options.findDuplicates = false
            let found = Discovery(options: options, lastOpened: { _ in nil }, mayContinue: { pressure() == .normal }).run(folders, home: home)
            let projects = Set(found.projects.map(\.path)).sorted()
            let trees = WorktreeReview.repositories(of: projects + found.folders).map { ($0, GitWorktree.read(repository: $0)) }
            return Report(folders: found.folders, complete: found.stop == nil && found.unreadable == 0,
                          artifacts: projects.flatMap { reviewer.reviews($0) }.sorted { ($0.allocatedBytes ?? 0, $1.id) > ($1.allocatedBytes ?? 0, $0.id) },
                          worktrees: trees.flatMap { $0.1 ?? [] }.map { WorktreeReview.review($0) }, unreadRepositories: trees.filter { $0.1 == nil }.map(\.0), buildCopies: BuildCopy.find(in: temporary))
        }.value
        return Phase04CLI.success(p, group, deps, report, text)
    }

    static func text(_ r: Report) -> String {
        var out = "Build output in projects\n"
        if r.artifacts.isEmpty { out += "  none recognized\n" }
        for a in r.artifacts {
            out += "  \(a.allocatedBytes.map(MaintenanceCLI.size) ?? "size unknown")  \(a.target.path)  [\(a.target.provider.rawValue)]"
            out += a.isEligible ? "  can be rebuilt\n" : "  keep: \(a.blockers.map(\.rawValue).joined(separator: ", "))\n"
        }
        if !r.worktrees.isEmpty { out += "\nGit worktrees\n" }
        for v in r.worktrees {
            let w = v.worktree
            out += "  \(v.allocatedBytes.map(MaintenanceCLI.size) ?? "size unknown")  \(w.path)  \(w.branch ?? "no branch")\(w.locked ? "  locked" : "")\(w.exists ? "" : "  folder is gone")  of \(w.repository)\n"
            if !v.reasons.isEmpty { out += "    keep: \(v.reasons.map(\.rawValue).joined(separator: ", "))\n" }
            if v.unknownCount > 0 { out += "    not in git: \(v.unknownToGit.joined(separator: ", "))\(v.unknownCount > v.unknownToGit.count ? " and \(v.unknownCount - v.unknownToGit.count) more" : "")\n" }
            if let p = v.previewCommand { out += "    look first: \(p)\n" }
            if let c = v.command { out += "    if you do not need it any more: \(c)\n" }
        }
        for u in r.unreadRepositories { out += "  \(u)  could not be read\n" }
        if !r.buildCopies.isEmpty { out += "\nMarked build copies\n" }
        for c in r.buildCopies { out += "  \(c.path)  copy of \(c.source), made by \(c.createdBy)\n" }
        out += "\nLoadvian \(r.complete ? "looked at everything in these folders" : "could not look at everything; there can be more") and changed nothing.\(CleanupReleaseGate.developerArtifacts.isEmpty ? " This version removes none of these." : "")\n"
        return out
    }

    // MARK: - One approved folder

    struct Action: Equatable {
        enum Verb: Equatable { case remove(String), finish(String), leftovers }
        var verb: Verb?
        var testHome: String?
        var trialProject: String?
        var deep = false
    }

    struct ActionData: Codable {
        struct Left: Codable {
            var id: String
            var path: String
            /// False: Loadvian does not touch it any more; look at it yourself.
            var canFinish: Bool
            var allocatedBytes: UInt64?
            var location: String
        }
        var path: String?
        var result: String?
        var deletedEntries: Int?
        var freedBytes: Int64?
        var leftovers: [Left] = []
    }

    private static func perform(_ act: Action, _ p: Phase04CLI.Parsed, _ deps: CLIDependencies, guardian injected: ArtifactGuard?, coordination injectedCoordination: (any ArtifactCoordination)?,
                                standstill: () -> Result<ProductionStandstill, ProductionStandstill.Problem>, approvals: SingleUseApprovals, confirm: (String) -> Bool) async -> CLIOutput {
        func refuse(_ code: String, _ m: String) -> CLIOutput { Phase04CLI.failure(p, group, deps, DiagnosticError(code: .unrecognized(code), message: m), .refused) }
        func usage(_ m: String) -> CLIOutput { CLIOutput(exitCode: .usage, stderr: "loadvian: \(m)\n") }
        guard let env = deps.storage else { return usage("storage observation unavailable") }
        var home: CleanupTestHome?
        if let path = act.testHome {
            do throws(CleanupTestHome.Problem) { home = try CleanupTestHome(path) } catch { return refuse(error.rawValue, "The test home cannot be used.") }
        }
        // A trial on a real project (V-4010): exactly this one, a development build, a service of its own, and no other Loadvian beside it.
        var alone: ProductionStandstill?
        defer { withExtendedLifetime(alone) {} }
        if act.trialProject != nil {
            guard CleanupFeatureGate.developmentBuild else { return refuse("feature_disabled", "Trial projects are for development builds only.") }
            guard home != nil else { return usage("--trial-project needs --test-home for the isolated service and the records") }
            switch standstill() {
            case .success(let s): alone = s
            case .failure(let e): return refuse(e.rawValue, "A trial runs only while the installed Loadvian service does not run.")
            }
        }
        let live = DaemonCleanupCoordination(socketPath: p.socket ?? home?.socketPath ?? deps.socketPath(), surface: .cli, appInstanceID: "cli-" + UUID().uuidString.lowercased())
        let gate = ArtifactGate.current(testHome: home, trialProject: act.trialProject)
        guard !act.deep || gate.allowsDeep else { return refuse("not_released", "This version of Loadvian only shows what a deep cleanup would find.") }
        var g: ArtifactGuard
        if let injected { g = injected } else { g = await guardian(deps, staleSwift: gate.allowsStaleSwift) }
        g.deep = act.deep
        let service = ArtifactCleanup(guardian: g, coordination: injectedCoordination ?? live, journal: ArtifactJournal(home: home?.path ?? env.resolver.homeDirectory),
                                      gate: gate, calm: { env.pressure() == .normal })
        func answer(_ path: String, _ o: ArtifactOutcome) -> CLIOutput {
            switch o {
            case .removed(let s, let before, let after):
                let freed = before.flatMap { b in after.map { Int64(clamping: $0) - Int64(clamping: b) } }
                return Phase04CLI.success(p, group, deps, ActionData(path: path, result: "removed", deletedEntries: s.deleted, freedBytes: freed)) { d in
                    "Deleted \(s.deleted) entries of \(path).\n" + (d.freedBytes.map { "Free space of the disk changed by \($0 < 0 ? "-" : "+")\(MaintenanceCLI.size(UInt64($0.magnitude))). Other programs change it as well.\n" } ?? "The free space could not be compared.\n")
                }
            case .refused("approval_invalid"): return refuse("approval_invalid", "The approval is older than \(Int(SingleUseApprovals.seconds)) seconds. Nothing was deleted. Run the command again.")
            case .refused(let c): return refuse(c, "Nothing was deleted. The folder is where it was.")
            case .partial(let c, let l): return refuse("partial", "Something is left (\(c)) in \(l). See: loadvian artifacts --leftovers")
            case .uncertain("journal_failed"): return refuse("uncertain", "The removal has ended, but its result could not be saved. Run: loadvian cleanup recover")
            case .uncertain(let c): return refuse("uncertain", "The result is not known (\(c)). Run: loadvian cleanup recover")
            }
        }
        func matches() async -> Bool {
            if injectedCoordination != nil { return true }
            return CleanupFeatureGate.matches(await live.service(), testHome: home)
        }
        switch act.verb {
        case .remove(let path):
            guard let t = ArtifactRecognizer.target(at: path) else { return refuse("not_found", "No build tool wrote a folder with this path, or Loadvian does not recognize it.") }
            guard service.gate.permits(t) else { return refuse("not_released", "This version of Loadvian does not remove this kind of folder.") }
            guard await matches() else { return refuse("cleanup_namespace_refused", "The Loadvian service that belongs to these files did not answer.") }
            guard service.calm() else { return refuse("memory_pressure", "The memory of this Mac is under pressure. Try again later.") }
            let r = g.review(t)
            guard let id = r.identity, let approval = approvals.grant(r) else { return refuse("not_ready", "Keep this folder: \(r.blockers.map(\.rawValue).joined(separator: ", ")).") }
            let what = "delete \(path) for good: \(id.content.files) files, \(MaintenanceCLI.size(id.content.allocatedBytes)). It does not go to the Trash and cannot be brought back; \(rebuild(t.provider)) makes it again.\(act.deep ? " You worked on this project lately: it does not run until you do that." : "")"
            guard confirm(what) else { return ProductionCLI.notConfirmed(p, group, deps) }
            return answer(path, await service.run(id, approval: approval, in: approvals))
        case .finish(let id):
            guard let l = service.leftovers().first(where: { $0.id == id }) else { return refuse("not_found", "Nothing is left of an operation with this id.") }
            guard service.gate.permits(l.target) else { return refuse("not_released", "This version of Loadvian does not remove this kind of folder.") }
            guard await matches() else { return refuse("cleanup_namespace_refused", "The Loadvian service that belongs to these files did not answer.") }
            guard let content = l.now?.content, let approval = approvals.grant(l) else { return refuse("leftover_unreadable", "Loadvian does not touch what is left any more. Look at it yourself: \(l.location)") }
            guard confirm("delete what is left of \(l.target.path) for good: \(content.files) files, \(MaintenanceCLI.size(content.allocatedBytes)) in \(l.location).") else { return ProductionCLI.notConfirmed(p, group, deps) }
            return answer(l.target.path, await service.finish(l, approval: approval, in: approvals))
        default:
            let all = service.leftovers().map { ActionData.Left(id: $0.id, path: $0.target.path, canFinish: $0.now != nil, allocatedBytes: $0.now?.content?.allocatedBytes, location: $0.location) }
            return Phase04CLI.success(p, group, deps, ActionData(leftovers: all)) { d in
                d.leftovers.isEmpty ? "Nothing is left of earlier removals.\n"
                    : d.leftovers.map { "\($0.id)  \($0.allocatedBytes.map(MaintenanceCLI.size) ?? "size unknown")  \($0.path)  \($0.canFinish ? "loadvian artifacts --finish \($0.id)" : "look at it yourself:")  \($0.location)\n" }.joined()
            }
        }
    }

    static func rebuild(_ p: ArtifactProvider) -> String {
        switch p {
        case .xcodeBuild: "the next build in Xcode"
        case .swiftPM: "the next 'swift build'"
        case .nextJS: "the next 'next build' or 'next dev'"
        case .nodeModules: "'npm ci', which downloads the packages again"
        case .buildCopy: "nothing"
        }
    }
}
