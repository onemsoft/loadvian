import Foundation
import IPCKit
import LeaseKit
import SRMCore
import SimulatorKit
import StorageKit

extension CleanupTestHome {
    /// Reads from the test home only. It has no simulators, so the host's are not asked.
    public func scope(_ storage: StorageEnvironment, _ deps: CLIDependencies) -> (StorageEnvironment, CLIDependencies) {
        var storage = storage
        var deps = deps
        storage.resolver = StorageRootResolver(homeDirectory: path)
        storage.runtimeImages = { .success([]) }
        let clock = deps.clock
        deps.inventory = { () async throws(DiagnosticError) -> SimulatorInventory in
            SimulatorInventory(runtimes: [], deviceTypes: [], devices: [], issues: [], isPartial: false, source: "test home", collectedAt: clock.now())
        }
        return (storage, deps)
    }

    /// Socket of the isolated service that belongs to this test home.
    public var socketPath: String { path + "/run/" + SRMPaths.socketFileName }
}

/// `loadvian cleanup …` (M10). `inventory`, `plan`, `preview`, `history` and `verify` only read. `run` and `finish` delete one
/// thing after a typed confirmation on an interactive terminal, `recover` settles interrupted operations and `prune` removes
/// records nobody needs any more. These need a development build and a marked test home while the release gate is closed (D-290).
enum CleanupCLI {
    static let group = "cleanup"

    struct Parsed: Equatable {
        var words: [String] = []
        var json = false
        var socket: String?
        var testHome: String?
        var all = false
    }

    enum Verb: String { case inventory, plan, preview, run, history, verify, recover, acknowledge, finish, prune }

    /// Everything a command touches. Injected by tests.
    struct Context {
        var system: any CleanupSystem
        var coordination: any CleanupCoordination
        var service: @Sendable () async -> CleanupServiceState?
        var journal: any CleanupJournal
        var storage: StorageEnvironment
        var deps: CLIDependencies
        var testHome: CleanupTestHome?
        /// The release gate. The live adapter follows the constant whatever stands here.
        var released = CleanupReleaseGate.defaultNamespaceExecution
    }

    static func usage(_ m: String) -> DiagnosticError { DiagnosticError(code: .usage, message: m) }

    static func parse(_ arguments: [String]) -> Result<Parsed, DiagnosticError> {
        var p = Parsed()
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "--json": p.json = true
            case "--all": p.all = true
            case "--socket", "--test-home":
                guard i + 1 < arguments.count, arguments[i + 1].hasPrefix("/") else { return .failure(usage("\(a) needs an absolute path")) }
                i += 1
                if a == "--socket" { p.socket = arguments[i] } else { p.testHome = arguments[i] }
            default:
                if a.hasPrefix("-") { return .failure(usage("unknown option '\(DiagnosticSanitizer().sanitize(a))'")) }
                p.words.append(a)
            }
            i += 1
        }
        return .success(p)
    }

    static func live(_ p: Parsed, _ deps: CLIDependencies) -> Result<Context, DiagnosticError> {
        guard var storage = deps.storage else {
            return .failure(DiagnosticError(code: .measurementUnavailable, message: "storage observation unavailable"))
        }
        var deps = deps
        var home: CleanupTestHome?
        if let path = p.testHome {
            do throws(CleanupTestHome.Problem) { home = try CleanupTestHome(path) } catch {
                return .failure(DiagnosticError(code: .unrecognized(error.rawValue), message: Text.testHome(error)))
            }
        }
        if let home {
            (storage, deps) = home.scope(storage, deps)
        }
        let xcode = deps.xcode
        let coordination = DaemonCleanupCoordination(socketPath: p.socket ?? deps.socketPath(), surface: .cli,
                                                     appInstanceID: "cli-" + UUID().uuidString.lowercased())
        return .success(Context(
            system: LiveCleanupSystem(runner: deps.commandRunner, testHome: home, toolchain: {
                let x = await xcode()
                guard let v = x.xcodeVersion, let b = x.buildVersion else { return nil }
                return BuildToolchain(version: v, build: b)
            }),
            coordination: coordination, service: { await coordination.service() },
            journal: FileCleanupJournal(homeDirectory: storage.resolver.homeDirectory), storage: storage, deps: deps, testHome: home))
    }

    static func run(_ arguments: [String], _ deps: CLIDependencies, context injected: Context? = nil,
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
        func refuse(_ code: String, _ m: String, _ context: [String: String] = [:], _ exit: ExitCode = .refused) -> CLIOutput {
            Phase04CLI.failure(p4, name, deps, DiagnosticError(code: .unrecognized(code), message: m, context: context), exit)
        }
        guard p.words.count >= 2, let verb = Verb(rawValue: p.words[1]) else {
            return bad("use: cleanup inventory | plan | preview|run <folder> | history | verify|finish|acknowledge <id> | recover | prune [--all]")
        }
        let takesArgument = [.preview, .run, .verify, .acknowledge, .finish].contains(verb)
        guard p.words.count == (takesArgument ? 3 : 2) else {
            return bad(takesArgument ? "'cleanup \(verb.rawValue)' needs exactly one \(verb == .preview || verb == .run ? "DerivedData folder name" : "operation id")"
                       : "'cleanup \(verb.rawValue)' takes no argument")
        }
        guard !p.all || verb == .prune else { return bad("--all belongs to 'cleanup prune'") }
        let argument = p.words.last!
        let c: Context
        if let injected { c = injected } else {
            switch live(p, deps) {
            case .success(let v): c = v
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, .refused)
            }
        }
        if [.run, .recover, .acknowledge, .finish, .prune].contains(verb),
           !CleanupFeatureGate.mayExecute(testHome: c.testHome, released: c.released) {
            return c.testHome != nil ? refuse("feature_disabled", "Test folders are for development builds only.")
                : refuse("production_execution_locked", "Cleanup is not released for your own files yet. This version only plans.")
        }
        let conditions: @Sendable () async -> CleanupRunConditions = {
            CleanupRunConditions(gateEnabled: CleanupFeatureGate.mayExecute(testHome: c.testHome, released: c.released), demo: false, pinned: [],
                                 serviceMatches: CleanupFeatureGate.matches(await c.service(), testHome: c.testHome))
        }
        func execute(_ candidate: CleanupCandidate, planID: String, text: (CleanupIdentity) -> String) async -> CLIOutput {
            let reviewed: CleanupIdentity
            switch await c.system.observe(candidate.target, journal: c.journal) {
            case .success(let id): reviewed = id
            case .failure(let e): return refuse(e.rawValue, Text.problem(e))
            }
            guard confirm(text(reviewed)) else { return ProductionCLI.notConfirmed(p4, name, deps) }
            guard case .success(let now) = await c.system.observe(candidate.target, journal: c.journal) else {
                return refuse(CleanupApprovalError.changedSinceReview.rawValue, "The folder changed since the preview. Review it again.")
            }
            let book = CleanupApprovalBook(clock: deps.clock)
            let approval: CleanupApproval
            do throws(CleanupApprovalError) {
                approval = try book.grant(candidate, planID: planID, reviewed: reviewed, identity: now, surface: .terminalConfirmation)
            } catch {
                return refuse(error.rawValue, error == .changedSinceReview ? "The folder changed since the preview. Review it again."
                              : "The approval was not accepted.")
            }
            let executor = CleanupExecutor(system: c.system, coordination: c.coordination, approvals: book, journal: c.journal)
            var report = await executor.run([CleanupWorkItem(candidate: candidate, approval: approval)], planID: planID, conditions: conditions)
            // The service did not confirm the end: ask again before giving up; `recover` settles what is left.
            for _ in 0..<3 where !report.pendingFinishes.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
                let f = report.pendingFinishes[0]
                if case .unreachable = await c.coordination.finish(f.reservationID, outcome: f.outcome, reason: f.reason) { continue }
                report.pendingFinishes = []
            }
            let data = RunData(result: report.results[0], endConfirmed: report.pendingFinishes.isEmpty)
            var out = Phase04CLI.success(p4, name, deps, data, Text.run)
            out.exitCode = switch data.result.outcome {
            case .deleted, .movedToTrash: data.endConfirmed && data.result.recordSaved != false ? .success : .partial
            case .partiallyDeleted, .uncertain, .preserved: .partial
            case .refused, .failed: .refused
            case .cancelled: .cancelled
            }
            return out
        }

        switch verb {
        case .inventory, .plan, .preview, .run:
            let collection = await SRMCommandLine.collectStorage(c.storage, c.deps, detailed: true, categories: DerivedDataLayout.categories,
                                                                 budget: .standard, interactive: false)
            if let refusal = collection.refusal { return Phase04CLI.failure(p4, name, deps, refusal, .tempFailure) }
            let facts = await c.coordination.facts(udid: nil)
            let review = CleanupReviewBuilder.review(collection.inventory, context: CleanupReviewContext(
                leasedDevices: nil, managedDevices: nil, runningWorkloads: facts.runningWorkloads))
            let items = review.candidates.filter { DerivedDataLayout.categories.contains($0.category) }
            if verb == .inventory || verb == .plan {
                let data = PlanData(review, items, serviceObserved: facts.runningWorkloads != nil,
                                    executionAvailable: CleanupFeatureGate.mayExecute(testHome: c.testHome, released: c.released), errors: collection.errors)
                var out = Phase04CLI.success(p4, name, deps, data, verb == .plan ? Text.plan : Text.inventory)
                if !collection.errors.isEmpty { out.exitCode = .partial }
                return out
            }
            guard let candidate = items.first(where: { $0.target == .buildProducts(directory: argument) }) else {
                return refuse("not_found", "No build output for this DerivedData folder (see 'cleanup plan').")
            }
            if verb == .preview {
                let observed = await c.system.observe(candidate.target, journal: c.journal)
                return Phase04CLI.success(p4, name, deps, PreviewData(candidate, observed), Text.preview)
            }
            guard candidate.cleanupClass == .potentiallyEligible else {
                return refuse("not_eligible", "This folder cannot be cleaned now: " + candidate.blockers.map(Text.blocker).joined(separator: ", "),
                              ["blockers": candidate.blockers.map(\.rawValue).joined(separator: ",")])
            }
            return await execute(candidate, planID: review.planID) { Text.preview(PreviewData(candidate, .success($0))) }
        case .finish:
            guard let record = c.journal.load(argument) else { return refuse("not_found", "No operation with this id.") }
            guard record.hasLeftover else { return refuse("nothing_left", "Nothing is left of this operation.") }
            let left: CleanupIdentity
            switch await c.system.observe(.buildLeftover(operationID: record.id, directory: record.directory), journal: c.journal) {
            case .success(let id): left = id
            case .failure(let e) where [.manifestMissing, .manifestInvalid].contains(e):
                return refuse(e.rawValue, "The list of files you approved for this operation is \(e == .manifestMissing ? "missing" : "damaged"), so Loadvian deletes nothing more. The rest stays here; look at it yourself: "
                              + StorageRoot.derivedData.displayLocation + "/.loadvian-cleanup/\(record.id).removing")
            case .failure(let e) where [.identityChanged, .unexpectedContent, .protectedContent].contains(e):
                return refuse(e.rawValue, "The staging folder is not what this operation left, or holds only things that were not approved. Nothing was deleted; look at it yourself: "
                              + StorageRoot.derivedData.displayLocation + "/.loadvian-cleanup/\(record.id).removing")
            case .failure: return refuse("leftover_unreadable", "The rest of this operation could not be read.")
            }
            guard let candidate = CleanupCandidate.leftover(of: record, left, at: deps.clock.now().wallClock) else {
                return refuse("leftover_unreadable", "The rest of this operation could not be read.")
            }
            return await execute(candidate, planID: CleanupCandidate.leftoverPlanID(record.id)) { Text.leftover(record, $0) }
        case .history:
            let all = c.journal.all()
            return Phase04CLI.success(p4, name, deps, HistoryData(operations: all.records.map(HistoryData.Entry.init), unreadableRecords: all.unreadable), Text.history)
        case .verify:
            guard let record = c.journal.load(argument) else { return refuse("not_found", "No operation with this id.") }
            let v = CleanupVerification.check(record, resolver: c.storage.resolver)
            var out = Phase04CLI.success(p4, name, deps, VerifyData(operation: .init(record), disk: v), Text.verify)
            if v.consistent != true { out.exitCode = .partial }
            return out
        case .recover:
            guard CleanupFeatureGate.matches(await c.service(), testHome: c.testHome) else {
                return refuse("cleanup_namespace_refused", "The Loadvian service that belongs to these files did not answer.")
            }
            let (summary, _) = await CleanupReconciler.run(system: c.system, coordination: c.coordination, pending: [], journal: c.journal)
            guard let summary else { return refuse("service_unavailable", "The Loadvian service did not answer.", [:], .unavailable) }
            let data = RecoverData(settled: summary.resolved, kept: summary.preservedLocations.map(Text.home(c)),
                                   open: summary.remaining.map { .init(id: $0.id, folder: $0.target, reason: summary.attention[$0.id] ?? $0.state.rawValue) }
                                       // Records that nothing holds any more, but whose outcome is still open.
                                       + summary.attention.filter { a in !summary.remaining.contains { $0.id == a.key } }.sorted { $0.key < $1.key }
                                       .map { .init(id: $0.key, folder: c.journal.load($0.key)?.directory ?? "unknown", reason: $0.value) },
                                   ledgerUnavailable: summary.ledgerUnavailable)
            var out = Phase04CLI.success(p4, name, deps, data, Text.recover)
            if !data.open.isEmpty || data.ledgerUnavailable { out.exitCode = .partial }
            return out
        case .prune:
            guard CleanupFeatureGate.matches(await c.service(), testHome: c.testHome), let journal = c.journal as? FileCleanupJournal else {
                return refuse("cleanup_namespace_refused", "The Loadvian service that belongs to these files did not answer.")
            }
            let plan: CleanupRetentionPlan
            switch await CleanupPruner.plan(p.all ? .history : .lists, journal: journal, coordination: c.coordination, resolver: c.storage.resolver) {
            case .success(let v): plan = v
            case .failure(let e): return refuse(e.rawValue, Text.retention(e))
            }
            guard !plan.items.isEmpty else {
                return Phase04CLI.success(p4, name, deps, CleanupRetentionResult(), { _ in "Nothing can be removed. \(plan.kept) operations still need their records.\n" })
            }
            guard confirm(Text.prune(plan)) else { return ProductionCLI.notConfirmed(p4, name, deps) }
            switch await CleanupPruner.run(plan, journal: journal, coordination: c.coordination, resolver: c.storage.resolver) {
            case .success(let r):
                var out = Phase04CLI.success(p4, name, deps, r, { "Removed \($0.lists) lists and \($0.records) records, \(Text.size($0.bytes)).\($0.failed > 0 ? " \($0.failed) files could not be removed." : "")\n" })
                if r.failed > 0 { out.exitCode = .partial }
                return out
            case .failure(let e): return refuse(e.rawValue, Text.retention(e))
            }
        case .acknowledge:
            guard let op = await c.coordination.ledger()?.operations.first(where: { $0.id == argument && $0.state == .uncertain }) else {
                return refuse("not_found", "No open operation with this id.")
            }
            guard confirm("release the hold of \(op.id) (\(op.target)) although its result is unknown. Nothing is deleted.") else {
                return ProductionCLI.notConfirmed(p4, name, deps)
            }
            switch await CleanupReconciler.acknowledge(op, coordination: c.coordination) {
            case .success: return Phase04CLI.success(p4, name, deps, ["released": op.id], { _ in "Released.\n" })
            case .failure(let r): return refuse(r.code?.rawValue ?? "service_unavailable", "The service did not release it.")
            }
        }
    }

    // MARK: - Output

    struct PlanData: Codable {
        struct Item: Codable {
            var folder: String
            /// `project`, `build_output` or `other`.
            var scope: String
            var location: String
            var category: String
            var assessment: CleanupClass
            var allocatedBytes: UInt64?
            var operation: CleanupOperation?
            /// False: the operation is only a recommendation.
            var loadvianCanRun: Bool
            var blockers: [CleanupBlocker]
            var recreationCosts: [RecreationCost]
            /// Use of the project; absent for other items.
            var use: ProjectUse?
            var lastUsed: Date?
        }
        var planId: String
        var createdAt: Date
        var serviceObserved: Bool
        /// Build output only; an upper bound, not a promise.
        var recoverableUpperBytes: UInt64
        var executionAvailable: Bool
        var items: [Item]

        init(_ r: CleanupReview, _ items: [CleanupCandidate], serviceObserved: Bool, executionAvailable: Bool, errors: [DiagnosticError]) {
            planId = r.planID
            createdAt = r.createdAt
            self.serviceObserved = serviceObserved
            recoverableUpperBytes = CleanupReview.upperBytes(items.filter { $0.operation == .deleteBuildProducts })
            self.executionAvailable = executionAvailable
            self.items = items.map { c in
                let (scope, folder) = switch c.target {
                case .buildProducts(let d): ("build_output", d)
                case .derivedData(let d): ("project", d)
                default: ("other", c.label)
                }
                return Item(folder: folder, scope: scope, location: c.location, category: c.category.rawValue, assessment: c.cleanupClass,
                            allocatedBytes: c.allocatedBytes, operation: c.operation, loadvianCanRun: c.operation?.isExecutable ?? false,
                            blockers: c.blockers, recreationCosts: c.recreationCosts, use: c.use, lastUsed: c.lastUsed)
            }
        }
    }

    struct PreviewData: Codable {
        var folder: String
        var location: String
        var assessment: CleanupClass
        var blockers: [CleanupBlocker]
        var use: ProjectUse?
        var lastUsed: Date?
        var content: BuildTreeSummary?
        var toolchain: String?
        /// Why the folder could not be inspected (stable code).
        var problem: String?
        var reversible = false

        init(_ c: CleanupCandidate, _ observed: Result<CleanupIdentity, CleanupPathProblem>) {
            folder = c.target.projectDirectory ?? c.label
            location = c.location
            assessment = c.cleanupClass
            blockers = c.blockers
            use = c.use
            lastUsed = c.lastUsed
            switch observed {
            case .success(let id):
                content = id.content
                if case .buildProducts(_, _, _, _, _, let t) = id { toolchain = t.label }
            case .failure(let e): problem = e.rawValue
            }
        }
    }

    struct RunData: Codable {
        var result: CleanupItemResult
        /// The service confirmed the end; otherwise builds stay held until `cleanup recover`.
        var endConfirmed: Bool
    }

    struct HistoryData: Codable {
        struct Entry: Codable {
            var id: String
            var folder: String
            var phase: CleanupJournalRecord.Phase
            var outcome: CleanupOutcome?
            var code: String?
            var startedAt: Date
            var approvedOn: CleanupApprovalSurface
            var approvedContent: BuildTreeSummary?
            var removal: CleanupRemovalStats?
            var observedFreeDelta: Int64?
            var hasLeftover: Bool

            init(_ r: CleanupJournalRecord) {
                id = r.id
                folder = r.directory
                phase = r.phase
                outcome = r.result?.outcome
                code = r.result?.errorCode
                startedAt = r.startedAt
                approvedOn = r.surface
                approvedContent = r.identity.content
                removal = r.result?.removal
                observedFreeDelta = r.result?.observedFreeDelta
                hasLeftover = r.hasLeftover
            }
        }
        var operations: [Entry]
        var unreadableRecords: Int
    }

    struct VerifyData: Codable {
        var operation: HistoryData.Entry
        var disk: CleanupVerification
    }

    struct RecoverData: Codable {
        struct Open: Codable {
            var id: String
            var folder: String
            var reason: String
        }
        var settled: Int
        var kept: [String]
        var open: [Open]
        var ledgerUnavailable: Bool
    }

    enum Text {
        static func size(_ b: UInt64?) -> String { b.map { Render.decimalBytes($0) } ?? "unknown" }
        static func signed(_ b: Int64?) -> String {
            guard let b else { return "unknown" }
            return (b < 0 ? "-" : "+") + Render.decimalBytes(b.magnitude)
        }
        static func home(_ c: Context) -> (String) -> String {
            let home = c.storage.resolver.homeDirectory
            return { $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 }
        }
        static func blocker(_ b: CleanupBlocker) -> String { b.rawValue.replacingOccurrences(of: "_", with: " ") }

        static func inventory(_ d: PlanData) -> String {
            guard !d.items.isEmpty else { return "No DerivedData found.\n" }
            return Render.table(["FOLDER", "WHAT", "ON DISK"], d.items.map {
                [$0.folder, $0.scope == "build_output" ? "build output (part of the project folder)" : $0.scope == "project" ? "project folder" : $0.category, size($0.allocatedBytes)]
            }) + "Sizes on disk of complete measurements only. Nothing was changed.\n"
        }

        static func plan(_ d: PlanData) -> String {
            var s = ""
            for cls in CleanupClass.allCases.sorted() {
                let rows = d.items.filter { $0.assessment == cls }
                guard !rows.isEmpty else { continue }
                s += "\(cls.rawValue.replacingOccurrences(of: "_", with: " ").uppercased())\n" + Render.table(["FOLDER", "WHAT", "ON DISK", "NOTE"], rows.map {
                    [$0.folder, $0.scope == "build_output" ? "build output" : $0.scope == "project" ? "project folder" : $0.category, size($0.allocatedBytes),
                     ($0.blockers.isEmpty ? ($0.loadvianCanRun ? "can be removed after your approval" : "recommendation only") : $0.blockers.map(blocker).joined(separator: ", ")) + use($0.use)]
                }) + "\n"
            }
            if d.items.isEmpty { s += "No DerivedData found.\n" }
            if !d.serviceObserved { s += "The Loadvian service was not reached, so running builds are unknown and nothing can be offered.\n" }
            s += "Recoverable from build output: up to \(size(d.recoverableUpperBytes)). An estimate: clones, snapshots and other activity change the real gain.\n"
            return s + "Nothing is selected and nothing was changed. Next: \(SRMIdentity.cliName) cleanup preview <folder>\n"
        }

        static func content(_ c: BuildTreeSummary) -> String {
            var s = "  contains:  \(c.files) files, \(c.directories) folders, \(c.symbolicLinks) links\n"
            s += "  size:      \(size(c.logicalBytes)) logical, \(size(c.allocatedBytes)) on disk (upper bound of what is freed)\n"
            if c.hardLinkedFiles > 0 { s += "  note:      \(c.hardLinkedFiles) files have other names elsewhere; they free nothing and are not counted\n" }
            if let kept = c.kept, kept > 0 { s += "  kept:      \(kept) entries were not in the first approval or changed since; they and their folders stay\n" }
            return s
        }

        static func preview(_ d: PreviewData) -> String {
            var s = "Permanently delete the build output of \(d.folder)\n  folder:    \(d.location)\n"
            if let c = d.content { s += content(c) }
            if let t = d.toolchain { s += "  built by:  \(t) will build it again; the next build takes longer\n" }
            if d.use == .recent { s += "  in use:    this project was used in the last 14 days\n" }
            if d.use == .unknown { s += "  in use:    unknown when this project was last used\n" }
            s += "  This cannot be undone and does not use the Trash.\n"
            s += "  Lost for good: symbols (dSYM) and products of builds you gave to others from this folder. Archives are not touched.\n"
            s += "  Kept: sources, package checkouts, index, logs and test results of the project.\n"
            if let p = d.problem { s += "  Cannot be cleaned: \(CleanupPathProblem(rawValue: p).map(problem) ?? p)\n" }
            if d.assessment != .potentiallyEligible { s += "  Not possible now: \(d.blockers.map(blocker).joined(separator: ", "))\n" }
            return s
        }

        static func leftover(_ r: CleanupJournalRecord, _ id: CleanupIdentity) -> String {
            "Permanently delete the rest of \(r.id) (\(r.directory))\n" + (id.content.map(content) ?? "") + "  This cannot be undone.\n"
        }

        static func removal(_ s: CleanupRemovalStats?) -> String {
            guard let s else { return "  removed:   unknown (the operation was interrupted)\n" }
            return "  removed:   \(s.deleted) entries, failed \(s.failed), skipped \(s.skipped)\n"
                + "  size:      \(size(s.logicalBytes)) logical, \(size(s.allocatedBytes)) on disk\n"
        }

        static func outcome(_ o: CleanupOutcome?, _ code: String?) -> String {
            let word = switch o {
            case .deleted: "Deleted"
            case .partiallyDeleted: "Only a part was deleted"
            case .movedToTrash: "Moved to the Trash; no space is freed until you empty it"
            case .refused: "Refused; nothing was deleted"
            case .cancelled: "Cancelled; nothing was deleted"
            case .failed: "Failed"
            case .uncertain: "The result could not be established"
            case .preserved: "Nothing was deleted; the folder is kept in Loadvian's staging folder because a new one has its name"
            case nil: "Not finished"
            }
            return word + (code.map { " (\($0))" } ?? "")
        }

        static func run(_ d: RunData) -> String {
            let r = d.result
            var s = outcome(r.outcome, r.errorCode ?? r.failures.first?.rawValue) + ".\n"
            if r.outcome == .deleted || r.outcome == .partiallyDeleted {
                s += removal(r.removal)
                s += "  free space: \(signed(r.observedFreeDelta))\(r.observedFreeDelta == nil ? " (could not be measured on the folder's volume)" : " observed on the whole disk, which includes everything else that happened meanwhile")\n"
            }
            if let id = r.operationID { s += "  operation: \(id)\n" }
            if r.outcome == .partiallyDeleted, let id = r.operationID {
                // The rest belongs to the first operation, also after a continuation.
                let first = if case .buildLeftover(let f, _) = r.target { f } else { id }
                s += r.errorCode == "unexpected_content"
                    ? "What is left was not approved or changed since, and stays. Look at it yourself: \(StorageRoot.derivedData.displayLocation)/.loadvian-cleanup/\(first).removing\n"
                    : "Delete the rest with: \(SRMIdentity.cliName) cleanup finish \(first)\n"
            }
            if r.recordSaved == false { s += "Loadvian could not save the record of this result.\n" }
            if !d.endConfirmed || r.outcome == .uncertain || r.outcome == .preserved {
                s += "Builds coordinated by Loadvian stay paused until you run: \(SRMIdentity.cliName) cleanup recover\n"
            }
            return s
        }

        static func history(_ d: HistoryData) -> String {
            var s = d.operations.isEmpty ? "No cleanup was run.\n" : Render.table(["OPERATION", "STARTED", "FOLDER", "RESULT", "DELETED ON DISK", "FREE SPACE CHANGE"], d.operations.map {
                [$0.id, Phase04CLI.Text.date($0.startedAt), $0.folder, $0.outcome?.rawValue ?? $0.phase.rawValue, size($0.removal?.allocatedBytes), signed($0.observedFreeDelta)]
            })
            if d.unreadableRecords > 0 { s += "\(d.unreadableRecords) records could not be read.\n" }
            return s
        }

        static func verify(_ d: VerifyData) -> String {
            var s = "\(d.operation.id) (\(d.operation.folder))\n  recorded:  \(outcome(d.operation.outcome, d.operation.code))\n"
            if d.operation.outcome == .deleted || d.operation.outcome == .partiallyDeleted {
                s += removal(d.operation.removal) + "  free space: \(signed(d.operation.observedFreeDelta)) observed at the time\n"
            }
            let folder = switch d.disk.folder {
            case .absent: "the folder is gone"
            case .rebuilt: "the folder is gone; a later build made a new one"
            case .original: "the original folder is there"
            case .unknown: "the folder could not be read"
            }
            s += "  on disk:   \(folder)\(d.disk.leftover == true ? "; a rest is in Loadvian's staging folder" : "")\n"
            return s + "  \(d.disk.consistent.map { $0 ? "The disk agrees with the record." : "The disk does NOT agree with the record." } ?? "This cannot be decided.")\n"
        }

        static func recover(_ d: RecoverData) -> String {
            var s = "Settled: \(d.settled). Still open: \(d.open.count).\n"
            for k in d.kept { s += "  Kept, not deleted: \(k)\n" }
            for o in d.open { s += "  \(o.id) (\(o.folder)): \(o.reason)\n" }
            if d.ledgerUnavailable { s += "The service cannot read its record of started operations. Nothing was cleared.\n" }
            return s
        }

        static func use(_ u: ProjectUse?) -> String {
            switch u {
            case .recent: "; used in the last 14 days"
            case .unknown: "; last use unknown"
            case .unused, nil: ""
            }
        }

        static func prune(_ p: CleanupRetentionPlan) -> String {
            var s = "Remove \(p.lists) lists of approved files" + (p.scope == .history ? " and \(p.records) history records" : "") + " (\(size(p.bytes)))\n"
            s += p.scope == .history ? "  The history of these cleanups is lost. 'cleanup verify' cannot check them any more.\n" : "  The history stays.\n"
            return s + "  \(p.kept) operations stay, because something may still need them. Your own files are not touched.\n"
        }

        static func retention(_ p: CleanupRetentionProblem) -> String {
            switch p {
            case .busy: "A cleanup or a recovery is running. Try again when it has ended."
            case .unavailable: "There are no cleanup records, or their folder cannot be used."
            case .unreadableRecords: "At least one record cannot be read. It could belong to any other one, so nothing is removed."
            case .holdsUnknown: "The Loadvian service did not say which cleanups are open, so nothing is removed."
            }
        }

        static func testHome(_ p: CleanupTestHome.Problem) -> String {
            switch p {
            case .notAbsolute: "The test folder must be an absolute path."
            case .unavailable: "The test folder does not exist or is not yours."
            case .userHome: "This is a user's own home folder or contains one. Cleanup never runs there."
            case .notMarked: "The folder is not marked as a test folder (\(CleanupTestHome.markerName))."
            }
        }

        static func problem(_ p: CleanupPathProblem) -> String {
            switch p {
            case .missing: "The folder is not there."
            case .unexpectedContent: "It contains something that is not build output."
            case .protectedContent: "It contains sources, archives, test results or credentials."
            case .tooLarge: "It is too large to be checked completely."
            case .toolchainUnverified: "Removing build output was not verified with the selected Xcode (verified: \(BuildToolchain.verified.map(\.label).sorted().joined(separator: ", ")))."
            case .interlockUnavailable: "It has no build database, so Loadvian could not keep a build out."
            case .symbolicLink, .notCanonical, .notDirectory: "It is not a plain folder."
            case .differentVolume: "It spans more than one volume."
            case .notOwned: "It belongs to another user."
            case .cancelled: "Cancelled."
            case .identityChanged: "It is not the folder that was recorded."
            case .manifestMissing, .manifestInvalid: "The list of approved files is missing or damaged."
            case .invalidName, .sharedCache, .rootUnavailable, .unreadable: "It could not be read safely (\(p.rawValue))."
            }
        }
    }
}
