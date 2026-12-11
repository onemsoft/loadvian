import Foundation
import SRMCore
import StateStore
import StorageKit

// M8-B: `loadvian storage ai providers|scan` (read-only, metadata-only; D-167–D-170).
extension SRMCommandLine {
    static func aiFamilies(_ o: Options) -> Set<AIProviderFamily> {
        Set(o.providers.compactMap(AIProviderFamily.init(rawValue:)))
    }

    /// Discovery, override evaluation and root resolution shared by both commands (no traversal).
    static func aiContext(_ env: StorageEnvironment, families: Set<AIProviderFamily>, now: Date)
        -> (discoveries: [AIVariantDiscovery], overrides: [String: AIEnvironmentOverride], roots: [AIResolvedRoot]) {
        let home = env.resolver.homeDirectory
        let discovery = AIProviderDiscovery(homeDirectory: home, applicationDirectories: env.applicationDirectories,
                                            standaloneCodexLocations: env.standaloneCodexLocations)
        let wanted = families.isEmpty ? Set(AIProviderFamily.allCases) : families
        let discoveries = discovery.discover(at: now).filter { wanted.contains($0.family) }
        var overrides: [String: AIEnvironmentOverride] = [:]
        for spec in AIRootCatalog.all {
            guard let variable = spec.overrideVariable, overrides[variable] == nil, spec.kind == .directory else { continue }
            overrides[variable] = AIRootPolicy.evaluateOverride(variable: variable, value: env.environmentVariable(variable),
                                                                defaultRelativePath: spec.homeRelativePath,
                                                                homeDirectory: home)
        }
        let roots = AIRootPolicy.resolve(AIRootCatalog.roots(for: wanted), homeDirectory: home)
        return (discoveries, overrides, roots)
    }

    static func storageAIProviders(_ inv: Invocation, _ deps: CLIDependencies) -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage ai providers", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let now = deps.clock.now().wallClock
        let ctx = aiContext(env, families: aiFamilies(inv.options), now: now)
        let report = AIStorageReportBuilder.build(.init(
            now: now, families: aiFamilies(inv.options), discoveries: ctx.discoveries, overrides: ctx.overrides,
            roots: ctx.roots, scans: nil, refusal: "not requested", budget: budget(inv.options)))
        struct Data: Encodable {
            let providers: [AIProviderReport]
            let roots: [AIRootReport]
            let cleanup: AICleanupStatus
        }
        return output("storage ai providers", inv, deps,
                      data: Data(providers: report.providers, roots: report.roots, cleanup: report.cleanup), errors: []) {
            Render.aiProviders(report) + "\n" + Render.aiRoots(report)
        }
    }

    static func storageAIScan(_ inv: Invocation, _ deps: CLIDependencies) async -> CLIOutput {
        let env: StorageEnvironment
        switch storageEnvironment("storage ai scan", inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let families = aiFamilies(inv.options)
        let now = deps.clock.now().wallClock
        // M8-C (D-177), M8-F.2A (D-204): history is reached only when asked for (`--save`), before the scan (fail
        // fast). By default through the running service (protocol 6); with `--test-namespace --state-dir` an
        // isolated store held offline until the snapshots are saved. Without `--save` nothing is written anywhere.
        var session: (any AIHistoryAccess)?
        if inv.options.save || inv.options.testNamespace || inv.options.stateDir != nil {
            guard inv.options.save else {
                return failure("storage ai scan", DiagnosticError(code: .usage,
                                                                  message: "--test-namespace/--state-dir are used with --save"),
                               inv, deps)
            }
            switch AIHistoryAccessFactory.open(testNamespace: inv.options.testNamespace, stateDirectory: inv.options.stateDir,
                                               socketPath: deps.socketPath(), now: now) {
            case .success(let s): session = s
            case .failure(let e): return failure("storage ai scan", e, inv, deps)
            }
        }
        defer { session?.close() }
        let projects: [AIRegisteredProject]?
        do { projects = try session?.registeredProjects() } catch {
            return failure("storage ai scan", DiagnosticError(code: .internalError, message: "project registry unreadable"), inv, deps)
        }
        let ctx = aiContext(env, families: families, now: now)
        let b = budget(inv.options)
        let scanner = AIStorageInventoryScanner(pressure: env.pressure, monotonicNanoseconds: env.monotonicNanoseconds)
        let throttle = inv.json ? nil : ProgressThrottle(write: env.progress, clock: env.monotonicNanoseconds)
        let progress: (@Sendable (ScanProgress) -> Void)?
        if let throttle { progress = { throttle.report($0) } } else { progress = nil }
        let scans: [AIRootScan]
        do {
            // One fixed age reference per scan (scan start), collected in the same traversal (D-179).
            scans = try await scanner.scan(ctx.roots, budget: b, progress: progress, ageReference: now)
        } catch {
            return failure("storage ai scan", error, inv, deps)
        }
        let completedAt = max(deps.clock.now().wallClock, now)
        let excluded = await scanner.excludedNestedEntries
        let tableFull = await scanner.hardLinkTableFull
        var report = AIStorageReportBuilder.build(AIStorageReportBuilder.Input(
            now: now, families: families, discoveries: ctx.discoveries, overrides: ctx.overrides, roots: ctx.roots,
            scans: scans, refusal: nil, budget: b, excludedNestedEntries: excluded, hardLinkTableFull: tableFull,
            ageReference: now, projects: projects))
        var errors: [DiagnosticError] = []
        if report.totals.measurement.completeness.status != ScanCompleteness.Status.complete {
            errors.append(DiagnosticError(code: .partialData,
                                          message: "AI storage inventory is partial: "
                                            + report.totals.measurement.completeness.reasons.joined(separator: ", ")))
        }
        if let session {
            let snaps = AISnapshotBuilder.snapshots(from: report, scanID: LeaseIdentifiersCLI.scanID(), startedAt: now,
                                                    completedAt: completedAt, privateMeasured: b.measurePrivateSize)
            do {
                let (ids, pruned) = try session.save(snaps, now: completedAt)
                let partial = snaps.filter { !$0.isComplete }.map(\.family.rawValue)
                report.history = AIHistorySaveStatus(
                    saved: true, snapshotIDs: ids, prunedSnapshots: pruned,
                    detail: partial.isEmpty ? "aggregate snapshots saved"
                        : "saved; partial families kept apart and never used as growth baselines: " + partial.joined(separator: ", "))
            } catch {
                report.history = AIHistorySaveStatus(saved: false, snapshotIDs: [], prunedSnapshots: 0,
                                                     detail: "not saved: " + ((error as? AIHistoryStoreError)?.description
                                                        ?? (error as? DiagnosticError)?.message ?? "store error"))
                errors.append(DiagnosticError(code: .partialData, message: "history was not saved"))
            }
        } else {
            report.history = AIHistorySaveStatus(saved: false, snapshotIDs: [], prunedSnapshots: 0,
                                                 detail: "not requested (storage ai scan --save)")
        }
        let final = report
        return output("storage ai scan", inv, deps, data: final, errors: errors) {
            Render.aiProviders(final) + "\n" + Render.aiScan(final)
        }
    }
}

enum LeaseIdentifiersCLI {
    static func scanID() -> String { "scan_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(20) }
}

extension Render {
    static func aiBytes(_ m: Measured<UInt64>) -> String {
        if let v = m.value { return decimalBytes(v) }
        return m.validity == .skipped ? "not measured" : "unavailable"
    }

    static func aiProviders(_ r: AIStorageReport) -> String {
        var rows: [[String]] = []
        for p in r.providers {
            let d = p.discovery
            let versions = d.installations.map { i -> String in
                var s = (i.version ?? "unknown") + " (\(i.kind.rawValue))"
                if !i.embeddedRuntimeVersions.isEmpty { s += " runtimes " + i.embeddedRuntimeVersions.joined(separator: ", ") }
                return s
            }.joined(separator: "; ")
            let c = p.compatibility
            rows.append([d.variant.label, d.status.rawValue, versions.isEmpty ? "-" : versions,
                         c.status(.metadataInventory).rawValue, c.status(.artifactClassification).rawValue,
                         p.assumedConfiguration])
        }
        return "AI tools (attribution and cleanup planning: unsupported)\n"
            + table(["VARIANT", "STATUS", "VERSIONS", "INVENTORY", "CLASSIFICATION", "ASSUMED CONFIG"], rows)
            + "ASSUMED CONFIG reflects only Loadvian's own environment; running providers' storage locations are not verified.\n"
    }

    static func aiRoots(_ r: AIStorageReport) -> String {
        let rows = r.roots.map { root in
            [root.id, root.resolution.rawValue, root.shared ? "shared" : "-", root.authorizedOperations.map(\.rawValue).joined(separator: ",")]
        }
        return "Roots (fixed locations; metadata inventory only)\n" + table(["ROOT", "RESOLUTION", "SHARED", "AUTHORIZED"], rows)
    }

    static func aiScan(_ r: AIStorageReport) -> String {
        var out = ""
        let s = r.scan
        out += "Scan: \(s.completeness.status.rawValue)"
        if !s.completeness.reasons.isEmpty { out += " (" + s.completeness.reasons.joined(separator: ", ") + ")" }
        out += ", \(s.entries) entries"
        if let d = s.durationSeconds { out += ", " + String(format: "%.1f s", d) }
        out += ", budget \(Int(s.maxDurationSeconds)) s / \(s.maxEntries) entries\n\n"
        var fam: [[String]] = r.families.map { t in
            [t.family?.label ?? "-", aiBytes(t.measurement.allocatedBytes), aiBytes(t.measurement.logicalBytes),
             aiBytes(t.measurement.privateBytes), "\(t.measurement.stats.files)", aiBytes(t.protectedAllocatedBytes),
             aiBytes(t.unknownAllocatedBytes), t.measurement.completeness.status.rawValue]
        }
        let t = r.totals
        fam.append(["Total", aiBytes(t.measurement.allocatedBytes), aiBytes(t.measurement.logicalBytes),
                    aiBytes(t.measurement.privateBytes), "\(t.measurement.stats.files)", aiBytes(t.protectedAllocatedBytes),
                    aiBytes(t.unknownAllocatedBytes), t.measurement.completeness.status.rawValue])
        out += table(["FAMILY", "ALLOCATED", "LOGICAL", "PRIVATE", "FILES", "PROTECTED", "UNKNOWN (PX)", "STATUS"], fam)
        out += "\nCategories (all protected)\n"
        let cats = r.categories.map { c in
            [c.family.label, c.artifactClass.rawValue, c.id, aiBytes(c.measurement.allocatedBytes), "\(c.measurement.stats.files)",
             c.evidence.rawValue, c.measurement.completeness.status.rawValue]
        }
        out += table(["FAMILY", "CLASS", "CATEGORY", "ALLOCATED", "FILES", "EVIDENCE", "STATUS"], cats)
        if let age = r.totals.age {
            out += "\nModification age (regular files; not last use; all protected)\n"
            out += table(["AGE", "FILES", "ALLOCATED"], age.buckets.map { [$0.bucket.rawValue, "\($0.files)", decimalBytes($0.allocatedBytes)] })
        }
        if let a = r.attribution {
            out += "\nAttribution (\(a.evaluated ? "\(a.registeredProjects) registered project(s)" : "no project registry loaded"); "
                + "verified attribution unsupported)\n"
            var rows: [[String]] = []
            for f in a.families {
                for st in f.states where st.amount.entries > 0 || st.roots > 0 {
                    rows.append([f.family.label, st.state.rawValue, decimalBytes(st.amount.allocatedBytes), "\(st.amount.files)",
                                 st.reasons.joined(separator: ",")])
                }
            }
            out += table(["FAMILY", "STATE", "ALLOCATED", "FILES", "REASONS"], rows)
        }
        if let h = r.history { out += "\nHistory: " + (h.saved ? "saved" : "not saved") + " - " + h.detail + "\n" }
        out += "\nCleanup: \(r.cleanup.capability) (\(r.cleanup.evaluation)); candidate bytes: not evaluated\n"
        out += "Allocated bytes count APFS clones per reference and are not reclaimable space. A complete traversal of\n"
            + "the known roots does not prove that every provider storage location is known.\n"
        return out
    }
}
