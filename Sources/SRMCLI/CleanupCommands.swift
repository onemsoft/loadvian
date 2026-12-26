import AdvisorKit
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
        var pilot: String?
        var pilotCache: String?
        var all = false
    }

    enum Verb: String { case inventory, plan, goal, guide, preview, run, history, verify, recover, acknowledge, finish, prune }

    /// Everything a command touches. Injected by tests.
    struct Context {
        var system: any CleanupSystem
        var coordination: any CleanupCoordination
        var service: @Sendable () async -> CleanupServiceState?
        var journal: any CleanupJournal
        var storage: StorageEnvironment
        var deps: CLIDependencies
        var testHome: CleanupTestHome?
        var pilot: CleanupPilot?
        /// With `pilot` only: held until the command ends.
        var standstill: Result<ProductionStandstill, ProductionStandstill.Problem>?
        /// The release gate. The live adapter follows the constant whatever stands here.
        var released = CleanupReleaseGate.defaultNamespaceExecution
        var settlers = CleanupSettlers()
    }

    /// What the user types for an item.
    static func name(_ c: CleanupCandidate) -> String {
        if case .packageCache(let t) = c.target { return t.rawValue }
        return c.target.projectDirectory ?? c.label
    }

    /// Decimal units, like the disk sizes everywhere else. A bare number is ambiguous and refused.
    static func goal(_ s: String) -> SpaceGoal? {
        if s == "recommended" { return .recommended }
        let u = s.uppercased()
        for (unit, factor) in [("TB", 1e12), ("GB", 1e9), ("MB", 1e6)] where u.hasSuffix(unit) {
            let n = u.dropLast(2)
            guard !n.isEmpty, n.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let v = Double(n), v > 0, v * factor <= 1e15 else { return nil }
            return .bytes(UInt64(v * factor))
        }
        return nil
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
            case "--pilot-folder":
                guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") else { return .failure(usage("\(a) needs a DerivedData folder name")) }
                i += 1
                p.pilot = arguments[i]
            case "--pilot-cache":
                guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") else { return .failure(usage("\(a) needs the name of a package tool")) }
                i += 1
                p.pilotCache = arguments[i]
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
        var pilot: CleanupPilot?
        if p.pilot != nil, p.pilotCache != nil { return .failure(usage("use --pilot-folder or --pilot-cache, not both")) }
        if let name = p.pilot ?? p.pilotCache {
            let option = p.pilot == nil ? "--pilot-cache" : "--pilot-folder"
            guard CleanupFeatureGate.developmentBuild else {
                return .failure(DiagnosticError(code: .unrecognized("feature_disabled"), message: "Trial folders are for development builds only."))
            }
            guard home != nil else { return .failure(usage("\(option) needs --test-home for the isolated service and the records")) }
            pilot = p.pilot == nil ? CleanupPilot(cache: name) : CleanupPilot(folder: name)
            guard pilot != nil else {
                return .failure(usage(p.pilot == nil ? "--pilot-cache needs one of \(PackageTool.allCases.filter { $0.support == .native }.map(\.rawValue).joined(separator: ", "))"
                                          : "--pilot-folder needs the name of one DerivedData project folder"))
            }
        }
        let records = home?.path
        if let home {
            (storage, deps) = home.scope(storage, deps)
            // The files are the user's own; the service and the records stay in the test home.
            if let pilot { storage.resolver = pilot.resolver }
        }
        let standstill = pilot == nil ? nil : ProductionStandstill.acquire()
        let xcode = deps.xcode
        let coordination = DaemonCleanupCoordination(socketPath: p.socket ?? (pilot == nil ? deps.socketPath() : home!.socketPath), surface: .cli,
                                                     appInstanceID: "cli-" + UUID().uuidString.lowercased())
        return .success(Context(
            system: LiveCleanupSystem(runner: deps.commandRunner, testHome: home, pilot: pilot, standstill: try? standstill?.get(), toolchain: {
                let x = await xcode()
                guard let v = x.xcodeVersion, let b = x.buildVersion else { return nil }
                return BuildToolchain(version: v, build: b)
            }),
            coordination: coordination, service: { await coordination.service() },
            journal: FileCleanupJournal(homeDirectory: records ?? storage.resolver.homeDirectory), storage: storage, deps: deps, testHome: home, pilot: pilot, standstill: standstill,
            settlers: .live(coordination: coordination, storage: deps.storage ?? storage, home: records ?? storage.resolver.homeDirectory, runner: deps.commandRunner)))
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
            return bad("use: cleanup inventory | plan | goal <size>|recommended | guide | preview|run <folder or package tool> | history | verify|finish|acknowledge <id> | recover | prune [--all]")
        }
        let takesArgument = [.goal, .preview, .run, .verify, .acknowledge, .finish].contains(verb)
        guard p.words.count == (takesArgument ? 3 : 2) else {
            return bad(takesArgument ? "'cleanup \(verb.rawValue)' needs exactly one \(verb == .preview || verb == .run ? "DerivedData folder name or package tool (\(PackageTool.allCases.map(\.rawValue).joined(separator: ", ")))" : verb == .goal ? "size like 10GB, or 'recommended'" : "operation id")"
                       : "'cleanup \(verb.rawValue)' takes no argument")
        }
        guard !p.all || verb == .prune else { return bad("--all belongs to 'cleanup prune'") }
        let argument = p.words.last!
        var goal = SpaceGoal.recommended
        if verb == .goal {
            guard let g = Self.goal(argument) else { return bad("'cleanup goal' needs a size like 10GB or 500MB, or 'recommended'") }
            goal = g
        }
        let c: Context
        if let injected { c = injected } else {
            switch live(p, deps) {
            case .success(let v): c = v
            case .failure(let e): return Phase04CLI.failure(p4, name, deps, e, .refused)
            }
        }
        if let pilot = c.pilot {
            guard [.preview, .run, .history, .verify, .recover, .finish].contains(verb) else {
                return refuse("pilot_folder_only", "With a trial folder only preview, run, history, verify, recover and finish are possible.")
            }
            let folder: String? = switch verb {
            case .preview, .run: argument
            case .verify, .finish: c.journal.load(argument)?.directory
            default: nil
            }
            if let folder, folder != pilot.folder {
                return refuse("pilot_folder_only", "This trial covers only \(pilot.folder). Nothing else is touched.")
            }
            if [.run, .recover, .finish].contains(verb) {
                switch c.standstill ?? .failure(.unknown) {
                case .success(let s) where s.isCurrent: break
                case .success: return refuse(ProductionStandstill.Problem.unknown.rawValue, Text.standstill(.unknown))
                case .failure(let e): return refuse(e.rawValue, Text.standstill(e))
                }
            }
        }
        let available = CleanupFeatureGate.mayExecute(testHome: c.testHome, released: c.released)
        if [.run, .recover, .acknowledge, .finish, .prune].contains(verb), !available {
            return c.testHome != nil ? refuse("feature_disabled", "Test folders are for development builds only.")
                : refuse("production_execution_locked", "Cleanup is not released for your own files yet. This version only plans.")
        }
        let conditions: @Sendable () async -> CleanupRunConditions = {
            CleanupRunConditions(gateEnabled: CleanupFeatureGate.mayExecute(testHome: c.testHome, released: c.released), demo: false, pinned: [],
                                 serviceMatches: CleanupFeatureGate.matches(await c.service(), testHome: c.testHome))
        }
        func execute(_ candidate: CleanupCandidate, planID: String, text: (CleanupEvidence) -> String) async -> CLIOutput {
            let reviewed: CleanupEvidence
            switch await c.system.evidence(candidate.target, journal: c.journal) {
            case .success(let e): reviewed = e
            case .failure(let e): return refuse(e.rawValue, Text.problem(e))
            }
            if case .buildProducts = candidate.target,
               let p = ProjectActivity.problem(reviewed.project, approved: reviewed.project, at: deps.clock.now().wallClock) {
                return refuse(p.rawValue, Text.project(p))
            }
            guard confirm(text(reviewed)) else { return ProductionCLI.notConfirmed(p4, name, deps) }
            let book = CleanupApprovalBook(clock: deps.clock)
            let work: CleanupWorkItem
            switch await c.system.approve(candidate, planID: planID, reviewed: reviewed, book: book, journal: c.journal, surface: .terminalConfirmation) {
            case .success(let w): work = w
            case .failure(let e):
                let message = switch e {
                case .changedSinceReview: "The folder changed or the project was used since the preview. Review it again."
                case .projectActive: Text.project(.active)
                case .projectUseUnknown: Text.project(.unknown)
                default: "The approval was not accepted."
                }
                return refuse(e.rawValue, message)
            }
            let executor = CleanupExecutor(system: c.system, coordination: c.coordination, approvals: book, journal: c.journal)
            var report = await executor.run([work], planID: planID, conditions: conditions)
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
        case .guide: return Phase04CLI.success(p4, name, deps, GuidedCleanup.all, Text.guide)
        case .inventory, .plan, .goal, .preview, .run:
            // A trial of one cache reads this cache only.
            var storage = c.storage
            storage.onlyPackageTool = c.pilot?.tool
            let categories: Set<StorageCategory> = c.pilot == nil ? DerivedDataLayout.categories.union([.packageCache]) : c.pilot?.tool == nil ? DerivedDataLayout.categories : [.packageCache]
            let collection = await SRMCommandLine.collectStorage(storage, c.deps, detailed: true, categories: categories,
                                                                 budget: .standard, interactive: false)
            if let refusal = collection.refusal { return Phase04CLI.failure(p4, name, deps, refusal, .tempFailure) }
            let facts = await c.coordination.facts(udid: nil)
            var context = CleanupReviewContext(leasedDevices: nil, managedDevices: nil, runningWorkloads: facts.runningWorkloads)
            context.cleanableTools = CleanupFeatureGate.cleanableTools(testHome: c.testHome, released: c.released)
            if let pilot = c.pilot { context.cleanableTools.formIntersection(pilot.tool.map { [$0] } ?? []) }
            let review = CleanupReviewBuilder.review(collection.inventory, context: context)
            let items = review.candidates.filter { DerivedDataLayout.categories.contains($0.category) || $0.category == .packageCache }
            if verb == .inventory || verb == .plan {
                let data = PlanData(review, items, serviceObserved: facts.runningWorkloads != nil,
                                    executionAvailable: available, errors: collection.errors)
                var out = Phase04CLI.success(p4, name, deps, data, verb == .plan ? Text.plan : Text.inventory)
                if !collection.errors.isEmpty { out.exitCode = .partial }
                return out
            }
            if verb == .goal {
                var offered = review
                offered.candidates = items
                let data = GoalData(SpaceGoalPlanner.plan(offered, goal: goal, now: deps.clock.now().wallClock),
                                    planID: review.planID, serviceObserved: facts.runningWorkloads != nil, executionAvailable: available)
                var out = Phase04CLI.success(p4, name, deps, data, Text.goal)
                if !collection.errors.isEmpty { out.exitCode = .partial }
                return out
            }
            let wanted = PackageTool(rawValue: argument).map { CleanupTarget.packageCache(tool: $0) } ?? .buildProducts(directory: argument)
            guard let candidate = items.first(where: { $0.target == wanted }) else {
                return refuse("not_found", "No build output or package cache with this name (see 'cleanup plan').")
            }
            let available: Bool = if case .packageCache(let t) = wanted { context.cleanableTools.contains(t) } else { available }
            if verb == .preview {
                let observed = await c.system.evidence(candidate.target, journal: c.journal)
                return Phase04CLI.success(p4, name, deps, PreviewData(candidate, observed, executionAvailable: available, standstill: c.standstill, at: deps.clock.now().wallClock), Text.preview)
            }
            guard candidate.cleanupClass == .potentiallyEligible else {
                return refuse("not_eligible", "This folder cannot be cleaned now: " + candidate.blockers.map(Text.blocker).joined(separator: ", "),
                              ["blockers": candidate.blockers.map(\.rawValue).joined(separator: ",")])
            }
            return await execute(candidate, planID: review.planID) { Text.preview(PreviewData(candidate, .success($0), executionAvailable: available, standstill: c.standstill, at: deps.clock.now().wallClock)) }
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
            return await execute(candidate, planID: CleanupCandidate.leftoverPlanID(record.id)) { Text.leftover(record, $0.identity) }
        case .history:
            let all = OperationHistory.read(cleanup: c.journal, artifacts: c.settlers.artifacts?.journal, maintenance: c.settlers.maintenance?.journal)
            return Phase04CLI.success(p4, name, deps, HistoryData(operations: c.journal.all().records.map(HistoryData.Entry.init), unreadableRecords: all.unreadable,
                                                                  entries: all.entries, unreadableFolders: all.unreadableFolders), Text.history)
        case .verify:
            var other: OperationVerifyData?
            if let r = c.settlers.artifacts?.journal.record(of: argument), let e = OperationHistory.Entry.of(r, writtenAt: c.settlers.artifacts?.journal.writtenAt(r.id)).first(where: { $0.id == argument }) {
                other = .init(operation: e, disk: .check(r, e))
            } else if let r = c.settlers.maintenance?.journal.load(argument) {
                other = .init(operation: .init(r), disk: await .check(r, c.settlers.maintenance?.system))
            }
            if let other {
                var out = Phase04CLI.success(p4, name, deps, other, Text.verify)
                if other.disk.consistent != true { out.exitCode = .partial }
                return out
            }
            guard let record = c.journal.load(argument) else { return refuse("not_found", "No operation with this id.") }
            let v = CleanupVerification.check(record, resolver: c.storage.resolver)
            var out = Phase04CLI.success(p4, name, deps, VerifyData(operation: .init(record), disk: v), Text.verify)
            if v.consistent != true { out.exitCode = .partial }
            return out
        case .recover:
            guard CleanupFeatureGate.matches(await c.service(), testHome: c.testHome) else {
                return refuse("cleanup_namespace_refused", "The Loadvian service that belongs to these files did not answer.")
            }
            let (summary, _) = await CleanupReconciler.run(system: c.system, coordination: c.coordination, pending: [], journal: c.journal, settlers: c.settlers)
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
            /// `project`, `build_output`, `package_cache` or `other`.
            var scope: String
            var location: String
            var category: String
            var assessment: CleanupClass
            var allocatedBytes: UInt64?
            var operation: CleanupOperation?
            /// False: the operation is only a recommendation, or this version only plans.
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
        /// Build output and the package caches this version may empty; an upper bound, not a promise.
        var recoverableUpperBytes: UInt64
        var executionAvailable: Bool
        var items: [Item]

        init(_ r: CleanupReview, _ items: [CleanupCandidate], serviceObserved: Bool, executionAvailable: Bool, errors: [DiagnosticError]) {
            planId = r.planID
            createdAt = r.createdAt
            self.serviceObserved = serviceObserved
            recoverableUpperBytes = CleanupReview.upperBytes(items.filter { $0.operation?.isExecutable == true })
            self.executionAvailable = executionAvailable
            self.items = items.map { c in
                let (scope, folder) = switch c.target {
                case .buildProducts(let d): ("build_output", d)
                case .derivedData(let d): ("project", d)
                case .packageCache(let t): ("package_cache", t.rawValue)
                default: ("other", c.label)
                }
                return Item(folder: folder, scope: scope, location: c.location, category: c.category.rawValue, assessment: c.cleanupClass,
                            allocatedBytes: c.allocatedBytes, operation: c.operation, loadvianCanRun: executionAvailable && c.operation?.isExecutable == true,
                            blockers: c.blockers, recreationCosts: c.recreationCosts, use: c.use, lastUsed: c.lastUsed)
            }
        }
    }

    /// A Smart Optimize plan (D-295). It only reads; every item still needs its own `cleanup run`.
    struct GoalData: Codable {
        struct Item: Codable {
            var folder: String
            var location: String
            /// Order of the picks; absent for the others.
            var priority: Int?
            /// Why it is not picked.
            var reason: SpaceExclusion?
            var manualChoice: Bool
            var upperBytes: UInt64?
            var recreationCosts: [RecreationCost]
            var blockers: [CleanupBlocker]
            var use: ProjectUse?
            var lastUsed: Date?
            var measuredAt: Date?

            init(_ c: CleanupCandidate, priority: Int? = nil, reason: SpaceExclusion? = nil) {
                folder = CleanupCLI.name(c)
                location = c.location
                self.priority = priority
                self.reason = reason
                manualChoice = reason?.allowsManualChoice ?? false
                upperBytes = c.reclaimableUpperBytes ?? c.allocatedBytes
                recreationCosts = c.recreationCosts
                blockers = c.blockers
                use = c.use
                lastUsed = c.lastUsed
                measuredAt = c.measuredAt
            }
        }
        var planId: String
        var status: SpacePlan.Status
        /// Absent for the recommendation.
        var goalBytes: UInt64?
        var pickedUpperBytes: UInt64
        var suitableUpperBytes: UInt64
        var exceedsGoal: Bool
        var serviceObserved: Bool
        var executionAvailable: Bool
        var picks: [Item]
        var others: [Item]

        init(_ p: SpacePlan, planID: String, serviceObserved: Bool, executionAvailable: Bool) {
            planId = planID
            status = p.status
            goalBytes = p.goalBytes
            pickedUpperBytes = p.pickedUpperBytes
            suitableUpperBytes = p.suitableUpperBytes
            exceedsGoal = p.exceedsGoal
            self.serviceObserved = serviceObserved
            self.executionAvailable = executionAvailable
            picks = p.picks.map { Item($0.candidate, priority: $0.priority) }
            others = p.excluded.map { Item($0.candidate, reason: $0.reason) }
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
        /// False: this version only plans; the preview is not an offer.
        var executionAvailable: Bool
        /// Trial folder only: `stopped` when the installed service does not run and is kept from starting, else why not.
        var installedService: String?
        /// M19: a package tool's own command would run; `toolchain` names the tool and its version.
        var packageCache: Bool?

        init(_ c: CleanupCandidate, _ observed: Result<CleanupEvidence, CleanupPathProblem>, executionAvailable: Bool,
             standstill: Result<ProductionStandstill, ProductionStandstill.Problem>? = nil, at now: Date) {
            installedService = standstill.map { switch $0 { case .success: "stopped"; case .failure(let e): e.rawValue } }
            self.executionAvailable = executionAvailable
            folder = CleanupCLI.name(c)
            packageCache = if case .packageCache = c.target { true } else { nil }
            location = c.location
            assessment = c.cleanupClass
            blockers = c.blockers
            use = c.use
            lastUsed = c.lastUsed
            switch observed {
            case .success(let e):
                content = e.identity.content
                if case .buildProducts(_, _, _, _, _, let t) = e.identity { toolchain = t.label }
                if case .packageCache(let t, _, _, _, _, let p) = e.identity { toolchain = "\(t.name) \(p.version)" }
                // Read now; the scan can be older.
                if let p = e.project { (use, lastUsed) = (p.use(at: now), p.lastUsed) }
                if case .buildProducts = c.target {
                    problem = ProjectActivity.problem(e.project, approved: e.project, at: now)?.rawValue
                }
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
        /// Cleanups of DerivedData and package caches only, as before 1.6.0 rc.2.
        var operations: [Entry]
        /// Of every kind.
        var unreadableRecords: Int
        /// Every kind of operation.
        var entries: [OperationHistory.Entry]
        var unreadableFolders: Int
    }

    struct OperationVerifyData: Codable {
        var operation: OperationHistory.Entry
        var disk: OperationVerification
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
        static func blocker(_ b: CleanupBlocker) -> String { b == .awaitingValidation ? "not released yet" : b.rawValue.replacingOccurrences(of: "_", with: " ") }

        static func inventory(_ d: PlanData) -> String {
            guard !d.items.isEmpty else { return "No DerivedData and no package cache found.\n" }
            return Render.table(["FOLDER", "WHAT", "ON DISK"], d.items.map {
                [$0.folder, $0.scope == "package_cache" ? "download cache of a package tool" : $0.scope == "build_output" ? "build output (part of the project folder)" : $0.scope == "project" ? "project folder" : $0.category, size($0.allocatedBytes)]
            }) + "Sizes on disk of complete measurements only. Nothing was changed.\n"
        }

        /// Nothing may sound removable while the release gate is closed (TD-3104).
        static func note(_ i: PlanData.Item, _ available: Bool) -> String {
            if i.loadvianCanRun { return "can be removed after your approval" }
            return !available && i.operation?.isExecutable == true ? "could be removed; this version only plans" : "recommendation only"
        }

        static let planningOnly = "This version of Loadvian only plans. It cannot remove anything, also not with your approval.\n"

        static func plan(_ d: PlanData) -> String {
            var s = ""
            for cls in CleanupClass.allCases.sorted() {
                let rows = d.items.filter { $0.assessment == cls }
                guard !rows.isEmpty else { continue }
                s += "\(cls.rawValue.replacingOccurrences(of: "_", with: " ").uppercased())\n" + Render.table(["FOLDER", "WHAT", "ON DISK", "NOTE"], rows.map {
                    [$0.folder, $0.scope == "package_cache" ? "download cache" : $0.scope == "build_output" ? "build output" : $0.scope == "project" ? "project folder" : $0.category, size($0.allocatedBytes),
                     ($0.blockers.isEmpty ? note($0, d.executionAvailable) : $0.blockers.map(blocker).joined(separator: ", ")) + ($0.scope == "package_cache" ? "" : use($0.use))]
                }) + "\n"
            }
            if d.items.isEmpty { s += "No DerivedData found.\n" }
            if !d.serviceObserved { s += "The Loadvian service was not reached, so running builds are unknown and nothing can be offered.\n" }
            s += "Recoverable: up to \(size(d.recoverableUpperBytes)). An estimate: clones, snapshots and other activity change the real gain.\n"
            if !d.executionAvailable { s += planningOnly }
            return s + "Nothing is selected and nothing was changed. Next: \(SRMIdentity.cliName) cleanup preview <folder or package tool>\n"
        }

        static func goal(_ d: GoalData) -> String {
            var s = switch d.status {
            case .ready: d.goalBytes.map { "Goal \(size($0)): this selection covers up to \(size(d.pickedUpperBytes)).\n" } ?? "Recommended: up to \(size(d.pickedUpperBytes)).\n"
            case .belowGoal: "Up to \(size(d.pickedUpperBytes)) of \(size(d.goalBytes)) can be cleaned safely. The goal cannot be reached; no rule is relaxed for it.\n"
            case .nothingSuitable: "Nothing can be recommended for cleaning now.\n"
            case .staleEvidence: "The measurement is too old to recommend anything.\n"
            }
            if d.exceedsGoal { s += "This is much more than the goal, because no smaller item is enough.\n" }
            if !d.picks.isEmpty {
                s += Render.table(["#", "FOLDER", "UP TO", "LAST USED", "TO GET IT BACK"], d.picks.map {
                    ["\($0.priority ?? 0)", $0.folder, size($0.upperBytes), $0.lastUsed.map { Phase04CLI.Text.date($0) } ?? "unknown",
                     $0.recreationCosts.contains(.coldBuild) ? "full rebuild" : $0.recreationCosts == [.redownload] ? "download again" : $0.recreationCosts.map(\.rawValue).joined(separator: ", ")]
                })
            }
            if !d.others.isEmpty {
                // The largest of each reason; the JSON output has them all.
                let shown = 6
                var rows: [[String]] = []
                for (reason, items) in Dictionary(grouping: d.others, by: \.reason).sorted(by: { ($0.key?.rawValue ?? "") < ($1.key?.rawValue ?? "") }) {
                    let items = items.sorted { ($0.upperBytes ?? 0, $1.folder) > ($1.upperBytes ?? 0, $0.folder) }
                    rows += items.prefix(shown).map { [$0.folder, size($0.upperBytes), why($0), $0.manualChoice ? "possible" : "no"] }
                    if items.count > shown { rows.append(["… \(items.count - shown) more", "", reason.map { why($0) } ?? "", ""]) }
                }
                s += "\nNOT SELECTED\n" + Render.table(["FOLDER", "SIZE", "WHY", "BY HAND"], rows)
            }
            if !d.serviceObserved { s += "The Loadvian service was not reached, so running builds are unknown and nothing can be offered.\n" }
            s += "Sizes are upper bounds, not a promise of free space. Nothing was changed.\n"
            return s + (d.executionAvailable ? "Next, one by one: \(SRMIdentity.cliName) cleanup run <folder or package tool>\n" : planningOnly)
        }

        static func why(_ i: GoalData.Item) -> String {
            let text = i.reason.map { why($0) } ?? ""
            return i.blockers.isEmpty ? text : text + " (" + i.blockers.map(blocker).joined(separator: ", ") + ")"
        }

        static func why(_ r: SpaceExclusion) -> String {
            switch r {
            case .protected: "protected"
            case .activeWork: "in use or active work"
            case .insufficientEvidence: "not enough evidence"
            case .requiresReview: "needs a review"
            case .notSupported: "Loadvian cannot clean this"
            case .awaitingValidation: "not released yet"
            case .losesData: "could not be brought back"
            case .sizeUnknown: "size unknown"
            case .recentlyUsed: "used in the last 14 days"
            case .useUnknown: "last use unknown"
            case .staleEvidence: "measurement too old"
            case .smallBenefit: "too little to gain"
            case .notNeeded: "not needed for the goal"
            }
        }

        static func content(_ c: BuildTreeSummary) -> String {
            var s = "  contains:  \(c.files) files, \(c.directories) folders, \(c.symbolicLinks) links\n"
            s += "  size:      \(size(c.logicalBytes)) logical, \(size(c.allocatedBytes)) on disk (upper bound of what is freed)\n"
            if c.hardLinkedFiles > 0 { s += "  note:      \(c.hardLinkedFiles) files have other names elsewhere; they free nothing and are not counted\n" }
            if let kept = c.kept, kept > 0 { s += "  kept:      \(kept) entries were not in the first approval or changed since; they and their folders stay\n" }
            return s
        }

        static func cachePreview(_ d: PreviewData) -> String {
            var s = (d.executionAvailable ? "Empty the download cache of \(d.folder) with the tool's own command"
                     : "What emptying the download cache of \(d.folder) would cover") + "\n  folder:    \(d.location)\n"
            if let c = d.content { s += content(c) }
            if let t = d.toolchain { s += "  run by:    \(t), on this folder only\n" }
            if let l = d.lastUsed { s += "  last download: \(Phase04CLI.Text.date(l)). When it was last read is not known\n" }
            s += "  This cannot be undone. What a project needs is downloaded again, so you need a network connection.\n"
            s += "  Do not start an install with \(d.folder) until this has finished: it can fail and would have to be repeated.\n"
            s += "  Kept: packages that are installed in projects, settings and sign-ins.\n"
            if let p = d.problem { s += "  Cannot be cleaned: \(CleanupPathProblem(rawValue: p).map(problem) ?? p)\n" }
            if d.assessment != .potentiallyEligible { s += "  Loadvian does not run it now: \(d.blockers.map(blocker).joined(separator: ", "))\n" }
            return s
        }

        static func preview(_ d: PreviewData) -> String {
            if d.packageCache == true { return cachePreview(d) }
            var s = (d.executionAvailable ? "Permanently delete the build output of \(d.folder)"
                     : "What a permanent deletion of the build output of \(d.folder) would cover") + "\n  folder:    \(d.location)\n"
            if let c = d.content { s += content(c) }
            if let t = d.toolchain { s += "  built by:  \(t) will build it again; the next build takes longer\n" }
            if d.use == .recent { s += "  in use:    this project was used in the last 14 days\n" }
            if d.use == .unknown { s += "  in use:    unknown when this project was last used\n" }
            s += "  This cannot be undone and does not use the Trash.\n"
            if d.installedService == "stopped" {
                s += "  service:   the installed Loadvian service does not run, so it runs, queues and reserves no build; it cannot start during the trial\n"
            } else if let p = d.installedService { s += "  service:   \(standstill(ProductionStandstill.Problem(rawValue: p) ?? .unknown))\n" }
            s += "  Lost for good: the products in this folder and the symbols (dSYM) of its simulator builds. Archives are not touched, and a folder\n"
            s += "                 with symbols of a device, Mac or archive build is refused.\n"
            s += "  Kept: sources, package checkouts, index, logs and test results of the project.\n"
            if let p = d.problem { s += "  Cannot be cleaned: \(CleanupPathProblem(rawValue: p).map(problem) ?? ProjectActivityProblem(rawValue: p).map(project) ?? p)\n" }
            if !d.executionAvailable { s += planningOnly }
            if d.assessment != .potentiallyEligible { s += "  Not possible now: \(d.blockers.map(blocker).joined(separator: ", "))\n" }
            return s
        }

        static func standstill(_ p: ProductionStandstill.Problem) -> String {
            switch p {
            case .running: "The installed Loadvian service is running. This trial cannot see its builds, queue and reservations. Quit Loadvian first."
            case .unknown: "It cannot be proven that the installed Loadvian service is stopped, so nothing is changed."
            }
        }

        static func leftover(_ r: CleanupJournalRecord, _ id: CleanupIdentity) -> String {
            "Permanently delete the rest of \(r.id) (\(r.directory))\n" + (id.content.map(content) ?? "") + "  This cannot be undone.\n"
        }

        static func removal(_ s: CleanupRemovalStats?) -> String {
            guard let s else { return "  removed:   unknown (the operation was interrupted)\n" }
            return "  removed:   \(s.deleted) entries, failed \(s.failed), skipped \(s.skipped)\n"
                + "  size:      \(size(s.logicalBytes)) logical, \(size(s.allocatedBytes)) on disk\n" + (s.rest.map(rest) ?? "")
        }

        static func rest(_ r: CleanupRemovalStats.Rest) -> String {
            var s = "  left over: \(r.left) files, \(size(r.leftBytes)) on disk\n"
            if r.kept > 0 { s += "  kept:      \(r.kept) files, \(size(r.keptBytes)) on disk, which the tool keeps by design\n" }
            if r.added > 0 { s += "  new:       \(r.added) files, written since the approval\n" }
            return s
        }

        static func outcome(_ o: CleanupOutcome?, _ code: String?) -> String {
            let word = switch o {
            case .deleted: "Deleted"
            case .partiallyDeleted: "Only a part was deleted"
            case .movedToTrash: "Moved to the Trash; no space is freed until you empty it"
            case .refused: "Refused; nothing was deleted"
            case .cancelled: "Cancelled; nothing was deleted"
            case .failed where code == "nothing_removed": "Nothing was removed"
            case .failed: "Failed"
            case .uncertain: "The result could not be established"
            case .preserved: "Nothing was deleted; the folder is kept in Loadvian's staging folder because a new one has its name"
            case nil: "Not finished"
            }
            return word + (code.map { " (\($0))" } ?? "")
        }

        static func guide(_ all: [GuidedCleanup]) -> String {
            "Caches of other tools. You run these commands yourself; Loadvian does not run them here.\n\n" + all.map { g in
                "\(g.name)\n" + (g.previewCommand.map { "  look first:  \($0)\n" } ?? "") + (g.command.map { "  clean:       \($0)\n" } ?? "") + "  \(g.effect)\n"
            }.joined(separator: "\n")
        }

        static func run(_ d: RunData) -> String {
            let r = d.result
            var s = outcome(r.outcome, r.errorCode ?? r.failures.first?.rawValue) + ".\n"
            if r.outcome == .deleted || r.outcome == .partiallyDeleted {
                s += removal(r.removal)
                s += "  free space: \(signed(r.observedFreeDelta))\(r.observedFreeDelta == nil ? " (could not be measured on the folder's volume)" : " observed on the whole disk, which includes everything else that happened meanwhile")\n"
            }
            if let id = r.operationID { s += "  operation: \(id)\n" }
            if r.outcome == .failed || r.outcome == .partiallyDeleted, r.operation == .cleanPackageCache {
                s += "The tool did not empty its cache. What is left is an ordinary cache that the tool goes on using.\n"
            } else if r.outcome == .partiallyDeleted, let id = r.operationID {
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
            let complete = d.unreadableRecords == 0 && d.unreadableFolders == 0
            // Never "nothing was run": an earlier version may have left no record.
            var s = d.entries.isEmpty ? (complete ? "No cleanup is recorded.\n" : "") : Render.table(["OPERATION", "STARTED", "KIND", "TARGET", "RESULT", "DELETED ON DISK", "FREE SPACE CHANGE"], d.entries.map {
                [$0.id, $0.startedAt.map(Phase04CLI.Text.date) ?? "unknown", $0.kind, $0.kind == $0.label || $0.target == $0.label ? $0.target : "\($0.label) (\($0.target))", result($0), size($0.removal?.allocatedBytes), signed($0.observedFreeDelta)]
            })
            if d.entries.contains(where: { $0.result == "result_not_recorded" }) { s += "result_not_recorded: an earlier build wrote no result, time or size. 'cleanup verify <id>' shows what is on the disk now.\n" }
            if d.entries.contains(where: { $0.result == "no_result" }) { s += "no_result: the operation still runs, or it was interrupted. See: \(SRMIdentity.cliName) cleanup recover\n" }
            if d.unreadableRecords > 0 { s += "\(d.unreadableRecords) records could not be read. This history is not complete.\n" }
            if d.unreadableFolders > 0 { s += "\(d.unreadableFolders) folders of records could not be read. This history is not complete.\n" }
            return s
        }

        static func result(_ e: OperationHistory.Entry) -> String {
            e.result + (e.code.map { " (\($0))" } ?? "") + (e.settledAt == nil ? "" : ", found out later")
        }

        static func verify(_ d: OperationVerifyData) -> String {
            var s = "\(d.operation.id) (\(d.operation.target))\n  recorded:  \(result(d.operation))\n"
            if let r = d.operation.removal { s += removal(r) }
            if let f = d.operation.observedFreeDelta { s += "  free space: \(signed(f)) observed at the time\n" }
            let state = switch d.disk.state {
            case "absent": "the folder is gone"
            case "rebuilt": "the folder is gone; there is a new one with its name"
            case "original": "the original folder is there"
            case "listed": "Xcode lists it"
            case "not_listed": "Xcode does not list it"
            default: "it could not be read"
            }
            s += "  now:       \(state)\(d.disk.leftover == true ? "; a rest is in Loadvian's staging folder" : "")\n"
            let undecided = d.operation.kind == CleanupReservationOperation.resetSimulator.rawValue ? "Nobody can tell from outside whether a simulator was erased." : "This cannot be decided."
            return s + "  \(d.disk.consistent.map { $0 ? "The Mac agrees with the record." : "The Mac does NOT agree with the record." } ?? undecided)\n"
        }

        static func verify(_ d: VerifyData) -> String {
            var s = "\(d.operation.id) (\(d.operation.folder))\n  recorded:  \(outcome(d.operation.outcome, d.operation.code))\n"
            if d.operation.outcome == .deleted || d.operation.outcome == .partiallyDeleted {
                s += removal(d.operation.removal) + "  free space: \(signed(d.operation.observedFreeDelta)) observed at the time\n"
            }
            let folder = switch d.disk.folder {
            case .absent: "the folder is gone"
            case .rebuilt: "the folder is gone; there is a new one with its name"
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

        static func project(_ p: ProjectActivityProblem) -> String {
            switch p {
            case .active: "The project was used within the last hour."
            case .changed: "The project was used since you reviewed it. Review it again."
            case .unknown: "Loadvian could not establish when the project was last used."
            }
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
            case .distributionSymbols: "It contains symbols (dSYM) of a device, Mac or archive build. They may be the only ones of a version you shipped."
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
            case .toolMissing: "The tool that owns this cache was not found, or its program is not safe to run."
            case .toolUnverified: "The command of the installed version was not checked by Loadvian."
            case .alreadyEmpty: "The cache is already empty."
            case .recentlyChanged: "Something in the cache changed within the last ten minutes. An install may be running."
            case .invalidName, .sharedCache, .rootUnavailable, .unreadable: "It could not be read safely (\(p.rawValue))."
            }
        }
    }
}
