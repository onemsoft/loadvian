import Foundation
import SRMCore
import StorageKit

// M8-D: `loadvian storage ai review|plan` (read-only review and non-executable preview; D-183–D-188).
// One bounded metadata scan (the same traversal collects the exact age threshold); no second scan, no
// persistence, no execution path.
extension SRMCommandLine {
    static let defaultReviewThresholdDays = 90

    static func storageAIReview(_ inv: Invocation, _ deps: CLIDependencies, plan: Bool) async -> CLIOutput {
        let name = plan ? "storage ai plan" : "storage ai review"
        let env: StorageEnvironment
        switch storageEnvironment(name, inv, deps) {
        case .success(let e): env = e
        case .failure(let o): return o
        }
        let families = aiFamilies(inv.options)
        let threshold = inv.options.olderThan ?? defaultReviewThresholdDays
        let now = deps.clock.now().wallClock
        // The project registry is optional and read only (isolated test store; production is never opened).
        var projects: [AIRegisteredProject]?
        if inv.options.testNamespace || inv.options.stateDir != nil {
            switch AIHistorySession.open(testNamespace: inv.options.testNamespace, stateDirectory: inv.options.stateDir, now: now) {
            case .success(let s):
                defer { s.close() }
                do { projects = try s.registeredProjects() } catch {
                    return failure(name, DiagnosticError(code: .internalError, message: "project registry unreadable"), inv, deps)
                }
            case .failure(let e): return failure(name, e, inv, deps)
            }
        }
        let b = budget(inv.options)
        let throttle = inv.json ? nil : ProgressThrottle(write: env.progress, clock: env.monotonicNanoseconds)
        let progress: (@Sendable (ScanProgress) -> Void)?
        if let throttle { progress = { throttle.report($0) } } else { progress = nil }
        // M8-E: the same service the app uses (one traversal; review and preview from it; D-189).
        let clock = deps.clock
        let result: AIWorkspaceScanResult
        switch await AIWorkspaceService.scan(env, families: families, thresholdDays: threshold, projects: projects,
                                             budget: b, now: { [now] in max(clock.now().wallClock, now) },
                                             progress: progress) {
        case .success(let r): result = r
        case .failure(let e): return failure(name, e, inv, deps)
        }
        let review = result.review
        var errors: [DiagnosticError] = []
        if review.scanCompleteness.status != .complete {
            errors.append(DiagnosticError(code: .partialData, message: "AI storage review is partial: "
                                            + review.scanCompleteness.reasons.joined(separator: ", ")))
        }
        if review.truncated {
            errors.append(DiagnosticError(code: .partialData, message: "review observations truncated at \(review.maxObservations)"))
        }
        if plan {
            let preview = result.preview
            return output(name, inv, deps, data: preview, errors: errors) { Render.aiPlan(preview) }
        }
        return output(name, inv, deps, data: review, errors: errors) { Render.aiReview(review) }
    }
}

extension Render {
    static func aiReview(_ r: AICleanupReviewReport) -> String {
        var out = "AI storage review (read-only; nothing is changed). Minimum age: \(r.thresholdDays) days"
            + (r.thresholdPreset ? "" : " (custom)") + ", modification time, not last use\n"
        out += "Scan: \(r.scanCompleteness.status.rawValue)"
        if !r.scanCompleteness.reasons.isEmpty { out += " (" + r.scanCompleteness.reasons.joined(separator: ", ") + ")" }
        out += "; rules \(r.ruleCatalogRevision)\n\n"
        let c = r.counts
        out += "Verified candidates: \(c.verifiedCandidates)  Review required: \(c.reviewRequired)  "
            + "Protected: \(c.protected)  Unknown: \(c.unknown)\n\n"
        let rows = r.artifacts.map { a in
            [a.family.label, a.rootID, a.categoryID, a.artifactClass.rawValue, a.allocatedBytes.map(decimalBytes) ?? "unavailable",
             a.age.map { "\($0.olderFiles)/\($0.olderFiles + $0.notOlderFiles + $0.uncertainFiles)" } ?? "-",
             a.disposition.rawValue, a.reasons.prefix(3).joined(separator: ",")]
        }
        out += "Artifacts\n" + table(["FAMILY", "ROOT", "CATEGORY", "CLASS", "ALLOCATED", "OLD FILES", "DISPOSITION", "REASONS"], rows)
        if !r.runtimes.isEmpty {
            out += "\nRuntime builds\n" + table(["VARIANT", "LOCATION", "VERSION", "SIZE", "AGE", "DISPOSITION", "FINDINGS"],
                                                r.runtimes.map { rt in
                [rt.variant.label, rt.location, rt.version, rt.allocatedBytes.map(decimalBytes) ?? "in category totals",
                 rt.modificationAge?.rawValue ?? "unknown", rt.disposition.rawValue, rt.findings.joined(separator: ",")]
            })
        }
        out += "\nProviders\n" + table(["VARIANT", "INSTALLATION", "DATA", "DISPOSITION", "FINDINGS"], r.providers.map { p in
            [p.variant.label, p.installation, p.dataPresent ? (p.allocatedBytes.map(decimalBytes) ?? "present") : "none",
             p.disposition.rawValue, p.findings.joined(separator: ",")]
        })
        if !r.workspaces.isEmpty {
            out += "\nWorkspaces (review only; attribution is probable at most)\n"
                + table(["KIND", "NAME", "STATE", "ALLOCATED", "FINDINGS"], r.workspaces.map { w in
                    [w.kind, w.displayName ?? w.family?.label ?? "-", w.attribution.rawValue, decimalBytes(w.allocatedBytes),
                     w.findings.joined(separator: ",")]
                })
        }
        out += "\nCandidate estimate: \(r.estimate.status) - \(r.estimate.detail)\n"
        out += "Old age alone never makes a candidate; review-required, protected and unknown findings are never planned.\n"
        return out
    }

    static func aiPlan(_ p: AICleanupPlanPreview) -> String {
        var out = "AI cleanup preview \(p.planID) (NOT executable; execution: \(p.executionCapability))\n"
        out += "Status: \(p.status); minimum age \(p.thresholdDays) days; expires \(ISO8601DateFormatter().string(from: p.expiresAt))\n"
        out += "Candidates: \(p.candidateCount)  allocated: \(aiBytes(p.allocatedBytes))  logical: \(aiBytes(p.logicalBytes))\n"
        if !p.entries.isEmpty {
            out += table(["ROOT", "SCOPE", "CATEGORY", "ALLOCATED", "FILES", "SYNTHETIC"], p.entries.map { e in
                [e.rootLocation, e.scope.joined(separator: ","), e.categoryID, e.allocatedBytes.map(decimalBytes) ?? "unavailable",
                 "\(e.files)", e.synthetic ? "yes" : "no"]
            })
        }
        let x = p.exclusions
        out += "Excluded: review required \(x.reviewRequired), protected \(x.protected), unknown \(x.unknown)\n"
        out += "No command applies this preview. Allocated bytes are not guaranteed reclaimable space.\n"
        return out
    }
}
