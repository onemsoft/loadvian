import Foundation
import SRMCore
import StorageKit

// M19: `loadvian discover <folder>…` and the same run for the app. Read-only; nothing found here can be cleaned by a command.

public enum DiscoveryRun {
    public struct Result: Sendable, Codable {
        public var report: DiscoveryReport
        /// Build data of projects whose folder is gone.
        public var orphanedBuildData: [OrphanedBuildData]

        public init(report: DiscoveryReport, orphanedBuildData: [OrphanedBuildData]) {
            self.report = report
            self.orphanedBuildData = orphanedBuildData
        }
    }

    /// Only at normal memory pressure, and it stops when that changes. Blocks a thread for the length of the run.
    public static func run(_ folders: [String], options: DiscoveryOptions, environment env: StorageEnvironment, now: Date,
                           isCancelled: @escaping @Sendable () -> Bool) -> Swift.Result<Result, DiagnosticError> {
        if let refusal = ScanPolicy.detailedScanRefusal(env.pressure()) { return .failure(refusal) }
        let d = Discovery(options: options, now: now, mayContinue: { ScanPolicy.detailedScanRefusal(env.pressure()) == nil })
        return .success(Result(report: d.run(folders, home: env.resolver.homeDirectory, isCancelled: isCancelled),
                               orphanedBuildData: Discovery.orphans(resolver: env.resolver)))
    }
}

enum DiscoveryCLI {
    static let group = "discover"
    static let shown = 20

    static func run(_ arguments: [String], _ deps: CLIDependencies) async -> CLIOutput {
        var folders: [String] = []
        var json = false
        var options = DiscoveryOptions()
        for a in arguments where a != group || !folders.isEmpty {
            switch a {
            case "--json": json = true
            case "--duplicates": options.findDuplicates = true
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(a)'") }
                folders.append(a.hasPrefix("/") ? a : FileManager.default.currentDirectoryPath + "/" + a)
            }
        }
        guard !folders.isEmpty else { return usage("'\(group)' needs at least one folder") }
        guard let env = deps.storage else { return usage("storage observation unavailable") }
        let parsed = Phase04CLI.Parsed(words: [group], json: json, socket: nil)
        for f in folders {
            if case .failure(let p) = DiscoveryFolder.check(f, home: env.resolver.homeDirectory) {
                let why = switch p {
                case .notAFolder: "is not a folder"
                case .tooBroad: "is too broad: name a folder inside it"
                case .protected: "belongs to the system or holds private data"
                }
                return usage("'\(f)' \(why)")
            }
        }
        let (paths, chosen, now) = (folders, options, deps.clock.now().wallClock)
        let work = Task.detached(priority: .utility) { DiscoveryRun.run(paths, options: chosen, environment: env, now: now) { Task.isCancelled } }
        switch await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() }) {
        case .failure(let e): return CLIOutput(exitCode: .tempFailure, stderr: Render.errorLine(e))
        case .success(let r):
            var out = Phase04CLI.success(parsed, group, deps, r, text)
            if !r.report.isComplete { out.exitCode = .partial }
            return out
        }
    }

    private static func usage(_ m: String) -> CLIOutput {
        CLIOutput(exitCode: .usage, stderr: Render.errorLine(Phase04CLI.usage(m)) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
    }

    static func size(_ b: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: b), countStyle: .file) }

    static func text(_ r: DiscoveryRun.Result) -> String {
        let d = r.report
        var s = "Looked at \(d.entries) entries in \(d.folders.joined(separator: ", ")). Nothing was changed.\n"
        if let stop = d.stop { s += "Stopped early (\(stop.rawValue)): sizes and lists below are incomplete.\n" }
        if d.unreadable > 0 { s += "\(d.unreadable) folders could not be read.\n" }
        let withDependencies = d.projects.filter { !$0.dependencies.isEmpty }
        if !withDependencies.isEmpty {
            s += "\nDependency folders\n"
            for p in withDependencies.prefix(shown) {
                for f in p.dependencies {
                    s += "  \(size(f.ownBytes))\(f.complete ? "" : "+")\(f.sharedFiles > 0 ? " and \(f.sharedFiles) shared files" : "")  \(f.path)  [\(f.assessment.rawValue): \(f.reasons.map(\.rawValue).joined(separator: ", "))]\n"
                }
            }
        }
        if !d.largeFiles.isEmpty {
            s += "\nLarge files\n"
            for f in d.largeFiles.prefix(shown) { s += "  \(size(f.allocatedBytes))  \(f.path)  [\(f.assessment.rawValue): \(f.reasons.map(\.rawValue).joined(separator: ", "))]\n" }
        }
        if d.comparedFiles != nil {
            s += "\nSame content\n"
            if d.duplicates.isEmpty { s += "  none found\n" }
            for g in d.duplicates.prefix(shown) { s += "  \(g.paths.count) x \(size(g.fileBytes)), up to \(size(g.reclaimableUpperBytes)) saved\n" + g.paths.map { "    \($0)\n" }.joined() }
        }
        if !r.orphanedBuildData.isEmpty {
            s += "\nBuild data without a project\n"
            for o in r.orphanedBuildData { s += "  \(o.directory)  [\(o.assessment.rawValue): \(o.reasons.map(\.rawValue).joined(separator: ", "))]\n" }
        }
        return s + "\nregenerable: can be installed again from the lock file next to it. Loadvian deletes none of these.\n"
    }
}
