import Foundation
import IPCKit
import SRMCore
import StorageKit

/// M21: `loadvian maintenance`. It always shows what a reset or a runtime removal would mean. Running one needs `--execute`, an
/// open release gate and a typed confirmation on an interactive terminal.
enum MaintenanceCLI {
    static let group = "maintenance"

    struct PlanData: Codable {
        var plan: MaintenancePlan
        var ready: Bool
        /// Whether this version may run it at all.
        var released: Bool
        var result: String?
        var freedBytes: Int64?
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies, system injected: (any MaintenanceSystem)? = nil, coordination injectedCoordination: (any MaintenanceCoordination)? = nil,
                    gate injectedGate: MaintenanceGate? = nil, journal injectedJournal: MaintenanceJournal? = nil, standstill: () -> Result<ProductionStandstill, ProductionStandstill.Problem> = { ProductionStandstill.acquire() }, approvals: SingleUseApprovals = SingleUseApprovals(), confirm: (String) -> Bool = { ProductionCLI.confirm($0, approve: true) }) async -> CLIOutput {
        var execute = false
        var trial: MaintenanceGate.RuntimeTrial?
        var words: [String] = []
        var p = Phase04CLI.Parsed()
        var rest = arguments[...]
        while let a = rest.popFirst() {
            switch a {
            case "--execute": execute = true
            case "--json": p.json = true
            case "--socket":
                guard let v = rest.popFirst(), v.hasPrefix("/") else { return usage("--socket must be an absolute path") }
                p.socket = v
            case "--trial-runtime":
                guard CleanupFeatureGate.developmentBuild else { return usage("--trial-runtime is for development builds only") }
                guard let v = rest.popFirst().flatMap(MaintenanceGate.RuntimeTrial.init) else { return usage("--trial-runtime needs <image-id>:<build> of a disposable runtime, never one that Loadvian needs") }
                trial = v
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(a)'") }
                words.append(a)
            }
        }
        p.words = words
        guard words.count == 3, words[0] == group, let id = UUID(uuidString: words[2])?.uuidString else { return usage("use: loadvian maintenance reset <udid> | shut-down <udid> | remove-runtime <image-id>") }
        let operation: MaintenanceOperation
        switch words[1] {
        case "reset": operation = .reset(udid: id)
        case "shut-down": operation = .shutDown(udid: id)
        case "remove-runtime": operation = .removeRuntime(imageID: words[2])
        default: return usage("unknown operation '\(words[1])'")
        }
        guard let storage = deps.storage else { return usage("storage observation unavailable") }
        let live = DaemonCleanupCoordination(socketPath: p.socket ?? deps.socketPath(), surface: .cli, appInstanceID: "cli-" + UUID().uuidString.lowercased())
        // A trial belongs to one image, a service of its own, and no other Loadvian beside it that could lend a simulator meanwhile.
        var alone: ProductionStandstill?
        defer { withExtendedLifetime(alone) {} }
        if let trial {
            guard operation == .removeRuntime(imageID: words[2]), trial.imageID == id, let socket = p.socket, socket != SRMPaths.defaultSocketPath() else {
                return usage("--trial-runtime names the image of 'remove-runtime' and needs --socket of an isolated service")
            }
            switch standstill() {
            case .success(let s): alone = s
            case .failure(let e): return Phase04CLI.failure(p, "maintenance remove-runtime", deps, DiagnosticError(code: .unrecognized(e.rawValue), message: "A trial runs only while the installed Loadvian service does not run."), .refused)
            }
        }
        let gate: MaintenanceGate
        if let injectedGate { gate = injectedGate } else { gate = .current(service: await live.service(), trialRuntime: trial) }
        // A mocked Mac never writes among the user's records.
        let journal: MaintenanceJournal
        if let injectedJournal { journal = injectedJournal } else if injected != nil { journal = MaintenanceJournal(folder: URL(fileURLWithPath: "/dev/null/none")) } else {
            journal = records(of: await live.service(), socket: p.socket ?? deps.socketPath(), storage)
        }
        let service = SimulatorMaintenance(system: injected ?? LiveMaintenanceSystem(runner: deps.commandRunner, storage: storage), coordination: injectedCoordination ?? live, gate: gate, journal: journal)
        let name = "maintenance " + words[1]
        let plan = await service.plan(operation)
        let released = gate.permits(plan)
        guard execute else {
            return Phase04CLI.success(p, name, deps, PlanData(plan: plan, ready: plan.isReady, released: released), text)
        }
        func refuse(_ code: String, _ message: String) -> CLIOutput { Phase04CLI.failure(p, name, deps, DiagnosticError(code: .unrecognized(code), message: message), .refused) }
        guard released else { return refuse("not_released", "This version of Loadvian does not do that. Use Xcode: Window > Devices and Simulators, or Settings > Components.") }
        guard plan.isReady else { return refuse("not_ready", reasons(plan).joined(separator: " ")) }
        // Granted before the question: the 120 s run while the plan is on the screen, and nothing counts before the code is typed.
        guard let approval = approvals.grant(plan) else { return refuse("not_ready", "The plan is not ready.") }
        guard confirm(summary(plan)) else { return ProductionCLI.notConfirmed(p, name, deps) }
        switch await service.run(plan, approval: approval, in: approvals) {
        case .done(let before, let after):
            let freed = before.flatMap { b in after.map { Int64(clamping: $0) - Int64(clamping: b) } }
            return Phase04CLI.success(p, name, deps, PlanData(plan: plan, ready: true, released: true, result: "done", freedBytes: freed)) { d in
                if case .shutDown = d.plan.operation { return "The simulator is shut down. It used \(d.plan.memoryBytes.map(size) ?? "an unknown amount") of memory before.\n" }
                return "Done and checked.\n" + (d.freedBytes.map { "Free space of the disk changed by \($0 < 0 ? "-" : "+")\(size(UInt64($0.magnitude))). Other programs change it as well.\n" } ?? "The free space could not be compared.\n")
            }
        case .refused("approval_invalid"): return refuse("approval_invalid", "The approval is older than \(Int(SingleUseApprovals.seconds)) seconds. Nothing was started. Run the command again.")
        case .refused(let c): return refuse(c, "Nothing was started.")
        case .notChanged(let c): return refuse(c, "The command failed. Xcode still lists the same.")
        case .uncertain("journal_failed"): return refuse("uncertain", "The command has ended, but its result could not be saved. Loadvian keeps the simulator reserved until this is settled: loadvian cleanup recover.")
        case .uncertain(let c): return refuse("uncertain", "The result is not known (\(c)). Loadvian keeps the simulator reserved until this is settled: loadvian cleanup recover.")
        }
    }

    /// An isolated service has its records beside it, like a marked test home; the user's own hold only what the installed service did.
    static func records(of service: CleanupServiceState?, socket: String, _ storage: StorageEnvironment) -> MaintenanceJournal {
        if service?.namespace == .test { return MaintenanceJournal(home: (socket as NSString).deletingLastPathComponent) }
        return MaintenanceJournal(home: storage.resolver.homeDirectory)
    }

    static func usage(_ m: String) -> CLIOutput { CLIOutput(exitCode: .usage, stderr: "loadvian: \(m)\n") }
    static func size(_ b: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: b), countStyle: .file) }

    static func summary(_ p: MaintenancePlan) -> String {
        switch p.operation {
        case .reset(let udid):
            "erase the simulator \(p.device?.name ?? "?") (\(udid), \(p.device?.runtime ?? "?")). Every app in it, its data, accounts, settings and test data are deleted for good."
        case .shutDown(let udid):
            "shut down the running simulator \(p.device?.name ?? "?") (\(udid)). Its apps, data and settings stay; what an open app has not saved is lost.\(p.openApps.map { $0 > 0 ? " Open apps: \($0)." : "" } ?? "")"
        case .removeRuntime(let id):
            "remove the simulator runtime \(p.runtime?.runtimeIdentifier ?? "?") build \(p.runtime?.build ?? "?") (image \(id)). It must be downloaded again to be used."
        }
    }

    static func reasons(_ p: MaintenancePlan) -> [String] {
        p.blockers.map { b in
            switch b {
            case .stateIncomplete: "The simulators or runtimes could not be read completely."
            case .notFound: "There is no such simulator or runtime image."
            case .notShutDown: "The simulator is not shut down."
            case .notRunning: "The simulator does not run, or its start could not be read."
            case .simulatorBusy: "The simulator is working, or its load could not be measured."
            case .unavailable: "The runtime of this simulator is missing."
            case .managed: "Loadvian lends this simulator to agents. Take it out of the pool first."
            case .leased: "An agent is using this simulator."
            case .buildRunning: "A build, a test or Xcode is running."
            case .activityUnknown: "Running builds could not be checked."
            case .serviceUnavailable: "The Loadvian service did not answer."
            case .runtimeInUse: "The runtime is needed."
            case .dryRunMismatch: "Apple's trial run did not name exactly this image."
            }
        } + p.runtimeBlockers.map { "Runtime: \($0.rawValue)." }
    }

    static func text(_ d: PlanData) -> String {
        var out = "Would \(summary(d.plan))\n"
        if let b = d.plan.reportedBytes { out += "Xcode reports \(size(b)). That is not the gain: the disk can gain much less, or more. The free space is measured after the operation.\n" }
        if let b = d.plan.memoryBytes { out += "It uses \(size(b)) of memory and \(String(format: "%.1f", d.plan.cpuPercent ?? 0)) % of one processor. macOS gets most of it back when it is shut down; other programs change the amount as well.\n" }
        out += d.ready ? "Nothing speaks against it.\n" : reasons(d.plan).map { "- " + $0 + "\n" }.joined()
        if !d.released { out += "This version only shows the plan. Use Xcode to do it.\n" }
        return out
    }
}
