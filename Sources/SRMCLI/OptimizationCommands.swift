import Foundation
import IPCKit
import ProviderKit
import SRMCore

/// `loadvian optimize …` (M9). `apply`, `restore` and nothing else change a simulator, and only after a typed
/// confirmation on an interactive terminal: an agent without a terminal cannot approve anything, and the service
/// accepts holds from this command group or the app only (never from `loadvian mcp`).
enum OptimizationCLI {
    static let group = "optimize"

    struct Parsed: Equatable {
        var words: [String] = []
        var json = false
        var socket: String?
        var profile: OptimizationProfile?
        var keep: Set<String> = []
    }

    static func usage(_ m: String) -> DiagnosticError { DiagnosticError(code: .usage, message: m) }

    static func parse(_ arguments: [String]) -> Result<Parsed, DiagnosticError> {
        var p = Parsed()
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "--json": p.json = true
            case "--socket", "--profile", "--keep":
                guard i + 1 < arguments.count else { return .failure(usage("\(a) needs a value")) }
                i += 1
                let v = arguments[i]
                switch a {
                case "--socket":
                    guard v.hasPrefix("/") else { return .failure(usage("--socket must be an absolute path")) }
                    p.socket = v
                case "--profile":
                    guard let profile = OptimizationProfile(rawValue: v) else {
                        return .failure(usage("--profile must be balanced or maximum"))
                    }
                    p.profile = profile
                default:
                    let ids = v.split(separator: ",").map(String.init)
                    guard !ids.isEmpty, ids.allSatisfy(SimSlimProvider.isValidCatalogID) else {
                        return .failure(usage("--keep needs category ids, e.g. widgets,health (see 'optimize profiles')"))
                    }
                    p.keep.formUnion(ids)
                }
            default:
                if a.hasPrefix("-") { return .failure(usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'")) }
                p.words.append(a)
            }
            i += 1
        }
        return .success(p)
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies, service injected: SimulatorOptimizationService? = nil,
                    confirm: (String) -> Bool = { ProductionCLI.confirm($0, approve: true) }) async -> CLIOutput {
        let p: Parsed
        switch parse(arguments) {
        case .success(let v): p = v
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        let name = p.words.prefix(2).joined(separator: " ")
        let p4 = Phase04CLI.Parsed(words: p.words, json: p.json)
        func bad(_ m: String) -> CLIOutput { Phase04CLI.failure(p4, name, deps, usage(m), .usage) }
        func refused(_ e: OptimizationRefusal) -> CLIOutput {
            let d = DiagnosticError(code: .unrecognized(e.code.rawValue), message: Text.refusal(e.code),
                                    context: e.detail.map { ["detail": $0] } ?? [:])
            return Phase04CLI.failure(p4, name, deps, d, exitCode(e.code))
        }
        if p.words == ["optimize", "eligibility"] {
            guard p.profile == nil, p.keep.isEmpty else { return bad("'optimize eligibility' takes no profile options") }
            do throws(DiagnosticError) {
                return Phase04CLI.success(p4, name, deps, try await OptimizationEligibility.collect(deps, socket: p.socket ?? deps.socketPath()),
                                          OptimizationEligibility.text)
            } catch { return Phase04CLI.failure(p4, name, deps, error, ExitCode.forDiagnostic(error.code)) }
        }
        let service = injected ?? .live(deps, surface: .cli, socketPath: p.socket)

        if p.words == ["optimize", "profiles"] {
            guard p.profile == nil, p.keep.isEmpty else { return bad("'optimize profiles' takes no profile options") }
            switch await service.catalog() {
            case .success(let c): return Phase04CLI.success(p4, name, deps, ProfilesData(c), Text.profiles)
            case .failure(let e): return refused(e)
            }
        }
        if p.words == ["optimize", "downgrade-check"] {
            guard p.profile == nil, p.keep.isEmpty else { return bad("'optimize downgrade-check' takes no profile options") }
            switch await service.downgradeCheck() {
            case .success(let c):
                var out = Phase04CLI.success(p4, name, deps, DowngradeData(c), Text.downgrade)
                if !c.isSafe { out.exitCode = .refused }
                return out
            case .failure(let e): return refused(e)
            }
        }
        guard p.words.count == 3, let verb = Verb(rawValue: p.words[1]) else {
            return bad("use: optimize profiles | eligibility | downgrade-check | status|preview|apply|restore|recover <UDID>")
        }
        let udid = p.words[2]
        guard SimSlimProvider.canonicalUDID(udid) == udid else { return bad("needs an exact uppercase simulator UDID") }
        let takesProfile = verb == .preview || verb == .apply
        guard takesProfile || (p.profile == nil && p.keep.isEmpty) else { return bad("--profile and --keep are for preview and apply") }

        switch verb {
        case .status, .recover:
            switch verb == .status ? await service.status(udid: udid) : await service.recover(udid: udid) {
            case .success(let s): return Phase04CLI.success(p4, name, deps, s, Text.status)
            case .failure(let e): return refused(e)
            }
        case .preview, .apply, .restore:
            let r: Result<OptimizationPreview, OptimizationRefusal>
            if takesProfile {
                guard let profile = p.profile else { return bad("--profile balanced|maximum is required") }
                r = await service.preview(udid: udid, profile: profile, keeping: p.keep)
            } else {
                r = await service.restorePreview(udid: udid)
            }
            let preview: OptimizationPreview
            switch r {
            case .success(let v): preview = v
            case .failure(let e): return refused(e)
            }
            if verb == .preview { return Phase04CLI.success(p4, name, deps, preview, Text.preview) }
            guard confirm(Text.preview(preview)) else { return ProductionCLI.notConfirmed(p4, name, deps) }
            switch await service.execute(preview, progress: { phase in
                FileHandle.standardError.write(Data("\(Text.phase(phase))\n".utf8))
            }) {
            case .failure(let e): return refused(e)
            case .success(let report):
                var out = Phase04CLI.success(p4, name, deps, report, Text.report)
                out.exitCode = switch report.outcome {
                case .verified: .success
                case .notApplied: .refused
                case .partial, .uncertain: .partial
                }
                return out
            }
        }
    }

    enum Verb: String { case status, preview, apply, restore, recover }

    static func exitCode(_ c: OptimizationRefusal.Code) -> ExitCode {
        switch c {
        case .providerNotInstalled, .providerIncompatible, .serviceUnavailable, .serviceOutdated, .notReleased: .unavailable
        case .deviceChanging, .memoryPressure, .inventoryNotReady, .activeLease, .deviceInUse, .activityUnknown, .anotherOperation,
             .operationStillRunning: .tempFailure
        case .unknownCategory: .usage
        default: .refused
        }
    }

    struct DowngradeData: Codable {
        var safe: Bool
        var unresolved: [String]
        var unreadableRecords: [String]
        var stillOptimized: [String]

        init(_ c: OptimizationDowngradeCheck) {
            safe = c.isSafe
            unresolved = c.unresolved.sorted()
            unreadableRecords = c.unreadable.sorted()
            stillOptimized = c.changed.sorted()
        }
    }

    struct ProfilesData: Codable {
        struct Profile: Codable {
            var id: String
            var keptCategories: [String]
            var disabledCategories: [String]
        }
        var providerVersion: String
        /// System builds and device families on which optimizing was physically verified.
        var supportedRuntimes: String
        var compatibilityRevision: Int
        var profiles: [Profile]
        var categories: [OptimizationCategory]

        init(_ c: OptimizationCatalog) {
            providerVersion = c.providerVersion
            supportedRuntimes = OptimizationCompatibility.scope
            compatibilityRevision = OptimizationCompatibility.revision
            categories = c.categories
            profiles = OptimizationProfile.allCases.map { p in
                let target = p.target(in: c)
                let off = c.categories.filter { !target.isDisjoint(with: $0.labels) }.map(\.id)
                return Profile(id: p.rawValue, keptCategories: c.categories.map(\.id).filter { !off.contains($0) }, disabledCategories: off)
            }
        }
    }

    enum Text {
        static func megabytes(_ b: UInt64) -> String { "\(b / 1_048_576) MB" }

        static func profiles(_ d: ProfilesData) -> String {
            var s = "SimSlim \(d.providerVersion) · verified for: \(d.supportedRuntimes)\n"
            for p in d.profiles {
                s += "\n\(p.id)\n  turns off: \(p.disabledCategories.joined(separator: ", "))\n"
                s += "  keeps:     \(p.keptCategories.isEmpty ? "-" : p.keptCategories.joined(separator: ", "))\n"
            }
            s += "\nCategories:\n"
            for c in d.categories { s += "  \(c.id): \(c.downside)\n" }
            return s + "\nKeep single categories with --keep <id,...>. The services stay off until the simulator restarts.\n"
        }

        static func status(_ s: OptimizationStatus) -> String {
            var out = "\(s.name) (\(s.udid))\n  runtime:  \(s.runtime), \(s.deviceFamily ?? "unknown family"), \(s.bootState)\n  verified: \(s.runtimeVerified ? "yes" : "no, reading only")\n  state:    \(s.state.rawValue)"
            if let p = s.profile { out += " (profile: \(p.rawValue))" }
            out += "\n"
            if let n = s.disabledServices { out += "  stopped or off: \(n) services\(s.affectedCategories.isEmpty ? "" : " in " + s.affectedCategories.joined(separator: ", "))\n" }
            if let m = s.memory?.medianBytes { out += "  memory:   \(megabytes(m)) now (one reading, installed apps excluded)\n" }
            if s.comparison == nil, !s.comparisonObstacles.isEmpty {
                out += "  last optimization: no memory comparison (\(obstacles(s.comparisonObstacles)))\n"
            }
            if let c = s.comparison { out += "  last optimization: \(comparison(c))\n" }
            if s.state == .needsRecovery { out += "  An operation was interrupted. Run: \(SRMIdentity.cliName) optimize recover \(s.udid)\n" }
            if let r = s.refusal.flatMap(OptimizationRefusal.Code.init(rawValue:)) { out += "  note:     \(refusal(r))\n" }
            return out
        }

        static func preview(_ p: OptimizationPreview) -> String {
            var s = p.operation == .optimize
                ? "Optimize \(p.name) (\(p.udid), \(p.runtime), \(p.deviceFamily)) with profile \(p.profile?.rawValue ?? "-")\n"
                : "Restore \(p.name) (\(p.udid), \(p.runtime)): after you restart it, all its services run again\n"
            if p.operation == .optimize { s += "  service list: SimSlim \(p.tool.version), verified build \(p.tool.executableSHA256.prefix(12))\n" }
            s += "  background services stopped: \(p.current.count) now, \(p.target.count) afterwards\n"
            if !p.effects.isEmpty {
                s += "  will not work or may fail afterwards:\n"
                for e in p.effects { s += "    \(e.id): \(e.downside)\n" }
            }
            s += p.operation == .restore ? "  Loadvian does not restart it. After your confirmation, restart it yourself within 10 minutes; Loadvian waits and checks the result:\n"
                + "    Simulator app: Device > Restart, or: xcrun simctl shutdown \(p.udid) && xcrun simctl boot \(p.udid)\n"
                + "  Apps running in it close when you restart it. Save your work first.\n"
                : "  The simulator keeps running. This lasts until it is shut down or restarted; no setting is stored.\n"
                + "  Apps already open may lose functions that use these services. Going back later needs a restart of the simulator.\n"
            s += "  Apps and data in the simulator are not deleted.\(p.operation == .optimize ? " It takes up to a few minutes and cannot be cancelled." : "")\n"
            return s
        }

        static func comparison(_ c: FootprintComparison) -> String {
            let word = c.differenceBytes >= 0 ? "less" : "more"
            var s = "\(megabytes(c.differenceBytes.magnitude)) \(word) memory (±\(megabytes(c.uncertaintyBytes)), \(Int(abs(c.percent).rounded())) %), \(c.quality.rawValue)"
            if !c.caveats.isEmpty { s += " [\(c.caveats.map(\.rawValue).joined(separator: ", "))]" }
            return s
        }

        static func obstacles(_ o: [FootprintComparison.Obstacle]) -> String {
            o.map {
                switch $0 {
                case .notMeasured: "the simulator was not running or could not be measured"
                case .incomplete: "some processes could not be read"
                case .fewReadings: "too few readings"
                case .differentUptime: "the simulator had been running for a materially different time"
                case .differentWorkload: "different apps were running"
                }
            }.joined(separator: "; ")
        }

        static func downgrade(_ d: DowngradeData) -> String {
            if d.safe { return "No simulator is changed by Loadvian and no operation is open: an older version can be used.\n" }
            var s = "Do not go back to an older version yet.\n"
            for u in d.unresolved { s += "  \(u): interrupted or running operation. Run: \(SRMIdentity.cliName) optimize recover \(u)\n" }
            for u in d.stillOptimized { s += "  \(u): still optimized. Run: \(SRMIdentity.cliName) optimize restore \(u)\n" }
            for u in d.unreadableRecords { s += "  \(u): its record cannot be read.\n" }
            return s
        }

        static func report(_ r: OptimizationReport) -> String {
            var s: String = switch r.outcome {
            case .verified: r.operation == .optimize ? "Optimized until the simulator is shut down or restarted. The stopped services were read back twice.\n"
                : "Restored. The simulator was restarted and every service from before is loaded again.\n"
            case .notApplied: r.operation == .optimize ? "Nothing changed.\n" : "The simulator was not restarted. Nothing changed; its services are still stopped.\n"
            case .partial: r.operation == .optimize ? "Only a part was applied. Run 'optimize restore' to go back, or 'optimize apply' again.\n"
                : "Not everything is back. Run 'optimize restore' again.\n"
            case .uncertain: "Not completed: \(r.problem.map(problem) ?? "the result could not be verified.")\n"
                + "Loadvian keeps this simulator blocked until you run: \(SRMIdentity.cliName) optimize recover \(r.udid)\n"
            }
            if let c = r.comparison { s += "Memory: \(comparison(c))\n" } else if r.outcome == .verified, r.operation == .optimize {
                s += "Memory: no before/after comparison (\(obstacles(r.comparisonObstacles))).\n"
            }
            if r.foreignChanges > 0 {
                s += "Note: \(r.foreignChanges) stored service settings changed meanwhile. Loadvian writes none and leaves them as they are.\n"
            }
            if r.unrestoredServices > 0 { s += "Note: \(r.unrestoredServices) services from before are not loaded after the restart.\n" }
            if r.bootStateChanged { s += "The simulator is not running.\n" }
            return s
        }

        static func problem(_ p: OptimizationReport.Problem) -> String {
            switch p {
            case .commandInterrupted: "a command did not end as expected and may have changed something."
            case .sessionChanged: "the simulator was shut down or restarted by something else meanwhile. A command may have reached the new start."
            case .restartNotFinished: "the simulator was shut down and not started again. Start it first."
            case .stateUnreadable: "the simulator's state could not be read back."
            case .journalFailed: "Loadvian could not save its record of the result."
            case .endNotConfirmed: "the state was read and saved, but the Loadvian service did not confirm the end."
            }
        }

        static func phase(_ p: OptimizationPhase) -> String {
            switch p {
            case .checking: "Checking the simulator..."
            case .measuringBefore: "Measuring memory..."
            case .applying: "Changing the simulator (up to a few minutes)..."
            case .waitingForRestart: "Restart the simulator now. Waiting up to 10 minutes..."
            case .verifying: "Reading the services back..."
            case .measuringAfter: "Waiting for the simulator to settle, then measuring memory..."
            }
        }

        static func refusal(_ c: OptimizationRefusal.Code) -> String {
            switch c {
            case .providerNotInstalled: "SimSlim is not installed. Loadvian takes the reviewed service list from this optional tool and does not install it."
            case .providerIncompatible: "The installed SimSlim is not the exact build Loadvian verified (\(SimSlimProvider.testedRange), Homebrew). It was not run."
            case .providerFailed: "SimSlim did not answer as expected."
            case .deviceNotFound: "No simulator with this UDID."
            case .deviceNotAvailable: "The simulator is not available."
            case .deviceChanging: "The simulator is starting or stopping. Try again when it has finished."
            case .runtimeUnsupported: "Optimizing was not physically verified for this simulator's system build and device family (verified: \(OptimizationCompatibility.scope)). It can only be read."
            case .stateUnreadable: "The simulator's current state could not be read reliably."
            case .notRunning: "The simulator is not running. Only a running simulator can be optimized."
            case .restoreFirst: "This choice needs services that are stopped now. Restore the simulator first, then optimize it again."
            case .journalUnreadable: "Loadvian's record of the previous state cannot be read. Nothing is changed, and the record is kept."
            case .journalFailed: "Loadvian could not save its record of the previous state."
            case .noRecordedState: "Loadvian has stopped nothing in this simulator since its last start, so there is nothing to restore."
            case .journalMissing: "An operation was started, but its record is gone. The simulator stays reserved; deleting it in Xcode and running 'optimize recover' again ends this."
            case .journalIncompatible: "The current optimization was made with another SimSlim build. Restore the simulator first."
            case .memoryPressure: "The Mac is short of memory. Close something and try again."
            case .unknownCategory: "Unknown category (see 'optimize profiles')."
            case .alreadyInState: "The simulator is already in this state."
            case .recoveryNeeded: "An earlier operation was interrupted. Check it with 'optimize recover' first."
            case .planChanged: "The simulator changed since the preview. Review it again."
            case .serviceUnavailable: "The Loadvian service is not running. It protects the simulator during the change."
            case .serviceOutdated: "The running Loadvian service is an older version. Restart it."
            case .serviceRefused: "The Loadvian service refused the operation."
            case .untrustedSurface: "Only the Loadvian app and the 'loadvian optimize' command next to the service may do this."
            case .notReleased: "This version of Loadvian does not optimize simulators yet. Restoring and checking still work."
            case .inventoryNotReady: "The service has no current simulator list yet. Try again in a moment."
            case .activeLease: "The simulator is leased to a session."
            case .deviceInUse: "A build, test or other tool is using the simulator."
            case .activityUnknown: "It could not be established whether the simulator is in use."
            case .anotherOperation: "Another operation is in progress."
            case .operationStillRunning: "The earlier operation may still be running."
            }
        }
    }
}
