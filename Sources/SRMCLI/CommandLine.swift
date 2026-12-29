import Foundation
import SRMCore

/// Read-only developer harness. It never boots, creates, erases, deletes or shuts down simulators,
/// never builds, never starts a daemon, never signals other processes and never runs a command
/// derived from user input. Provider mutation commands are not exposed.
public enum SRMCommandLine {
    public enum Command: Equatable, Sendable {
        case help
        case version
        case status
        case devicesList
        case runtimesList
        case resourcesSnapshot
        case resourcesWatch
        case hostTop
        case devicesResources
        case providersList
        case providersSimSlimStatus
        case storageSummary
        case storageScan
        case storageDevices
        case storageRuntimes
        case storagePlan
        case storageAIScan
        case storageAIProviders
        case storageAIReview
        case storageAIPlan

        var name: String {
            switch self {
            case .help: "help"
            case .version: "version"
            case .status: "status"
            case .devicesList: "devices list"
            case .runtimesList: "runtimes list"
            case .resourcesSnapshot: "resources snapshot"
            case .resourcesWatch: "resources watch"
            case .hostTop: "host top"
            case .devicesResources: "devices resources"
            case .providersList: "providers list"
            case .providersSimSlimStatus: "providers simslim status"
            case .storageSummary: "storage summary"
            case .storageScan: "storage scan"
            case .storageDevices: "storage devices"
            case .storageRuntimes: "storage runtimes"
            case .storagePlan: "storage plan"
            case .storageAIScan: "storage ai scan"
            case .storageAIProviders: "storage ai providers"
            case .storageAIReview: "storage ai review"
            case .storageAIPlan: "storage ai plan"
            }
        }
    }

    /// Bounded numeric options. Defaults keep every command finite.
    public struct Options: Equatable, Sendable {
        /// Seconds between samples (`resources watch`) or between the two CPU scans (`host top`).
        public var interval: Double?
        public var count: Int?
        public var duration: Double?
        public var limit: Int?
        public var attribution = false
        public var catalog = false
        /// Phase 03 storage options. Categories are validated raw `StorageCategory` values.
        public var categories: [String] = []
        public var maxDuration: Double?
        public var maxEntries: Int?
        /// M8-B: AI provider families (`claude`, `cursor`, `codex`) for `storage ai`.
        public var providers: [String] = []
        /// M8-C: `storage ai scan --save` persists aggregate snapshots (test namespace only in this build).
        public var save = false
        public var testNamespace = false
        public var stateDir: String?
        /// M8-D: minimum modification age in completed days for `storage ai review|plan`.
        public var olderThan: Int?

        public init(interval: Double? = nil, count: Int? = nil, duration: Double? = nil, limit: Int? = nil,
                    attribution: Bool = false, catalog: Bool = false, categories: [String] = [],
                    maxDuration: Double? = nil, maxEntries: Int? = nil) {
            self.interval = interval
            self.count = count
            self.duration = duration
            self.limit = limit
            self.attribution = attribution
            self.catalog = catalog
            self.categories = categories
            self.maxDuration = maxDuration
            self.maxEntries = maxEntries
        }
    }

    public struct Invocation: Equatable, Sendable {
        public var command: Command
        public var json: Bool
        public var options = Options()
    }

    public static var helpText: String {
        let n = SRMIdentity.cliName
        return """
        \(n) \(SRMIdentity.version) — \(SRMIdentity.productName) command-line interface

        USAGE:
          \(n) <command> [--json]

        COMMANDS:
          status               Host, Xcode, simulator and memory-pressure summary
          discover <folder>... Projects with their dependency folders, large and old files (read-only; --duplicates compares contents)
          map [<folder>...]    Where the space of this Mac went (read-only; --goal 100GB adds a plan for that much free space, --last shows the stored look without a new one)
          artifacts <folder>...
                               Build output inside projects, git worktrees and marked build copies; --remove <path>,
                               --leftovers and --finish <id> delete one folder after a typed code; --deep also
                       counts node_modules of projects you use, unless they are in use now
          maintenance reset <udid> | remove-runtime <image-id>
                               What erasing a simulator or removing a runtime would mean; --execute does it after a
                               typed code
          recommendations      What slows this Mac down, uses its space and can be done now, with the evidence
                               ([--socket <path>]; uses saved scans, never starts one; changes nothing)
          devices list         Simulator devices (from `xcrun simctl list -j`)
          runtimes list        Simulator runtimes
          resources snapshot   Single-shot host resource snapshot (memory, swap, VM counters, CPU, volume)
          resources watch      Foreground sampling with derived rates (swap/page/CPU/disk); bounded
          host top             Memory/CPU by application group (Xcode, agents, browsers, simulators, ...)
          devices resources    Per-booted-simulator attribution (passive; never boots a device)
          providers list       Optional optimization providers and their availability
          providers simslim status
                               SimSlim detection, version compatibility, capabilities (read-only)
          storage summary      Lightweight developer-storage inventory (no recursive scan)
          storage scan         Bounded detailed scan; refused unless memory pressure is normal
          storage devices      Per-simulator storage view (all devices unmanaged)
          storage runtimes     Runtime images and their device dependencies (read-only)
          storage plan         Non-executable cleanup preview (to delete build output, see STORAGE CLEANUP)
          storage ai providers Installed AI tool variants, versions and compatibility (no scan)
          storage ai scan      Metadata-only inventory of Claude Code, Cursor and Codex storage; every
                               item is protected, no cleanup candidates; refused unless pressure is normal.
                               Includes modification-age buckets; --save also stores aggregate snapshots
          storage ai history   Saved aggregate snapshots and provider version changes ('history reset --confirm'
                               deletes Loadvian's own history only)
          storage ai growth    Growth between comparable complete snapshots (--window 7|30); never extrapolated
          storage ai age       Modification-age distribution of the newest saved snapshot (not last use)
          storage ai review    Read-only review: old, potentially inactive, runtime, leftover and workspace
                               findings with a disposition per scope (--older-than <days>, default 90)
          storage ai plan      Non-executable AI cleanup preview of verified candidates only; execution is
                               disabled and no command can apply it
          storage ai projects list|register|unregister
                               Local project registry (identity only; roots are never traversed or reported)
                               History and projects need --test-namespace --state-dir <dir> in this build and
                               open the store offline (its daemon must not run); production is never opened

        DAEMON COMMANDS (Phase 04; talk to a running `loadviand` over its Unix socket):
          daemon status        Daemon mode, namespace, epoch, store, connections, own memory
          pool list            Managed (synthetic, test namespace) devices and observed unmanaged simulators
          sessions list        Sessions (labels are descriptive, not authenticated)
          leases list          Leases, newest first (--state active|ended, --device <id>, --limit <n>)
          leases inspect <id>  One lease with its device, session and audit events
          leases acquire       Test namespace only (or --production when the user activated simulators): --project <p> (--pool <p> | --device <id>)
                               --session-file <path> [--ttl <s>] [--wait [--wait-seconds <s>]]
                               (creates a private 0600 credential file; the token is never printed)
          leases renew <id>    Test namespace only: --fence <token> --session-file <path> [--ttl <s>]
          leases release <id>  Test namespace only: --fence <token> --session-file <path>
          leases validate <id> --fence <token> --session-file <path>; exit 0 only while authorized
          --socket <path>      Daemon socket (default: per-user temporary directory)

        POLICY AND WORKLOAD COMMANDS (Phase 05, protocol v3):
          policy status        Policy health, admission signals, reservations, queue, limits (hypotheses)
          policy evaluate      Dry run: --category <c> --project <p> [--build-identity <id>]; reserves nothing
                               (categories: build, test, simulator_dependent, simulator_independent)
          workloads list       Workloads, newest first (--state <s>, --limit <n>)
          workloads inspect <id>
                               One workload with its latest decision and reasons
          workloads submit     Test namespace only: --category <c> --project <p> --session-file <path>
                               [--build-identity <id>] [--lease-id <id> --fence <token>]
                       [--wait-seconds <s> [--until-admitted]] (returns only when the work may start)
          workloads start|cancel <id> --session-file <path>
          workloads complete <id> --outcome succeeded|failed --session-file <path>
          queue status         Queued workloads in admission order with positions and reasons (read-only)
          workloads run        Test namespace only: submit, wait, start, run a harmless fixture command
                               (--fixture succeed|fail|sleep) in this process, then complete

        PRODUCTION COORDINATION (M4-B; disabled by default, see docs/production-activation.md):
          production status    Activation, managed devices, approvals and running/orphaned builds
          production activate --scopes simulators,workloads
          production deactivate
                               User decisions: interactive terminal + typed code (agents cannot approve)
          approvals list       Pending and decided approvals (--state <s>)
          approvals approve|deny <apr_id>
          managed enroll <UDID> --pool <name>
                               Put one existing simulator under Loadvian management (never adopted automatically)
          managed unenroll|resolve <UDID>
          managed boot|shutdown <UDID> [--lease-id <id> --fence <token> --session-file <path>]
                               One-time power operation of an enrolled simulator (unleased, or by its lease holder)
          managed authorize-project --project <.xcodeproj>|--workspace <.xcworkspace> --scheme <s>
                               --configuration <c> [--action build|test] [--hours <h, max 24>]
          build run            Controlled xcodebuild: --project|--workspace <path> --scheme <s>
                               [--configuration <c>] [--action build|test] [--destination generic|leased
                               --lease-id <id> --fence <token> --session-file <path>] [--wait-seconds <s>]
                               [--timeout-seconds <s>] (managed DerivedData, -jobs 2, argv only)

        SIMULATOR OPTIMIZATION (M9; needs a running service, see docs/simslim-integration.md):
          optimize profiles    Profiles and what each one turns off
          optimize eligibility Which simulators could be optimized and why others cannot (reads only)
          optimize status <UDID>
                               Current state, memory and the last before/after comparison (read-only)
          optimize preview <UDID> --profile balanced|maximum [--keep <id,...>]
                               What would stop working; changes nothing
          optimize apply <UDID> --profile balanced|maximum [--keep <id,...>]
          optimize restore <UDID>
                               Change one simulator after a typed confirmation (interactive terminal only).
                               Apply stops services until the next start of the simulator, which keeps running.
                               Restore waits until you restart the simulator yourself, then checks it
          optimize recover <UDID>
                               After an interruption: read the real state and release the simulator

        STORAGE CLEANUP (build output of one Xcode project, or the download cache of Composer or SwiftPM; one at a
        time, only after your approval):
          cleanup inventory    DerivedData folders, the build output in them, package caches (read-only)
          cleanup plan         What could be removed, what needs review, what is protected (read-only)
          cleanup goal <size>|recommended
                               Smart Optimize: what to clean for e.g. 10GB of space, and why the rest stays
                               (read-only plan)
          cleanup guide        Official commands for caches of other tools (Homebrew, npm, …); nothing is run
          cleanup preview <folder>|composer|swiftpm
                               Exact contents and consequences; changes nothing
          cleanup run <folder>|composer|swiftpm
                               Permanently delete one project's build output, or empty one package cache with
                               the tool's own command, after a typed confirmation
                               (interactive terminal only, needs the Loadvian service)
          cleanup history      Past operations with what was really deleted
          cleanup verify <id>  Compare an operation's record with the disk (read-only)
          cleanup recover | finish <id> | acknowledge <id>
                               After an interruption: settle, delete the rest, or release the hold

        AGENT INTEGRATION (M4-A):
          mcp                  Local MCP server on stdio for AI agents (Claude Code, Codex, Cursor);
                               read-only tools by default; see docs/mcp.md
          mcp --print-config claude-code|codex|cursor
                               Print an example client configuration (never edits client files)

        OPTIONS:
          --json               Print JSON on stdout (watch: one JSON document per line)
          --interval <s>       watch: seconds between samples (0.5-3600, default 5);
                               host top / devices resources: seconds between CPU scans (0.5-10, default 1)
          --count <n>          watch: number of samples (1-10000, default 10 unless --duration)
          --duration <s>       watch: stop after this many seconds (1-86400)
          --attribution        watch: include application groups (every 10 s, stretched under pressure)
          --limit <n>          host top: number of groups to show (1-100, default 15)
          --catalog            providers simslim status: also read the SimSlim category/feature catalog
          --category <c>       storage scan/plan: limit to a category (repeatable), e.g. derived-data-index
          --max-duration <s>   storage scan/plan/ai scan: scan time budget (1-600, default 60)
          --max-entries <n>    storage scan/plan/ai scan: entry budget (1000-5000000, default 500000)
          --provider <p>       storage ai: limit to claude, cursor or codex (repeatable)
          --save               storage ai scan: store aggregate snapshots (with --test-namespace --state-dir)
          --test-namespace --state-dir <dir>
                               storage ai history/growth/age/projects, scan --save: isolated test store
          --older-than <days>  storage ai review/plan: minimum modification age (1-3650; presets 30, 60, 90,
                               180, 365); exact, counted per file in the same bounded scan; not last use
          --window <7|30>      storage ai growth: baseline at least this many days older
          --name <n> --root <dir> [--provider <p>]   storage ai projects register
          --id <prj_...>       storage ai projects unregister
          --confirm            storage ai history reset: delete all saved measurements (cannot be undone)
          -h, --help           Show this help
          --version            Show version

        EXIT CODES:
          0 success, 1 partial data, 2 refused by the daemon, 64 usage, 65 invalid/empty/truncated data,
          69 Xcode/simctl/CoreSimulator unavailable, 70 internal error,
          75 timed out or refused under unsafe conditions (retry later), 130 cancelled

        NOTES:
          Commands are read-only, except the coordination commands (sessions, leases, workloads, approvals),
          which the service accepts only after you activate production or in an isolated test namespace,
          `optimize apply|restore`, which change one simulator after you type a confirmation code (only
          verified systems: `optimize status` names them), `maintenance --execute`, which erases one simulator or
          removes one unused runtime, `artifacts --remove|--finish`, which delete one folder of build output in a
          project, and `cleanup run|finish`, which permanently delete the
          build output of one Xcode project or empty the cache of Composer or SwiftPM after you type a
          confirmation code. The caches of npm, pip, uv and Yarn 1 are measured only.
          Storage commands never delete, move, trash or modify files; plans are previews only.
          No command terminates, suspends or signals other processes. `optimize apply` resumes or ends only the
          stop commands it created itself inside the approved simulator.
          `simctl list` may cause launchd to start CoreSimulatorService on demand; it never boots a device.

        """
    }

    public static func parse(_ arguments: [String]) -> Result<Invocation, DiagnosticError> {
        var json = false
        var words: [String] = []
        var options = Options()
        var i = 0
        func usage(_ message: String) -> Result<Invocation, DiagnosticError> {
            .failure(DiagnosticError(code: .usage, message: message))
        }
        func number(_ name: String, _ range: ClosedRange<Double>) -> Result<Double, DiagnosticError> {
            guard i + 1 < arguments.count else { return .failure(DiagnosticError(code: .usage, message: "\(name) needs a value")) }
            i += 1
            guard let v = Double(arguments[i]), v.isFinite, range.contains(v) else {
                return .failure(DiagnosticError(code: .usage,
                                                message: "\(name) must be a number in \(range.lowerBound)...\(range.upperBound)"))
            }
            return .success(v)
        }
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "--json": json = true
            case "-h", "--help": return .success(Invocation(command: .help, json: false))
            case "--version": words.append("--version")
            case "--attribution": options.attribution = true
            case "--catalog": options.catalog = true
            case "--interval":
                switch number(a, 0.5...3600) {
                case .success(let v): options.interval = v
                case .failure(let e): return .failure(e)
                }
            case "--count":
                switch number(a, 1...10_000) {
                case .success(let v) where v == v.rounded(): options.count = Int(v)
                case .success: return usage("--count must be a whole number")
                case .failure(let e): return .failure(e)
                }
            case "--duration":
                switch number(a, 1...86_400) {
                case .success(let v): options.duration = v
                case .failure(let e): return .failure(e)
                }
            case "--category":
                guard i + 1 < arguments.count else { return usage("--category needs a value") }
                i += 1
                let value = arguments[i]
                guard StorageCategoryNames.all.contains(value) else {
                    return usage("unknown category '\(DiagnosticSanitizer(maxCharacters: 60).sanitize(value))'; valid: "
                                 + StorageCategoryNames.all.sorted().joined(separator: ", "))
                }
                options.categories.append(value)
            case "--older-than":
                switch number(a, 1...3_650) { // AIAgeThreshold.range
                case .success(let v) where v == v.rounded(): options.olderThan = Int(v)
                case .success: return usage("--older-than must be a whole number of days")
                case .failure(let e): return .failure(e)
                }
            case "--save": options.save = true
            case "--test-namespace": options.testNamespace = true
            case "--state-dir":
                guard i + 1 < arguments.count else { return usage("--state-dir needs a value") }
                i += 1
                options.stateDir = arguments[i]
            case "--provider":
                guard i + 1 < arguments.count else { return usage("--provider needs a value") }
                i += 1
                let value = arguments[i]
                guard ["claude", "cursor", "codex"].contains(value) else {
                    return usage("unknown provider '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(value))'; valid: claude, codex, cursor")
                }
                options.providers.append(value)
            case "--max-duration":
                switch number(a, 1...600) {
                case .success(let v): options.maxDuration = v
                case .failure(let e): return .failure(e)
                }
            case "--max-entries":
                switch number(a, 1_000...5_000_000) {
                case .success(let v) where v == v.rounded(): options.maxEntries = Int(v)
                case .success: return usage("--max-entries must be a whole number")
                case .failure(let e): return .failure(e)
                }
            case "--limit":
                switch number(a, 1...100) {
                case .success(let v) where v == v.rounded(): options.limit = Int(v)
                case .success: return usage("--limit must be a whole number")
                case .failure(let e): return .failure(e)
                }
            default:
                if a.hasPrefix("-") {
                    return usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'")
                }
                words.append(a)
            }
            i += 1
        }
        let command: Command
        switch words {
        case []: command = .help
        case ["--version"], ["version"]: command = .version
        case ["help"]: command = .help
        case ["status"]: command = .status
        case ["devices", "list"]: command = .devicesList
        case ["runtimes", "list"]: command = .runtimesList
        case ["resources", "snapshot"]: command = .resourcesSnapshot
        case ["resources", "watch"]: command = .resourcesWatch
        case ["host", "top"]: command = .hostTop
        case ["devices", "resources"]: command = .devicesResources
        case ["providers", "list"]: command = .providersList
        case ["providers", "simslim", "status"]: command = .providersSimSlimStatus
        case ["storage", "summary"]: command = .storageSummary
        case ["storage", "scan"]: command = .storageScan
        case ["storage", "devices"]: command = .storageDevices
        case ["storage", "runtimes"]: command = .storageRuntimes
        case ["storage", "plan"]: command = .storagePlan
        case ["storage", "ai", "scan"]: command = .storageAIScan
        case ["storage", "ai", "providers"]: command = .storageAIProviders
        case ["storage", "ai", "review"]: command = .storageAIReview
        case ["storage", "ai", "plan"]: command = .storageAIPlan
        default:
            let shown = DiagnosticSanitizer(maxCharacters: 80).sanitize(words.joined(separator: " "))
            return usage("unknown command '\(shown)'")
        }
        // Options are only accepted where they mean something.
        let allowed: Set<String>
        switch command {
        case .resourcesWatch: allowed = ["interval", "count", "duration", "attribution"]
        case .hostTop: allowed = ["interval", "limit"]
        case .devicesResources: allowed = ["interval"]
        case .providersSimSlimStatus: allowed = ["catalog"]
        case .storageScan, .storagePlan: allowed = ["category", "max-duration", "max-entries"]
        case .storageAIScan: allowed = ["provider", "max-duration", "max-entries", "save", "test-namespace", "state-dir"]
        case .storageAIProviders: allowed = ["provider"]
        case .storageAIReview, .storageAIPlan:
            allowed = ["provider", "older-than", "max-duration", "max-entries", "test-namespace", "state-dir"]
        default: allowed = []
        }
        var given: [String] = []
        if options.interval != nil { given.append("interval") }
        if options.count != nil { given.append("count") }
        if options.duration != nil { given.append("duration") }
        if options.limit != nil { given.append("limit") }
        if options.attribution { given.append("attribution") }
        if options.catalog { given.append("catalog") }
        if !options.categories.isEmpty { given.append("category") }
        if options.maxDuration != nil { given.append("max-duration") }
        if options.maxEntries != nil { given.append("max-entries") }
        if !options.providers.isEmpty { given.append("provider") }
        if options.save { given.append("save") }
        if options.testNamespace { given.append("test-namespace") }
        if options.stateDir != nil { given.append("state-dir") }
        if options.olderThan != nil { given.append("older-than") }
        if let bad = given.first(where: { !allowed.contains($0) }) {
            return usage("--\(bad) is not valid for '\(command.name)'")
        }
        if command != .resourcesWatch, let interval = options.interval, interval > 10 {
            return usage("--interval must be at most 10 for '\(command.name)'")
        }
        return .success(Invocation(command: command, json: json, options: options))
    }

    public static func run(_ arguments: [String], dependencies: CLIDependencies) async -> CLIOutput {
        if let first = arguments.first(where: { !$0.hasPrefix("-") }), Phase04CLI.groups.contains(first),
           !arguments.contains("-h"), !arguments.contains("--help") {
            return Phase04CLI.run(arguments, dependencies)
        }
        if let first = arguments.first(where: { !$0.hasPrefix("-") }), Phase05CLI.groups.contains(first),
           !arguments.contains("-h"), !arguments.contains("--help") {
            return await Phase05CLI.run(arguments, dependencies)
        }
        if let first = arguments.first(where: { !$0.hasPrefix("-") }), ProductionCLI.groups.contains(first),
           !arguments.contains("-h"), !arguments.contains("--help") {
            return await ProductionCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == OptimizationCLI.group, !arguments.contains("-h"),
           !arguments.contains("--help") {
            return await OptimizationCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == CleanupCLI.group, !arguments.contains("-h"),
           !arguments.contains("--help") {
            return await CleanupCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == RecommendationsCLI.group, !arguments.contains("-h"),
           !arguments.contains("--help") {
            return await RecommendationsCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == DiscoveryCLI.group, !arguments.contains("-h"), !arguments.contains("--help") {
            return await DiscoveryCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == MapCLI.group, !arguments.contains("-h"), !arguments.contains("--help") {
            return await MapCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == ArtifactCLI.group, !arguments.contains("-h"), !arguments.contains("--help") {
            return await ArtifactCLI.run(arguments, dependencies)
        }
        if arguments.first(where: { !$0.hasPrefix("-") }) == MaintenanceCLI.group, !arguments.contains("-h"), !arguments.contains("--help") {
            return await MaintenanceCLI.run(arguments, dependencies)
        }
        if AIHistoryCLI.handles(arguments), !arguments.contains("-h"), !arguments.contains("--help") {
            return AIHistoryCLI.run(arguments, dependencies)
        }
        let invocation: Invocation
        switch parse(arguments) {
        case .success(let i): invocation = i
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        switch invocation.command {
        case .help:
            return CLIOutput(exitCode: .success, stdout: helpText)
        case .version:
            if invocation.json {
                struct V: Encodable { let version: String }
                let env = Envelope(command: "version", generatedAt: dependencies.clock.now().wallClock, ok: true,
                                   data: V(version: SRMIdentity.version), errors: [])
                return CLIOutput(exitCode: .success, stdout: Render.json(env))
            }
            return CLIOutput(exitCode: .success, stdout: "\(SRMIdentity.cliName) \(SRMIdentity.version)\n")
        case .status:
            return await status(invocation, dependencies)
        case .devicesList:
            return await devices(invocation, dependencies)
        case .runtimesList:
            return await runtimes(invocation, dependencies)
        case .resourcesSnapshot:
            return snapshot(invocation, dependencies)
        case .resourcesWatch:
            return await watch(invocation, dependencies)
        case .hostTop:
            return await hostTop(invocation, dependencies)
        case .devicesResources:
            return await devicesResources(invocation, dependencies)
        case .providersList:
            return await providersList(invocation, dependencies)
        case .providersSimSlimStatus:
            return await simslimStatus(invocation, dependencies)
        case .storageSummary:
            return await storageSummary(invocation, dependencies)
        case .storageScan:
            return await storageScan(invocation, dependencies)
        case .storageDevices:
            return await storageDevices(invocation, dependencies)
        case .storageRuntimes:
            return await storageRuntimes(invocation, dependencies)
        case .storagePlan:
            return await storagePlan(invocation, dependencies)
        case .storageAIScan:
            return await storageAIScan(invocation, dependencies)
        case .storageAIProviders:
            return storageAIProviders(invocation, dependencies)
        case .storageAIReview:
            return await storageAIReview(invocation, dependencies, plan: false)
        case .storageAIPlan:
            return await storageAIReview(invocation, dependencies, plan: true)
        }
    }

    // MARK: - Commands

    struct SimulatorSummary: Encodable {
        let runtimeCount: Int
        let deviceTypeCount: Int
        let deviceCount: Int
        let devicesByState: [String: Int]
        let isPartial: Bool
        let issueCount: Int
    }

    struct StatusData: Encodable {
        let host: HostEnvironment
        let xcode: XcodeEnvironment
        let simulators: SimulatorSummary?
        let memoryPressure: MemoryPressureReading
        let swap: Measured<SwapUsage>
    }

    static func status(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let host = deps.host()
        let xcode = await deps.xcode()
        let snap = deps.snapshot()
        var errors: [DiagnosticError] = xcode.issues
        var summary: SimulatorSummary?
        do throws(DiagnosticError) {
            let inventory = try await deps.inventory()
            var byState: [String: Int] = [:]
            for d in inventory.devices { byState[d.state.rawValue, default: 0] += 1 }
            summary = SimulatorSummary(runtimeCount: inventory.runtimes.count, deviceTypeCount: inventory.deviceTypes.count,
                                       deviceCount: inventory.devices.count, devicesByState: byState,
                                       isPartial: inventory.isPartial, issueCount: inventory.issues.count)
            if inventory.isPartial {
                errors.append(DiagnosticError(code: .partialData, message: "simulator inventory is partial"))
            }
        } catch {
            errors.append(error)
        }
        if !snap.memory.pressure.state.isKnown {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "memory pressure is unknown"))
        }
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        let data = StatusData(host: host, xcode: xcode, simulators: summary,
                              memoryPressure: snap.memory.pressure, swap: snap.memory.swap)
        if inv.json {
            let env = Envelope(command: "status", generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty,
                               data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        var out = ""
        out += "Host:       \(host.modelIdentifier.value ?? "unknown") \(host.architecture.value ?? "unknown"), "
        out += "macOS \(host.osProductVersion.value ?? "unknown") (\(host.osBuildVersion.value ?? "unknown")), "
        out += "\(Render.bytes(host.physicalMemoryBytes.value)) RAM\n"
        out += "Xcode:      \(xcode.status.rawValue)"
        if let v = xcode.xcodeVersion { out += " \(v)" }
        if let b = xcode.buildVersion { out += " (\(b))" }
        out += "\n"
        if let s = summary {
            let states = s.devicesByState.keys.sorted().map { "\($0)=\(s.devicesByState[$0] ?? 0)" }.joined(separator: ", ")
            out += "Simulators: \(s.deviceCount) devices [\(states)], \(s.runtimeCount) runtimes"
            out += s.isPartial ? " (partial)\n" : "\n"
        } else {
            out += "Simulators: unavailable\n"
        }
        out += "Pressure:   \(snap.memory.pressure.state.label)\n"
        if let sw = snap.memory.swap.value {
            out += "Swap:       \(Render.bytes(sw.usedBytes)) used of \(Render.bytes(sw.totalBytes)) (informational)\n"
        } else {
            out += "Swap:       unknown\n"
        }
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    struct DevicesData: Encodable {
        let devices: [SimulatorDevice]
        let issues: [InventoryIssue]
        let isPartial: Bool
        let collectedAt: MeasurementTimestamp
    }

    static func devices(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let inventory: SimulatorInventory
        do throws(DiagnosticError) {
            inventory = try await deps.inventory()
        } catch {
            return failure("devices list", error, inv, deps)
        }
        let errors = inventory.isPartial ? [DiagnosticError(code: .partialData, message: "simulator inventory is partial")] : []
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let data = DevicesData(devices: inventory.devices, issues: inventory.issues,
                                   isPartial: inventory.isPartial, collectedAt: inventory.collectedAt)
            let env = Envelope(command: "devices list", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let runtimeNames = Dictionary(inventory.runtimes.map { ($0.identifier, $0.name ?? $0.identifier) },
                                      uniquingKeysWith: { a, _ in a })
        let rows = inventory.devices.map { d in
            [d.udid, d.state.rawValue, d.availability.statusString, runtimeNames[d.runtimeIdentifier] ?? d.runtimeIdentifier, d.name]
        }
        var out = Render.table(["UDID", "STATE", "AVAILABILITY", "RUNTIME", "NAME"], rows)
        out += "\(inventory.devices.count) devices"
        if !inventory.issues.isEmpty { out += ", \(inventory.issues.count) issues" }
        out += "\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    struct RuntimesData: Encodable {
        let runtimes: [SimulatorRuntime]
        let issues: [InventoryIssue]
        let isPartial: Bool
        let collectedAt: MeasurementTimestamp
    }

    static func runtimes(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let inventory: SimulatorInventory
        do throws(DiagnosticError) {
            inventory = try await deps.inventory()
        } catch {
            return failure("runtimes list", error, inv, deps)
        }
        let errors = inventory.isPartial ? [DiagnosticError(code: .partialData, message: "simulator inventory is partial")] : []
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let data = RuntimesData(runtimes: inventory.runtimes, issues: inventory.issues,
                                    isPartial: inventory.isPartial, collectedAt: inventory.collectedAt)
            let env = Envelope(command: "runtimes list", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: data, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let counts = Dictionary(grouping: inventory.devices, by: \.runtimeIdentifier).mapValues(\.count)
        let rows = inventory.runtimes.map { r in
            [r.name ?? "unknown", r.version ?? "unknown", r.buildVersion ?? "unknown",
             r.availability.statusString, String(counts[r.identifier] ?? 0), r.identifier]
        }
        var out = Render.table(["NAME", "VERSION", "BUILD", "AVAILABILITY", "DEVICES", "IDENTIFIER"], rows)
        out += "\(inventory.runtimes.count) runtimes\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    static func snapshot(_ inv: Invocation, _ deps: CLIDependencies) -> CLIOutput {
        let snap = deps.snapshot()
        var errors: [DiagnosticError] = []
        if !snap.memory.pressure.state.isKnown {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "memory pressure is unknown"))
        }
        if snap.memory.swap.validity != .valid {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "swap usage is unavailable"))
        }
        if snap.memory.vmCounters.validity != .valid {
            errors.append(DiagnosticError(code: .measurementUnavailable, message: "VM counters are unavailable"))
        }
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if inv.json {
            let env = Envelope(command: "resources snapshot", generatedAt: deps.clock.now().wallClock,
                               ok: errors.isEmpty, data: snap, errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        let m = snap.memory
        var out = ""
        out += "Physical memory:      \(Render.bytes(m.physicalBytes.value))\n"
        out += "Memory pressure:      \(m.pressure.state.label) (raw level \(m.pressure.level.value.map(String.init) ?? "unknown"))\n"
        if let s = m.swap.value {
            out += "Swap (informational): \(Render.bytes(s.usedBytes)) used of \(Render.bytes(s.totalBytes))\n"
        } else {
            out += "Swap (informational): unknown\n"
        }
        out += "Compressor occupied:  \(Render.bytes(m.compressorOccupiedBytes.value)) (derived)\n"
        out += "Wired:                \(Render.bytes(m.wiredBytes.value)) (derived)\n"
        if let c = m.vmCounters.value {
            out += "Cumulative swapouts:  \(c.cumulativeSwapouts) pages since boot (use 'resources watch' for rates)\n"
        }
        if let l = snap.loadAverages?.value {
            out += String(format: "Load average:         %.2f %.2f %.2f\n", l.oneMinute, l.fiveMinutes, l.fifteenMinutes)
        }
        let cpu = snap.cpu
        out += "CPU cores:            \(cpu.logicalCores.value.map(String.init) ?? "unknown") logical "
        out += "(\(cpu.performanceCores.value.map(String.init) ?? "?")P + \(cpu.efficiencyCores.value.map(String.init) ?? "?")E)\n"
        out += "Volume (\(snap.volume.pathLabel)):          \(Render.bytes(snap.volume.availableBytes.value)) available of "
        out += "\(Render.bytes(snap.volume.totalBytes.value))\n"
        return CLIOutput(exitCode: exit, stdout: out, stderr: errors.map(Render.errorLine).joined())
    }

    static func failure(_ command: String, _ error: DiagnosticError, _ inv: Invocation, _ deps: CLIDependencies) -> CLIOutput {
        let exit = ExitCode.forDiagnostic(error.code)
        if inv.json {
            let env = Envelope<String>(command: command, generatedAt: deps.clock.now().wallClock, ok: false,
                                       data: nil, errors: [error])
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: Render.errorLine(error))
        }
        return CLIOutput(exitCode: exit, stderr: Render.errorLine(error))
    }
}
