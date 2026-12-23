import Foundation
import SRMCLI
import SRMCore
import StorageKit

// M12 (D-269, D-270): what an agent may read about recommendations, AI tool storage and optimization. Everything comes
// from the engines that the app and the CLI use. The tools select fields one by one: no path, no file or directory name,
// and nothing that could be handed to an execution. No tool here takes a path, a budget or an approval.

/// The last AI storage scan of this server process: "storage" and "cleanup" are two views of one measurement.
actor AIScanCache {
    static let lifetimeSeconds: TimeInterval = 600
    private var last: AIWorkspaceScanResult?

    func result(now: Date) -> AIWorkspaceScanResult? {
        guard let last, now >= last.completedAt, now.timeIntervalSince(last.completedAt) < Self.lifetimeSeconds else { return nil }
        return last
    }

    func store(_ r: AIWorkspaceScanResult) { last = r }
}

extension Toolbox {
    enum AIView: String, CaseIterable { case tools, storage, growth, projects, cleanup }

    /// Below the 60 s after which common clients give up on a tool call.
    static let aiScanBudget = ScanBudget(maxDurationSeconds: 40)

    static let advisory: [ToolSpec] = [
        ToolSpec(name: "get_recommendations", title: "Recommendations",
                 description: "What slows this Mac down, uses its space and could be done now, with evidence, confidence and limits: the same report as the Loadvian app and `loadvian recommendations`. Advice only. Starts no scan; 'gaps' names what is not known. Takes a few seconds."),
        ToolSpec(name: "get_ai_workspace", title: "AI tool storage",
                 description: "Storage of AI coding tools (Claude, Codex, Cursor) on this Mac. view=tools: installed tools, versions and whether Loadvian knows their storage layout. view=storage: measured sizes. view=growth: change between saved measurements. view=projects: share of registered projects. view=cleanup: what a review found and why it is protected. storage and cleanup run one bounded metadata scan (up to 40 s, refused under memory pressure, reused for 10 minutes); growth and projects need the running service. File contents, chats, paths and file names are never read or returned. Nothing can be removed.",
                 params: [ToolParam(name: "view", kind: .string, description: "Part to return", allowed: AIView.allCases.map(\.rawValue)), limit(20, 100)],
                 required: ["view"]),
        ToolSpec(name: "get_optimization_eligibility", title: "Optimization eligibility",
                 description: "For which simulators an optimization preview is possible, and the reasons why not for the others. Runs nothing in a simulator and reserves nothing. Only the user can preview, approve and run an optimization, in the app or with `loadvian optimize`.",
                 params: [limit(50, 200)]),
    ]

    func recommendations() async -> ToolOutcome { shape(await cli(["recommendations"], daemon: true)) { $0 } }

    func optimizationEligibility(_ a: ToolArgs) async -> ToolOutcome {
        let limit = a.int("limit") ?? 50
        return shape(await cli(["optimize", "eligibility"], daemon: true)) { d in
            let all = d["simulators"] as? [[String: Any]] ?? []
            var out = d
            out["simulators"] = Array(all.prefix(limit))
            out["matched"] = all.count
            out["truncated"] = all.count > limit
            return out
        }
    }

    func aiWorkspace(_ a: ToolArgs) async -> ToolOutcome {
        guard let view = a.string("view").flatMap(AIView.init(rawValue:)) else { return .failure("invalid_arguments", "unknown view") }
        let limit = a.int("limit") ?? 20
        switch view {
        case .tools: return aiTools()
        case .growth, .projects:
            switch AIHistoryServiceSession.summary(socketPath: socketPath) {
            case .success(let s): return view == .growth ? Self.aiGrowth(s) : Self.aiProjects(s, limit: limit)
            case .failure(let e): return Self.failure(e)
            }
        case .storage, .cleanup:
            switch await aiScan() {
            case .success(let r): return view == .storage ? Self.aiStorage(r, limit: limit) : Self.aiCleanup(r, limit: limit)
            case .failure(let e): return Self.failure(e)
            }
        }
    }

    // MARK: Parts

    /// Without the project list: its folders stay with the app and `loadvian storage`.
    private func aiScan() async -> Result<AIWorkspaceScanResult, DiagnosticError> {
        guard let env = dependencies.storage else { return .failure(Self.noStorage) }
        let clock = dependencies.clock
        if let known = await aiScans.result(now: clock.now().wallClock) { return .success(known) }
        let r = await AIWorkspaceService.scan(env, families: [], thresholdDays: AIWorkspaceService.defaultThresholdDays, projects: nil,
                                              budget: Self.aiScanBudget, now: { clock.now().wallClock })
        if case .success(let v) = r { await aiScans.store(v) }
        return r
    }

    private func aiTools() -> ToolOutcome {
        guard let env = dependencies.storage else { return Self.failure(Self.noStorage) }
        let r = AIWorkspaceService.discover(env, families: [], now: dependencies.clock.now().wallClock)
        return .ok(["observedAt": Self.date(r.generatedAt),
                    "tools": r.providers.map { p -> [String: Any] in
                        ["id": p.discovery.variant.rawValue, "name": p.discovery.variant.label, "family": p.discovery.family.rawValue,
                         "installation": p.discovery.status.rawValue, "versions": p.compatibility.installedVersions,
                         "storageCompatibility": p.compatibility.status(.metadataInventory).rawValue,
                         "testedVersions": p.compatibility.validatedVersions, "testedOn": p.compatibility.validationDate ?? NSNull(),
                         "installedVersionTested": p.compatibility.versionMatched]
                    },
                    "note": "storageCompatibility is about reading storage sizes. It says nothing about whether the tool works as an MCP client."])
    }

    static func aiStorage(_ r: AIWorkspaceScanResult, limit: Int) -> ToolOutcome {
        func bytes(_ m: Measured<UInt64>) -> Any { m.isValid ? m.value ?? NSNull() : NSNull() }
        func sizes(_ t: AITotals) -> [String: Any] {
            ["complete": t.measurement.completeness.status == .complete, "allocatedBytes": bytes(t.measurement.allocatedBytes),
             "protectedBytes": bytes(t.protectedAllocatedBytes), "unknownKindBytes": bytes(t.unknownAllocatedBytes)]
        }
        let categories = r.report.categories.sorted { ($0.measurement.allocatedBytes.value ?? 0, $1.id) > ($1.measurement.allocatedBytes.value ?? 0, $0.id) }
        return .ok(scanInfo(r).merging([
            "families": r.report.families.compactMap { t in t.family.map { f in sizes(t).merging(["family": f.rawValue]) { a, _ in a } } },
            "total": sizes(r.report.totals),
            "categories": categories.prefix(limit).map { c -> [String: Any] in
                ["id": c.id, "family": c.family.rawValue, "kind": c.classLabel, "allocatedBytes": bytes(c.measurement.allocatedBytes),
                 "complete": c.measurement.completeness.status == .complete]
            },
            "truncated": categories.count > limit,
            "note": "null means not measured, never zero. Allocated sizes of an incomplete part are lower bounds. Shared copies can be counted twice.",
        ]) { a, _ in a })
    }

    static func aiCleanup(_ r: AIWorkspaceScanResult, limit: Int) -> ToolOutcome {
        let v = r.review, p = r.preview
        // What needs a look first, then the largest.
        let order: [AIReviewDisposition] = [.verifiedCleanupCandidate, .reviewRequired, .unknown, .protected]
        let items = v.artifacts.sorted {
            let x = order.firstIndex(of: $0.disposition) ?? 9, y = order.firstIndex(of: $1.disposition) ?? 9
            return x != y ? x < y : ($0.allocatedBytes ?? 0, $1.id) > ($1.allocatedBytes ?? 0, $0.id)
        }
        return .ok(scanInfo(r).merging([
            "executable": false,
            "thresholdDays": v.thresholdDays,
            "counts": ["candidates": v.counts.verifiedCandidates, "reviewRequired": v.counts.reviewRequired,
                       "protected": v.counts.protected, "unknown": v.counts.unknown],
            "plan": ["status": p.status, "candidates": p.candidateCount, "executable": p.executable],
            "items": items.prefix(limit).map { i -> [String: Any] in
                ["family": i.family.rawValue, "category": i.categoryID, "disposition": i.disposition.rawValue,
                 "allocatedBytes": i.allocatedBytes ?? NSNull(), "complete": i.measurementComplete, "reasons": i.reasons]
            },
            "truncated": v.truncated || items.count > limit,
            "note": "Loadvian removes no AI tool data. A finding is a reason to look, not a reason to delete; age is modification time, not last use.",
        ]) { a, _ in a })
    }

    static func aiGrowth(_ s: AIHistorySummary) -> ToolOutcome {
        .ok(["savedMeasurements": s.snapshotCount, "unreadableMeasurements": s.undecodable,
             "families": s.families.map { f -> [String: Any] in
                 ["family": f.family.rawValue, "savedMeasurements": f.snapshots, "newestAt": date(f.measuredAt), "newestComplete": f.complete,
                  "allocatedBytes": f.allocatedBytes ?? NSNull(),
                  "growth": f.growth.map { g -> [String: Any] in
                      ["window": g.windowDays.map { "\($0)_days" } ?? "previous", "status": g.status.rawValue, "reasons": g.reasons.map(\.rawValue),
                       "from": date(g.baselineAt), "to": date(g.currentAt), "deltaBytes": g.deltaBytes ?? NSNull()]
                  }]
             },
             "note": "Only measurements the user saved. null means not known, never zero. Growth is never extrapolated."])
    }

    static func aiProjects(_ s: AIHistorySummary, limit: Int) -> ToolOutcome {
        let all = s.projects.sorted { ($0.allocatedBytes ?? 0, $1.id) > ($1.allocatedBytes ?? 0, $0.id) }
        return .ok(["registered": all.count, "truncated": all.count > limit,
                    "projects": all.prefix(limit).map { p -> [String: Any] in
                        ["id": p.id, "name": p.name, "attribution": p.attribution.rawValue, "allocatedBytes": p.allocatedBytes ?? NSNull(),
                         "families": p.families.map(\.rawValue)]
                    },
                    "note": "From saved complete measurements. 'probable' is a match of directory names, not proof. null means nothing could be assigned, not zero."])
    }

    // MARK: Shared

    static func scanInfo(_ r: AIWorkspaceScanResult) -> [String: Any] {
        let c = r.report.scan.completeness
        return ["measuredAt": date(r.completedAt), "completeness": c.status.rawValue, "incompleteReasons": c.reasons]
    }

    static func date(_ d: Date?) -> Any { d.map { $0.formatted(.iso8601) } ?? NSNull() }

    static let noStorage = DiagnosticError(code: .measurementUnavailable, message: "storage observation is not available")

    static func failure(_ e: DiagnosticError) -> ToolOutcome {
        let state = e.context[AIHistoryServiceState.contextKey].flatMap(AIHistoryServiceState.init(rawValue:))
        let code: String = switch state {
        case .notRunning?: "daemon_not_running"
        case .incompatible?: "service_outdated"
        case .untrusted?: "service_refused_client"
        case .unavailable?: "service_unavailable"
        case .refused?, nil: e.code.rawValue
        }
        return .failure(code, e.message, retryable: state == .notRunning || state == .unavailable || ExitCode.forDiagnostic(e.code) == .tempFailure)
    }
}
