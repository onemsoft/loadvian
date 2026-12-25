import Foundation
import HostIntelKit
import SRMCore
import StorageKit

/// M21: `loadvian artifacts <folder>...`. Build output inside projects, linked worktrees and marked build copies, each with what
/// speaks against removing it. Read-only: this version removes none of them.
enum ArtifactCLI {
    static let group = "artifacts"

    struct Report: Codable {
        var folders: [String]
        /// False when the search for projects ended early: there can be more.
        var complete: Bool
        var artifacts: [ArtifactReview]
        var worktrees: [GitWorktree]
        /// Repositories whose worktrees could not be read.
        var unreadRepositories: [String]
        var buildCopies: [BuildCopy]
    }

    static func guardian(_ deps: CLIDependencies) async -> ArtifactGuard {
        let x = await deps.xcode()
        let verified = x.xcodeVersion.flatMap { v in x.buildVersion.map { BuildToolchain(version: v, build: $0).isVerified } } == true
        return ArtifactGuard(busy: { provider in
            guard provider == .xcodeBuild else { return nil }
            guard verified else { return ArtifactBlocker.toolchainUnverified.rawValue }
            let a = ActivitySampler.observe(probe: DarwinProcessProbe(), at: SystemClock().now())
            return a.xcodeRunning == false && a.xcodebuildRunning == false && a.xctestRunning == false ? nil : "build_running"
        })
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies, guardian injected: ArtifactGuard? = nil, temporary: String = "/private/tmp") async -> CLIOutput {
        func usage(_ m: String) -> CLIOutput { CLIOutput(exitCode: .usage, stderr: "loadvian: \(m)\n") }
        var p = Phase04CLI.Parsed()
        var folders: [String] = []
        for a in arguments {
            switch a {
            case "--json": p.json = true
            case group where folders.isEmpty && p.words.isEmpty: p.words = [group]
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(a)'") }
                folders.append(a.hasPrefix("/") ? a : FileManager.default.currentDirectoryPath + "/" + a)
            }
        }
        guard !folders.isEmpty else { return usage("use: loadvian artifacts <folder>... [--json]") }
        guard let env = deps.storage else { return usage("storage observation unavailable") }
        for f in folders {
            guard case .success = DiscoveryFolder.check(f, home: env.resolver.homeDirectory) else { return usage("'\(f)' cannot be used: name an own folder inside your home folder or on another disk") }
        }
        let g: ArtifactGuard
        if let injected { g = injected } else { g = await guardian(deps) }
        guard env.pressure() == .normal else { return CLIOutput(exitCode: .tempFailure, stderr: "The memory of this Mac is under pressure. Try again later.\n") }
        let home = env.resolver.homeDirectory
        let pressure = env.pressure
        let report = await Task.detached(priority: .utility) { () -> Report in
            var options = DiscoveryOptions()
            options.findDuplicates = false
            let found = Discovery(options: options, lastOpened: { _ in nil }, mayContinue: { pressure() == .normal }).run(folders, home: home)
            let projects = Set(found.projects.map(\.path)).sorted()
            var repositories = Set<String>()
            for path in projects + found.folders {
                var up = path
                while up.count > 1 {
                    if access(up + "/.git/HEAD", F_OK) == 0 {
                        repositories.insert(up)
                        break
                    }
                    up = (up as NSString).deletingLastPathComponent
                }
            }
            let trees = repositories.sorted().map { ($0, GitWorktree.read(repository: $0)) }
            return Report(folders: found.folders, complete: found.stop == nil && found.unreadable == 0,
                          artifacts: projects.flatMap(ArtifactRecognizer.targets).map { g.review($0) }.sorted { ($0.allocatedBytes ?? 0, $1.id) > ($1.allocatedBytes ?? 0, $0.id) },
                          worktrees: trees.flatMap { $0.1 ?? [] }, unreadRepositories: trees.filter { $0.1 == nil }.map(\.0), buildCopies: BuildCopy.find(in: temporary))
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
        for w in r.worktrees {
            out += "  \(w.path)  \(w.branch ?? "no branch")\(w.locked ? "  locked" : "")\(w.exists ? "" : "  folder is gone")  of \(w.repository)\n"
        }
        for u in r.unreadRepositories { out += "  \(u)  could not be read\n" }
        if !r.buildCopies.isEmpty { out += "\nMarked build copies\n" }
        for c in r.buildCopies { out += "  \(c.path)  copy of \(c.source), made by \(c.createdBy)\n" }
        out += "\nLoadvian \(r.complete ? "looked at everything in these folders" : "could not look at everything; there can be more") and changed nothing. This version removes none of these.\n"
        return out
    }
}
