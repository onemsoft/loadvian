import Darwin
import Foundation
import IPCKit
import LeaseKit
import SRMCore
import StateStore
import StorageKit

// M8-C (D-177–D-181): AI storage history, growth, age and the local project registry.
//
// History lives in the authoritative StateStore (schema v6). M8-F.2A (D-204): by default the CLI asks the
// running service (protocol 6), which owns that store. With `--test-namespace --state-dir` it opens an
// isolated store offline instead: it holds the state directory's instance lock (the daemon of that
// directory cannot run meanwhile), so there is never a second concurrent authority. The production store
// is never opened directly.
// Nothing here reads, moves or deletes AI provider data or registered project directories.

/// An open, exclusively held history store.
final class AIHistorySession {
    let store: StateStore
    private let lock: InstanceLock

    private init(store: StateStore, lock: InstanceLock) {
        self.store = store
        self.lock = lock
    }

    func close() {
        store.close()
        lock.release()
    }

    static let productionRefusal = "AI storage history uses the authoritative store; in this development build it is "
        + "available only in an isolated test namespace (--test-namespace --state-dir <dir>). The production store "
        + "is never opened or migrated (D-177)."

    static func open(testNamespace: Bool, stateDirectory: String?, now: Date) -> Result<AIHistorySession, DiagnosticError> {
        guard testNamespace else { return .failure(DiagnosticError(code: .operationDisabled, message: productionRefusal)) }
        guard let dir = stateDirectory, dir.hasPrefix("/") else {
            return .failure(DiagnosticError(code: .usage, message: "--test-namespace requires an absolute --state-dir"))
        }
        do throws(NamespaceIsolation.Rejection) {
            try NamespaceIsolation.validateTest(stateDirectory: dir, runtimeDirectory: nil, production: .system)
        } catch {
            return .failure(DiagnosticError(code: .operationDisabled, message: error.description))
        }
        do { try SecureDirectory.ensure(dir, create: true) } catch {
            return .failure(DiagnosticError(code: .permissionDenied, message: "state directory rejected: \(error)"))
        }
        let lock: InstanceLock
        do { lock = try InstanceLock.acquire(path: dir + "/" + SRMPaths.lockFileName) } catch {
            return .failure(DiagnosticError(code: .operationDisabled,
                                            message: "the daemon of this state directory is running (instance lock held); "
                                                + "history is accessed offline only. Nothing was changed."))
        }
        switch StateStore.open(path: dir + "/" + SRMPaths.databaseFileName, namespaceKind: .test, now: now) {
        case .ready(let s):
            return .success(AIHistorySession(store: s, lock: lock))
        case .recovery(let s, let reason, _):
            s.close()
            lock.release()
            return .failure(DiagnosticError(code: .operationDisabled,
                                            message: "the store is in recovery (\(reason.rawValue)); history is not written"))
        case .unavailable(let reason, let detail):
            lock.release()
            return .failure(DiagnosticError(code: .measurementUnavailable,
                                            message: "store unavailable (\(reason.rawValue)): "
                                                + DiagnosticSanitizer(maxCharacters: 160).sanitize(detail)))
        case .refused(let f):
            lock.release()
            return .failure(DiagnosticError(code: .operationDisabled, message: "store refused: \(f.code.rawValue)"))
        }
    }

    /// Registered projects with a fresh `lstat` of each root (never traversed).
    func registeredProjects() throws -> [AIRegisteredProject] {
        try store.aiProjects().compactMap { r in
            guard let root = r.rootPath else { return nil }
            return AIRegisteredProject(id: r.id, displayName: r.displayName,
                                       provider: r.provider.flatMap(AIProviderFamily.init(rawValue:)),
                                       registeredAt: r.registeredAt, rootPath: root,
                                       rootAvailability: AIProjectRootAvailability.observe(root))
        }
    }

    static func payloadEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    static func payloadDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }

    /// Saves the family snapshots of one report (one transaction, bounded retention).
    func save(_ snapshots: [AIFamilySnapshot], now: Date) throws -> (ids: [String], pruned: Int) {
        let encoder = Self.payloadEncoder()
        var records: [AIStorageSnapshotRecord] = []
        for s in snapshots {
            let payload = String(decoding: try encoder.encode(s), as: UTF8.self)
            records.append(AIStorageSnapshotRecord(
                id: LeaseIdentifiers.generate(prefix: "ais_"), scanId: s.scanID, family: s.family.rawValue,
                complete: s.isComplete, startedAt: s.startedAt, completedAt: s.completedAt,
                methodologyVersion: s.methodologyVersion, catalogRevision: s.catalogRevision,
                comparabilityKey: s.comparabilityKey, payload: payload))
        }
        let pruned = try store.saveAISnapshots(records, now: now)
        return (records.map(\.id), pruned)
    }

    /// Decoded snapshots, newest first. Undecodable payloads are skipped and counted.
    func snapshots(family: AIProviderFamily?) throws -> (snapshots: [AIFamilySnapshot], undecodable: Int) {
        let limit = 300
        let decoder = Self.payloadDecoder()
        var out: [AIFamilySnapshot] = []
        var bad = 0
        for r in try store.aiSnapshots(family: family?.rawValue, limit: limit) {
            if let s = try? decoder.decode(AIFamilySnapshot.self, from: Data(r.payload.utf8)),
               s.payloadVersion == AIFamilySnapshot.currentPayloadVersion {
                out.append(s)
            } else {
                bad += 1
            }
        }
        return (out, bad)
    }
}

public enum AIHistoryCLI {
    static let commands: Set<String> = ["history", "growth", "age", "projects"]
    static let valueFlags: Set<String> = ["--provider", "--state-dir", "--socket", "--window", "--limit", "--name", "--root", "--id",
                                          "--max-duration", "--max-entries", "--category", "--interval", "--count",
                                          "--duration"]

    static func words(_ arguments: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            if valueFlags.contains(a) { i += 2; continue }
            if !a.hasPrefix("-") { out.append(a) }
            i += 1
        }
        return out
    }

    public static func handles(_ arguments: [String]) -> Bool {
        let w = words(arguments)
        return w.count >= 3 && w[0] == "storage" && w[1] == "ai" && commands.contains(w[2])
    }

    struct Parsed {
        var command = ""
        var json = false
        var providers: [AIProviderFamily] = []
        var testNamespace = false
        var stateDir: String?
        var socket: String?
        var window: Int?
        var limit: Int?
        var name: String?
        var root: String?
        var id: String?
        var confirm = false
    }

    static func parse(_ arguments: [String]) -> Result<Parsed, DiagnosticError> {
        var p = Parsed()
        var words: [String] = []
        var i = 0
        func usage(_ m: String) -> Result<Parsed, DiagnosticError> { .failure(DiagnosticError(code: .usage, message: m)) }
        func value(_ name: String) -> String? {
            guard i + 1 < arguments.count else { return nil }
            i += 1
            return arguments[i]
        }
        var given: Set<String> = []
        while i < arguments.count {
            let a = arguments[i]
            switch a {
            case "--json": p.json = true
            case "--test-namespace": p.testNamespace = true
            case "--confirm": p.confirm = true; given.insert("confirm")
            case "--provider":
                guard let v = value(a), let f = AIProviderFamily(rawValue: v) else {
                    return usage("--provider must be claude, codex or cursor")
                }
                p.providers.append(f); given.insert("provider")
            case "--state-dir":
                guard let v = value(a) else { return usage("--state-dir needs a value") }
                p.stateDir = v
            case "--socket":
                guard let v = value(a), v.hasPrefix("/") else { return usage("--socket needs an absolute path") }
                p.socket = v
            case "--window":
                guard let v = value(a), let n = Int(v), [7, 30].contains(n) else { return usage("--window must be 7 or 30") }
                p.window = n; given.insert("window")
            case "--limit":
                guard let v = value(a), let n = Int(v), (1...300).contains(n) else { return usage("--limit must be 1-300") }
                p.limit = n; given.insert("limit")
            case "--name":
                guard let v = value(a) else { return usage("--name needs a value") }
                p.name = v; given.insert("name")
            case "--root":
                guard let v = value(a) else { return usage("--root needs a value") }
                p.root = v; given.insert("root")
            case "--id":
                guard let v = value(a) else { return usage("--id needs a value") }
                p.id = v; given.insert("id")
            default:
                if a.hasPrefix("-") { return usage("unknown option '\(DiagnosticSanitizer(maxCharacters: 40).sanitize(a))'") }
                words.append(a)
            }
            i += 1
        }
        let allowed: Set<String>
        switch words {
        case ["storage", "ai", "history"]: p.command = "history"; allowed = ["provider", "limit"]
        case ["storage", "ai", "history", "reset"]: p.command = "history reset"; allowed = ["confirm"]
        case ["storage", "ai", "growth"]: p.command = "growth"; allowed = ["provider", "window"]
        case ["storage", "ai", "age"]: p.command = "age"; allowed = ["provider"]
        case ["storage", "ai", "projects", "list"]: p.command = "projects list"; allowed = []
        case ["storage", "ai", "projects", "register"]: p.command = "projects register"; allowed = ["name", "root", "provider"]
        case ["storage", "ai", "projects", "unregister"]: p.command = "projects unregister"; allowed = ["id"]
        default:
            return usage("unknown command '\(DiagnosticSanitizer(maxCharacters: 80).sanitize(words.joined(separator: " ")))'")
        }
        if let bad = given.subtracting(allowed).sorted().first {
            return usage("--\(bad) is not valid for 'storage ai \(p.command)'")
        }
        if p.command == "projects register" {
            if p.name == nil || p.root == nil { return usage("projects register needs --name and --root") }
            if p.providers.count > 1 { return usage("projects register takes at most one --provider") }
        }
        if p.command == "projects unregister", p.id == nil { return usage("projects unregister needs --id") }
        return .success(p)
    }

    public static func run(_ arguments: [String], _ deps: CLIDependencies) -> CLIOutput {
        let p: Parsed
        switch parse(arguments) {
        case .success(let x): p = x
        case .failure(let e):
            return CLIOutput(exitCode: .usage, stderr: Render.errorLine(e) + "Run '\(SRMIdentity.cliName) --help' for usage.\n")
        }
        let name = "storage ai " + p.command
        let now = deps.clock.now().wallClock
        if p.socket != nil, p.testNamespace || p.stateDir != nil {
            return fail(name, p, deps, DiagnosticError(code: .usage, message: "--socket cannot be combined with --test-namespace/--state-dir"))
        }
        if p.command == "history reset", !p.confirm {
            return fail(name, p, deps, DiagnosticError(code: .usage, message: resetNotice(savedMeasurements(p, deps, now: now))))
        }
        let session: any AIHistoryAccess
        switch AIHistoryAccessFactory.open(testNamespace: p.testNamespace, stateDirectory: p.stateDir,
                                           socketPath: p.socket ?? deps.socketPath(), now: now) {
        case .success(let s): session = s
        case .failure(let e): return fail(name, p, deps, e)
        }
        defer { session.close() }
        do {
            switch p.command {
            case "history": return try history(name, p, deps, session)
            case "history reset":
                let n = try session.reset()
                struct D: Encodable { let deletedSnapshots: Int; let providerDataTouched: Bool }
                return emit(name, p, deps, D(deletedSnapshots: n, providerDataTouched: false), []) {
                    "Deleted \(n) saved Loadvian measurement(s). Chats, projects and the data of the AI tools were not touched.\n"
                }
            case "growth": return try growth(name, p, deps, session)
            case "age": return try age(name, p, deps, session)
            case "projects list": return try projectsList(name, p, deps, session)
            case "projects register": return try register(name, p, deps, session, now: now)
            case "projects unregister":
                let r = try session.unregister(id: p.id ?? "", now: now)
                struct D: Encodable { let projectID: String; let state: String; let filesTouched: Bool }
                return emit(name, p, deps, D(projectID: r.id, state: r.state, filesTouched: false), []) {
                    "Unregistered \(r.id) (\(r.displayName)). No project or provider files were touched.\n"
                }
            default: return fail(name, p, deps, DiagnosticError(code: .usage, message: "unknown command"))
            }
        } catch let e as AIHistoryStoreError {
            return fail(name, p, deps, DiagnosticError(code: .usage, message: e.description))
        } catch let e as DiagnosticError {
            return fail(name, p, deps, e)
        } catch {
            return fail(name, p, deps, DiagnosticError(code: .internalError, message: "history store operation failed"))
        }
    }

    /// S-2220: what a reset deletes and what it does not, before anything is deleted.
    static func resetNotice(_ saved: Int?) -> String {
        "nothing was deleted. This would delete \(saved.map { "\($0)" } ?? "an unknown number of") saved Loadvian measurement(s) and cannot be undone. "
            + "Chats, projects, project registrations and the data of Claude, Codex and Cursor are not deleted. Pass --confirm to delete the measurements"
    }

    /// Nil when the history cannot be read; never shown as zero.
    private static func savedMeasurements(_ p: Parsed, _ deps: CLIDependencies, now: Date) -> Int? {
        guard case .success(let s) = AIHistoryAccessFactory.open(testNamespace: p.testNamespace, stateDirectory: p.stateDir,
                                                                 socketPath: p.socket ?? deps.socketPath(), now: now) else { return nil }
        defer { s.close() }
        guard let r = try? s.snapshots(family: nil) else { return nil }
        return r.snapshots.count + r.undecodable
    }

    // MARK: Commands

    static func families(_ p: Parsed) -> [AIProviderFamily] {
        p.providers.isEmpty ? AIProviderFamily.allCases : Array(Set(p.providers)).sorted()
    }

    struct HistoryRow: Encodable {
        let scanID: String
        let family: AIProviderFamily
        let startedAt: Date
        let completedAt: Date
        let complete: Bool
        let measurementValidity: String
        let completenessReasons: [String]
        let comparabilityKey: String
        let catalogRevision: String
        let methodologyVersion: Int
        let variants: [AIVariantObservation]
        let allocatedBytes: UInt64?
        let logicalBytes: UInt64?
        let files: Int
    }

    static func history(_ name: String, _ p: Parsed, _ deps: CLIDependencies, _ s: any AIHistoryAccess) throws -> CLIOutput {
        var rows: [HistoryRow] = []
        var events: [AIVersionEvent] = []
        var bad = 0
        for f in families(p) {
            let (snaps, b) = try s.snapshots(family: f)
            bad += b
            events += AIVersionTracker.events(snaps)
            rows += snaps.prefix(p.limit ?? 50).map {
                HistoryRow(scanID: $0.scanID, family: $0.family, startedAt: $0.startedAt, completedAt: $0.completedAt,
                           complete: $0.isComplete, measurementValidity: $0.measurementValidity,
                           completenessReasons: $0.completeness.reasons, comparabilityKey: $0.comparabilityKey,
                           catalogRevision: $0.catalogRevision, methodologyVersion: $0.methodologyVersion,
                           variants: $0.variants, allocatedBytes: $0.measurement.allocatedBytes,
                           logicalBytes: $0.measurement.logicalBytes, files: $0.measurement.files)
            }
        }
        rows.sort { ($0.completedAt, $0.family) > ($1.completedAt, $1.family) }
        struct D: Encodable {
            let snapshots: [HistoryRow]
            let versionEvents: [AIVersionEvent]
            let retention: String
            let undecodableSnapshots: Int
            let measurementOrigin: AIHistoryMeasurementOrigin
        }
        let errors = bad > 0 ? [DiagnosticError(code: .partialData, message: "\(bad) snapshot(s) could not be decoded")] : []
        return emit(name, p, deps, D(snapshots: rows, versionEvents: events,
                                     retention: "90 complete + 10 partial snapshots per provider family",
                                     undecodableSnapshots: bad,
                                     measurementOrigin: AIHistoryMeasurementOrigin(s.provenance)), errors) {
            var out = "AI storage history (aggregate measurements; saved only by 'storage ai scan --save')\n"
            out += Render.table(["COMPLETED", "FAMILY", "STATUS", "ALLOCATED", "FILES", "VERSIONS", "KEY"], rows.map { r in
                [ISO8601DateFormatter().string(from: r.completedAt), r.family.rawValue, r.measurementValidity,
                 Render.decimalBytes(r.allocatedBytes), "\(r.files)",
                 r.variants.filter { $0.status != .notInstalled }.map { "\($0.variant.rawValue) \($0.versions.joined(separator: ","))" }
                    .joined(separator: "; "), String(r.comparabilityKey.prefix(8))]
            })
            if !events.isEmpty {
                out += "\nProvider changes\n" + Render.table(["AT", "FAMILY", "EVENT", "VARIANT", "FROM", "TO"], events.map { e in
                    [ISO8601DateFormatter().string(from: e.at), e.family.rawValue, e.kind.rawValue, e.variant?.rawValue ?? "-",
                     e.from.joined(separator: ","), e.to.joined(separator: ",")]
                })
            }
            return out
        }
    }

    static func growth(_ name: String, _ p: Parsed, _ deps: CLIDependencies, _ s: any AIHistoryAccess) throws -> CLIOutput {
        var results: [AIGrowthResult] = []
        for f in families(p) {
            results.append(AIGrowthAnalyzer.growth(family: f, snapshots: try s.snapshots(family: f).snapshots, windowDays: p.window))
        }
        struct D: Encodable { let growth: [AIGrowthResult]; let measurementOrigin: AIHistoryMeasurementOrigin }
        return emit(name, p, deps, D(growth: results, measurementOrigin: AIHistoryMeasurementOrigin(s.provenance)), []) {
            var out = ""
            for r in results {
                let dates = [r.baselineAt, r.currentAt].map { $0.map { ISO8601DateFormatter().string(from: $0) } ?? "-" }
                out += "\(r.family.label): \(r.status.rawValue) (baseline \(dates[0]), current \(dates[1]))"
                if !r.reasons.isEmpty { out += " reasons: " + r.reasons.map(\.rawValue).joined(separator: ", ") }
                if let d = r.detail { out += " - " + d }
                out += "\n"
                if r.status == .comparable {
                    out += Render.table(["SCOPE", "ALLOCATED Δ", "LOGICAL Δ", "% ALLOCATED"], r.scopes.map { g in
                        [g.scope, g.allocated.deltaBytes.map(signed) ?? "unavailable", g.logical.deltaBytes.map(signed) ?? "unavailable",
                         g.allocated.percent.map { String(format: "%+.1f%%", $0) } ?? (g.allocated.percentUnavailableReason ?? "-")]
                    })
                }
            }
            return out + "Allocated-byte changes are not verified reclaimed or consumed physical storage.\n"
        }
    }

    static func signed(_ v: Int64) -> String {
        (v < 0 ? "-" : "+") + Render.decimalBytes(v.magnitude)
    }

    static func age(_ name: String, _ p: Parsed, _ deps: CLIDependencies, _ s: any AIHistoryAccess) throws -> CLIOutput {
        struct FamilyAge: Encodable {
            let family: AIProviderFamily
            let scanID: String?
            let completedAt: Date?
            let measurementValidity: String
            let age: AIAgeDistribution?
            let categories: [AICategorySnapshot]
        }
        var out: [FamilyAge] = []
        for f in families(p) {
            let snaps = try s.snapshots(family: f).snapshots
            // Prefer the newest complete snapshot; a newer partial one is never shown in its place.
            if let snap = snaps.first(where: \.isComplete) ?? snaps.first {
                out.append(FamilyAge(family: f, scanID: snap.scanID, completedAt: snap.completedAt,
                                     measurementValidity: snap.measurementValidity, age: snap.age,
                                     categories: snap.categories))
            } else {
                out.append(FamilyAge(family: f, scanID: nil, completedAt: nil, measurementValidity: "no_snapshot",
                                     age: nil, categories: []))
            }
        }
        struct D: Encodable {
            let families: [FamilyAge]; let basis: String; let disposition: String
            let measurementOrigin: AIHistoryMeasurementOrigin
        }
        return emit(name, p, deps, D(families: out, basis: "modification-time (not last use, not access time)",
                                     disposition: "protected", measurementOrigin: AIHistoryMeasurementOrigin(s.provenance)), []) {
            var text = "Modification age of AI provider files (all protected; age is not last use)\n"
            for f in out {
                text += "\n\(f.family.label): \(f.measurementValidity)"
                if let d = f.completedAt { text += " (scan \(ISO8601DateFormatter().string(from: d)))" }
                text += "\n"
                if let a = f.age {
                    text += Render.table(["AGE", "FILES", "ALLOCATED", "LOGICAL"], a.buckets.map {
                        [$0.bucket.rawValue, "\($0.files)", Render.decimalBytes($0.allocatedBytes), Render.decimalBytes($0.logicalBytes)]
                    })
                }
            }
            return text
        }
    }

    struct ProjectRow: Encodable {
        let projectID: String
        let displayName: String
        let provider: AIProviderFamily?
        let registeredAt: Date
        let rootAvailability: AIProjectRootAvailability
        let attribution: AIAttributionState
        let allocatedBytes: UInt64
        let families: [AIProviderFamily]
        let newestModification: ModificationAgeBucket?
        let observations: [AIWorkspaceObservation]
        let confidenceLimitation: String?
        let basedOnSnapshots: [String]
    }

    static func projectsList(_ name: String, _ p: Parsed, _ deps: CLIDependencies, _ s: any AIHistoryAccess) throws -> CLIOutput {
        let projects = try s.registeredProjects()
        // The newest complete snapshot of each family that evaluated attribution with the current registry.
        let fingerprint = AIAttributionEngine.registryFingerprint(projects)
        var latest: [AIFamilySnapshot] = []
        for f in AIProviderFamily.allCases {
            if let snap = try s.snapshots(family: f).snapshots.first(where: {
                $0.isComplete && $0.attribution?.evaluated == true && $0.attribution?.registryFingerprint == fingerprint
            }) { latest.append(snap) }
        }
        let range = AIAttributionEngine.defaultInactivityRangeDays
        let rows = projects.map { proj -> ProjectRow in
            var amount = AIAttributionAmount()
            var fams: [AIProviderFamily] = []
            var newest: ModificationAgeBucket?
            for snap in latest {
                guard let ps = snap.attribution?.projects.first(where: { $0.projectID == proj.id }) else { continue }
                amount.allocatedBytes = amount.allocatedBytes.addingReportingOverflow(ps.amount.allocatedBytes).partialValue
                fams.append(snap.family)
                if let b = ps.newestModification, b != .unknown { newest = min(newest ?? b, b) }
            }
            var obs: [AIWorkspaceObservation] = []
            if proj.rootAvailability != .available { obs.append(.rootUnavailable) }
            switch newest {
            case nil: obs.append(.unknownActivity)
            case .days0to7?, .days8to30?: obs.append(.recentlyModified)
            case .days181to365?, .over365?:
                obs.append(.notModifiedWithinRange)
                if proj.rootAvailability != .available { obs.append(.possibleHistoricalWorkspace) }
            default: break
            }
            return ProjectRow(projectID: proj.id, displayName: proj.displayName, provider: proj.provider,
                              registeredAt: proj.registeredAt, rootAvailability: proj.rootAvailability,
                              attribution: fams.isEmpty ? .unattributed : .probable, allocatedBytes: amount.allocatedBytes,
                              families: fams, newestModification: newest, observations: obs,
                              confidenceLimitation: fams.isEmpty ? nil
                                : "lossy directory-name encoding; another (unregistered) directory can produce the same name",
                              basedOnSnapshots: latest.map(\.scanID))
        }
        struct D: Encodable {
            let projects: [ProjectRow]
            let inactivityRangeDays: Int
            let verifiedAttribution: String
            let paths: String
        }
        return emit(name, p, deps, D(projects: rows, inactivityRangeDays: range,
                                     verifiedAttribution: "unsupported (Q-055); probable at most",
                                     paths: "registered roots are stored locally and never reported"), []) {
            "Registered projects (identity association only; roots are never traversed or reported)\n"
                + Render.table(["ID", "NAME", "ROOT", "ATTRIBUTION", "ALLOCATED", "NEWEST MODIFICATION", "OBSERVATIONS"], rows.map { r in
                    [r.projectID, r.displayName, r.rootAvailability.rawValue, r.attribution.rawValue,
                     r.families.isEmpty ? "-" : Render.decimalBytes(r.allocatedBytes), r.newestModification?.rawValue ?? "-",
                     r.observations.map(\.rawValue).joined(separator: ",")]
                })
        }
    }

    static func register(_ name: String, _ p: Parsed, _ deps: CLIDependencies, _ s: any AIHistoryAccess, now: Date) throws -> CLIOutput {
        // lstat/realpath of the root only: the directory is never listed, read or modified.
        let r = try s.register(name: p.name ?? "", root: p.root ?? "", provider: p.providers.first, now: now)
        struct D: Encodable {
            let projectID: String
            let displayName: String
            let provider: String?
            let note: String
        }
        let note = "Registration associates an identity only; it does not authorize traversal, cleanup or provider-content reads."
        return emit(name, p, deps, D(projectID: r.id, displayName: r.displayName, provider: r.provider, note: note), []) {
            "Registered \(r.id) (\(r.displayName)). \(note)\n"
        }
    }

    // MARK: Output

    static func emit<P: Encodable>(_ command: String, _ p: Parsed, _ deps: CLIDependencies, _ data: P,
                                   _ errors: [DiagnosticError], text: () -> String) -> CLIOutput {
        let exit: ExitCode = errors.isEmpty ? .success : .partial
        if p.json {
            let env = Envelope(command: command, generatedAt: deps.clock.now().wallClock, ok: errors.isEmpty, data: data,
                               errors: errors)
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: errors.map(Render.errorLine).joined())
        }
        return CLIOutput(exitCode: exit, stdout: text(), stderr: errors.map(Render.errorLine).joined())
    }

    static func fail(_ command: String, _ p: Parsed, _ deps: CLIDependencies, _ e: DiagnosticError) -> CLIOutput {
        let exit = ExitCode.forDiagnostic(e.code)
        if p.json {
            let env = Envelope<String>(command: command, generatedAt: deps.clock.now().wallClock, ok: false, data: nil, errors: [e])
            return CLIOutput(exitCode: exit, stdout: Render.json(env), stderr: Render.errorLine(e))
        }
        return CLIOutput(exitCode: exit, stderr: Render.errorLine(e))
    }
}
