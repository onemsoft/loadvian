import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M8-D focused tests: exact age thresholds, review dispositions, runtime/leftover/workspace observations,
/// candidate requirements, non-executable plans, staleness and synthetic before/after verification.
/// Synthetic fixtures only: no real provider data is read or modified.
final class AICleanupReviewTests: XCTestCase {
    private var tree: FixtureTree!
    private var home: String { tree.path("home") }
    private let reference = Date(timeIntervalSince1970: 1_800_000_000)
    private let day = 86_400.0
    private static let codexVersion = "0.177.0-alpha.2.1"

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        tree = try FixtureTree("aicr")
        try tree.dir("home")
    }

    override func tearDown() { tree.cleanup() }

    // MARK: Fixtures

    private func setAge(_ rel: String, _ days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: reference.addingTimeInterval(-days * day)],
                                              ofItemAtPath: tree.path("home/" + rel))
    }

    private func file(_ rel: String, bytes: Int, ageDays: Double) throws {
        _ = try tree.file("home/" + rel, bytes: bytes)
        try setAge(rel, ageDays)
    }

    /// A synthetic root (never part of `AIRootCatalog`) written by the Codex CLI.
    private let syntheticRoot = AIStorageRootSpec(
        id: "synthetic-tool", homeRelativePath: ".synthetic-ai", kind: .directory, owners: [.codexCLI], groupDepth: 1,
        defaultCategory: AIArtifactCategory("synthetic.unknown", .px, "unknown", .localObservation),
        rules: [AIClassificationRule([.path("logs")], AIArtifactCategory("synthetic.logs", .p5, "Logs", .officialDocumentation)),
                AIClassificationRule([.path("logs/keep")], AIArtifactCategory("synthetic.kept", .p1, "User data", .officialDocumentation)),
                AIClassificationRule([.path("debug")], AIArtifactCategory("synthetic.debug", .p5, "Debug", .officialDocumentation)),
                AIClassificationRule([.path("sessions")], AIArtifactCategory("synthetic.sessions", .p1, "Sessions", .officialDocumentation))])

    private func syntheticRule(category: String = "synthetic.debug", scope: [String] = ["debug"],
                               regenerability: AIRegenerability = .documentedDisposable,
                               versions: [String] = [codexVersion], minimumAge: Int = 30) -> AICleanupRule {
        AICleanupRule(id: "synthetic.rule", origin: .syntheticFixture, rootID: "synthetic-tool", categoryID: category,
                      scope: scope, eligibility: .candidate, validatedWriterVersions: [.codexCLI: versions],
                      minimumAgeDays: minimumAge, regenerability: regenerability,
                      activeUse: .modificationQuiescence(days: 30),
                      evidence: [AIRuleEvidence(source: "synthetic fixture", accessed: "2026-12-11", appliesTo: "fixture",
                                                behavior: "disposable", regenerationGuaranteed: false, possibleDataLoss: "none",
                                                activeUseRestriction: "none", limitation: "synthetic")])
    }

    private func codex(_ status: AIInstallStatus = .installed, version: String? = codexVersion) -> AIVariantDiscovery {
        AIVariantDiscovery(variant: .codexCLI, family: .codex, status: status,
                           installations: status == .notInstalled ? [] : [AIInstallation(kind: .standaloneCLI, location: "~/bin/codex",
                                                                                         version: version, versionSource: "fixture")],
                           discoveredAt: reference, notes: [])
    }

    private func input(_ specs: [AIStorageRootSpec], discoveries: [AIVariantDiscovery], threshold: Int,
                       budget: ScanBudget = ScanBudget(), projects: [AIRegisteredProject]? = nil,
                       scan: Bool = true) async throws -> AIStorageReportBuilder.Input {
        let roots = AIRootPolicy.resolve(specs, homeDirectory: home)
        var scans: [AIRootScan]?
        if scan {
            let scanner = AIStorageInventoryScanner(pressure: { .normal })
            scans = try await scanner.scan(roots, budget: budget, ageReference: reference, ageThresholdDays: threshold)
        }
        return AIStorageReportBuilder.Input(now: reference, families: [], discoveries: discoveries, overrides: [:], roots: roots,
                                            scans: scans, refusal: scan ? nil : "not requested", budget: budget,
                                            ageReference: reference, projects: projects)
    }

    private func review(_ specs: [AIStorageRootSpec], discoveries: [AIVariantDiscovery], threshold: Int = 90,
                        rules: [AICleanupRule] = AICleanupRuleCatalog.repository, budget: ScanBudget = ScanBudget(),
                        projects: [AIRegisteredProject]? = nil, runtimes: [AIRuntimeObservation] = [],
                        scan: Bool = true) async throws -> AICleanupReviewReport {
        let i = try await input(specs, discoveries: discoveries, threshold: threshold, budget: budget, projects: projects, scan: scan)
        return AICleanupReviewBuilder.review(.init(report: i, thresholdDays: threshold, rules: rules, runtimes: runtimes))
    }

    /// A complete, old, single-writer debug scope.
    private func eligibleFixture() throws {
        try file(".synthetic-ai/debug/a.log", bytes: 4_000, ageDays: 200)
        try file(".synthetic-ai/debug/b.log", bytes: 1_000, ageDays: 120)
        try setAge(".synthetic-ai/debug", 120)
        try file(".synthetic-ai/sessions/s.jsonl", bytes: 500, ageDays: 300)
        try setAge(".synthetic-ai/sessions", 300)
    }

    private func artifact(_ r: AICleanupReviewReport, _ category: String) throws -> AIArtifactObservation {
        try XCTUnwrap(r.artifacts.first { $0.categoryID == category }, category)
    }

    // MARK: 1, 3 Age thresholds

    func testExactThresholdBoundariesAndUnknownTimestamps() {
        let r = reference.timeIntervalSince1970
        func cmp(_ days: Double, _ n: Int) -> AIAgeThreshold.Comparison {
            AIAgeThreshold.compare(modification: r - days * day, reference: r, days: n)
        }
        for n in AIAgeThreshold.presets {
            XCTAssertEqual(cmp(Double(n), n), .notOlder, "exactly \(n) completed days is not older than \(n)")
            XCTAssertEqual(cmp(Double(n) + 0.99, n), .notOlder)
            XCTAssertEqual(cmp(Double(n) + 1, n), .older)
        }
        XCTAssertEqual(AIAgeThreshold.compare(modification: r + 5, reference: r, days: 30), .unknown, "future-dated")
        XCTAssertEqual(AIAgeThreshold.compare(modification: nil, reference: r, days: 30), .unknown)
        XCTAssertEqual(AIAgeThreshold.compare(modification: 0, reference: r, days: 30), .unknown)
        XCTAssertFalse(AIAgeThreshold.isValid(0))
        XCTAssertFalse(AIAgeThreshold.isValid(3_651))
    }

    func testNonAlignedThresholdIsCountedPerFileNotFromBuckets() async throws {
        // 60 days falls inside the 31-90d bucket: the split must come from the traversal itself.
        try file(".synthetic-ai/debug/a.log", bytes: 100, ageDays: 59)
        try file(".synthetic-ai/debug/b.log", bytes: 200, ageDays: 61)
        try file(".synthetic-ai/debug/c.log", bytes: 300, ageDays: -2)
        let r = try await review([syntheticRoot], discoveries: [codex()], threshold: 60, rules: [syntheticRule()])
        let a = try artifact(r, "synthetic.debug")
        let age = try XCTUnwrap(a.age)
        XCTAssertEqual(age.thresholdDays, 60)
        XCTAssertEqual(age.olderFiles, 1)
        XCTAssertEqual(age.notOlderFiles, 1)
        XCTAssertEqual(age.uncertainFiles, 1, "future-dated stays uncertain, never old or recent")
        XCTAssertEqual(age.futureDatedFiles, 1)
        XCTAssertFalse(age.entirelyOlder)
        XCTAssertTrue(a.findings.contains("uncertain_timestamps"))
        XCTAssertNotEqual(a.disposition, .verifiedCleanupCandidate)
        XCTAssertTrue(a.reasons.contains("uncertain_timestamps"))
    }

    // MARK: 2 Old artifacts never become candidates by age

    func testOldRealCategoriesStayReviewOnly() async throws {
        try file(".claude/debug/s1.txt", bytes: 1_000, ageDays: 400)
        try setAge(".claude/debug", 400)
        try file(".claude/projects/-Users-x-app/t.jsonl", bytes: 1_000, ageDays: 400)
        try file(".claude/mystery/thing", bytes: 10, ageDays: 400)
        let r = try await review([AIRootCatalog.claudeHome], discoveries: [], threshold: 30)
        let debug = try artifact(r, "claude.debug-logs")
        XCTAssertEqual(debug.disposition, .reviewRequired)
        XCTAssertTrue(debug.findings.contains("not_modified_within_selected_interval"))
        XCTAssertTrue(debug.reasons.contains("rule_review_only"))
        XCTAssertTrue(debug.reasons.contains("age_alone_is_insufficient"))
        XCTAssertEqual(debug.ruleID, "claude.debug-logs.v1")
        XCTAssertEqual(try artifact(r, "claude.sessions").disposition, .protected)
        XCTAssertEqual(try artifact(r, "claude.unclassified").disposition, .unknown)
        XCTAssertEqual(r.counts.verifiedCandidates, 0)
        XCTAssertEqual(r.estimate.status, "unsupported", "no repository rule has sufficient evidence")
        XCTAssertNil(r.estimate.allocatedBytes.value)
        XCTAssertEqual(r.mode, "read_only_review")
    }

    // MARK: 4, 5 Provider leftovers and shared variants

    func testMissingProviderWithRemainingDataIsNotALeftoverToDelete() async throws {
        try file(".codex/sessions/r.jsonl", bytes: 100, ageDays: 500)
        try file(".codex/log/a.log", bytes: 100, ageDays: 500)
        let r = try await review([AIRootCatalog.codexHome], discoveries: [codex(.notInstalled)])
        let p = try XCTUnwrap(r.providers.first { $0.variant == .codexCLI })
        XCTAssertEqual(p.installation, "installation_not_detected")
        XCTAssertTrue(p.dataPresent)
        XCTAssertTrue(p.findings.contains("provider_data_without_detected_installation"))
        XCTAssertTrue(p.reasons.contains("absence_is_not_deletion_authorization"))
        XCTAssertTrue(p.reasons.contains("installation_detection_limited"))
        XCTAssertEqual(p.disposition, .protected, "leftover data holds sessions")
        XCTAssertTrue(r.artifacts.allSatisfy { $0.disposition != .verifiedCleanupCandidate })
    }

    func testSharedRootConsidersEveryWriter() async throws {
        let shared = AIStorageRootSpec(id: "synthetic-tool", homeRelativePath: ".synthetic-ai", kind: .directory,
                                       owners: [.codexCLI, .codexDesktop], groupDepth: 1,
                                       defaultCategory: syntheticRoot.defaultCategory, rules: syntheticRoot.rules)
        try eligibleFixture()
        let desktop = AIVariantDiscovery(variant: .codexDesktop, family: .codex, status: .installed,
                                         installations: [AIInstallation(kind: .applicationBundle, location: "/Applications/Codex.app",
                                                                        version: "26.1209.21633", versionSource: "fixture")],
                                         discoveredAt: reference, notes: [])
        let r = try await review([shared], discoveries: [codex(), desktop], rules: [syntheticRule()])
        let a = try artifact(r, "synthetic.debug")
        XCTAssertEqual(a.ownership, "shared_writers")
        XCTAssertEqual(a.disposition, .reviewRequired)
        XCTAssertTrue(a.reasons.contains("shared_root_writer_not_validated"))
        XCTAssertEqual(r.providers.first { $0.variant == .codexCLI }?.sharedWithInstalled, [.codexDesktop])
    }

    // MARK: 6 Runtime builds

    func testOldRuntimeBuildsWithUnresolvedReferencesStayReviewRequired() throws {
        for v in ["2.1.300", "2.1.320", "2.1.337"] { try file(".local/share/claude/versions/" + v, bytes: 1_000, ageDays: 200) }
        try tree.dir("home/.local/bin")
        try tree.symlink("home/.local/bin/claude", to: home + "/.local/share/claude/versions/2.1.337")
        try tree.dir("home/Library/Application Support/Claude/claude-code/2.1.341")
        let discoveries = AIProviderDiscovery(homeDirectory: home, applicationDirectories: [], standaloneCodexLocations: [])
            .discover(at: reference)
        let runtimes = AIRuntimeInventory.observe(homeDirectory: home, discoveries: discoveries, reference: reference,
                                                  thresholdDays: 90)
        let cli = runtimes.filter { $0.variant == .claudeCodeCLI }
        XCTAssertEqual(cli.map(\.version), ["2.1.300", "2.1.320", "2.1.337"])
        XCTAssertEqual(cli.first { $0.version == "2.1.337" }?.disposition, .protected)
        XCTAssertEqual(cli.first { $0.version == "2.1.337" }?.reasons, ["runtime_launcher_target"])
        let oldest = try XCTUnwrap(cli.first { $0.version == "2.1.300" })
        XCTAssertEqual(oldest.disposition, .reviewRequired)
        XCTAssertTrue(oldest.findings.contains("potentially_unreferenced_runtime"))
        XCTAssertTrue(oldest.reasons.contains("runtime_reference_unresolved"))
        XCTAssertTrue(oldest.reasons.contains("age_alone_is_insufficient"))
        XCTAssertFalse(try XCTUnwrap(cli.first { $0.version == "2.1.320" }).findings.contains("potentially_unreferenced_runtime"),
                       "the two newest builds are kept by the installer")
        let embedded = try XCTUnwrap(runtimes.first { $0.variant == .claudeDesktop })
        XCTAssertEqual(embedded.version, "2.1.341")
        XCTAssertEqual(embedded.disposition, .reviewRequired)
        XCTAssertNil(embedded.allocatedBytes, "directories are not traversed here")
        XCTAssertTrue(embedded.findings.contains("differs_from_cli_launcher_target"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: home + "/.local/share/claude/versions/2.1.300")).count, 1_000, "untouched")
    }

    // MARK: 7 Missing project root

    func testMissingProjectRootIsNotAnOrphan() async throws {
        try file(".claude/projects/-Users-x-gone/t.jsonl", bytes: 100, ageDays: 400)
        try setAge(".claude/projects/-Users-x-gone", 400)
        let p = AIRegisteredProject(id: "prj_gone", displayName: "Gone", provider: nil, registeredAt: reference,
                                    rootPath: "/Users/x/gone", rootAvailability: .unavailable)
        let r = try await review([AIRootCatalog.claudeHome], discoveries: [], threshold: 90, projects: [p])
        let w = try XCTUnwrap(r.workspaces.first { $0.projectID == "prj_gone" })
        XCTAssertEqual(w.attribution, .probable)
        XCTAssertEqual(w.disposition, .reviewRequired)
        XCTAssertTrue(w.findings.contains("possible_historical_workspace"))
        XCTAssertTrue(w.findings.contains("not_modified_within_selected_interval"))
        XCTAssertTrue(w.reasons.contains("missing_path_is_not_abandonment"))
        XCTAssertTrue(w.reasons.contains("attribution_is_probable_at_most"))
        XCTAssertTrue(r.workspaces.allSatisfy { $0.disposition == .reviewRequired })
    }

    // MARK: 8 Protected descendants

    func testProtectedDescendantOverridesParentCandidate() async throws {
        try file(".synthetic-ai/logs/old.log", bytes: 100, ageDays: 200)
        try file(".synthetic-ai/logs/keep/user.txt", bytes: 100, ageDays: 200)
        try setAge(".synthetic-ai/logs/keep", 200)
        try setAge(".synthetic-ai/logs", 200)
        let rule = syntheticRule(category: "synthetic.logs", scope: ["logs"])
        let r = try await review([syntheticRoot], discoveries: [codex()], rules: [rule])
        let a = try artifact(r, "synthetic.logs")
        XCTAssertEqual(a.disposition, .protected)
        XCTAssertTrue(a.reasons.contains("protected_descendant"))
        XCTAssertTrue(a.scope.isEmpty)
    }

    // MARK: 9, 10 Unknown versions and insufficient evidence

    func testUnknownProviderVersionDisablesCleanupRules() async throws {
        try eligibleFixture()
        for d in [codex(.installedVersionUnknown, version: nil), codex(version: "9.9.9")] {
            let r = try await review([syntheticRoot], discoveries: [d], rules: [syntheticRule()])
            let a = try artifact(r, "synthetic.debug")
            XCTAssertEqual(a.disposition, .unknown, "\(d.status)")
            XCTAssertTrue(a.reasons.contains("conservative_classification_untested_version"))
            XCTAssertEqual(r.counts.verifiedCandidates, 0)
        }
        // A validated classification but a rule validated for another version: still not a candidate.
        let r = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule(versions: ["0.1.0"])])
        XCTAssertTrue(try artifact(r, "synthetic.debug").reasons.contains("provider_version_not_validated"))
    }

    func testInsufficientRegenerabilityEvidenceStaysReviewRequired() async throws {
        try eligibleFixture()
        let r = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule(regenerability: .undocumented)])
        let a = try artifact(r, "synthetic.debug")
        XCTAssertEqual(a.disposition, .reviewRequired)
        XCTAssertTrue(a.reasons.contains("regenerability_undocumented"))
        let none = try await review([syntheticRoot], discoveries: [codex()], rules: [])
        XCTAssertTrue(try artifact(none, "synthetic.debug").reasons.contains("no_cleanup_rule"))
    }

    // MARK: 11, 12, 13, 14 Eligible synthetic candidate and non-executable plan

    func testEligibleSyntheticCandidateProducesANonExecutablePlan() async throws {
        try eligibleFixture()
        let rules = [syntheticRule()]
        let r = try await review([syntheticRoot], discoveries: [codex()], rules: rules)
        let a = try artifact(r, "synthetic.debug")
        XCTAssertEqual(a.disposition, .verifiedCleanupCandidate, a.reasons.joined(separator: ","))
        XCTAssertTrue(a.synthetic)
        XCTAssertEqual(a.scope, ["debug"])
        XCTAssertEqual(try artifact(r, "synthetic.sessions").disposition, .protected)
        XCTAssertTrue(r.synthetic)
        XCTAssertEqual(r.estimate.status, "evaluated")
        XCTAssertEqual(r.estimate.logicalBytes.value, 5_000)
        XCTAssertEqual(r.estimate.candidateCount, 1)

        let plan = AICleanupPlanner.plan(r, rules: rules, discoveries: [codex()])
        XCTAssertFalse(plan.executable)
        XCTAssertEqual(plan.executionCapability, "disabled")
        XCTAssertEqual(plan.status, "candidates_present")
        XCTAssertEqual(plan.entries.map(\.categoryID), ["synthetic.debug"], "protected and review findings never enter a plan")
        XCTAssertTrue(plan.synthetic)
        XCTAssertEqual(plan.exclusions.protected, r.counts.protected)
        XCTAssertEqual(plan.expiresAt.timeIntervalSince(plan.createdAt), AICleanupPlanPreview.validitySeconds)
        XCTAssertEqual(AICleanupPlanner.plan(r, rules: rules, discoveries: [codex()]).planID, plan.planID, "deterministic")

        // A tampered plan can never decode as executable, and it is not an M7 cleanup plan.
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        var json = String(decoding: try enc.encode(plan), as: UTF8.self)
        json = json.replacingOccurrences(of: "\"executable\":false", with: "\"executable\":true")
            .replacingOccurrences(of: "\"executionCapability\":\"disabled\"", with: "\"executionCapability\":\"enabled\"")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let back = try dec.decode(AICleanupPlanPreview.self, from: Data(json.utf8))
        XCTAssertFalse(back.executable)
        XCTAssertEqual(back.executionCapability, "disabled")
        XCTAssertThrowsError(try dec.decode(CleanupPlan.self, from: Data(json.utf8)))

        // Staleness: expiry and changed writer versions.
        let fp = AICleanupRuleCatalog.fingerprint(rules)
        let writers = AICleanupPlanner.writerVersionsFingerprint([codex()])
        XCTAssertEqual(plan.staleness(now: reference.addingTimeInterval(60), ruleCatalogFingerprint: fp, writerVersionsFingerprint: writers), [])
        XCTAssertEqual(plan.staleness(now: reference.addingTimeInterval(16 * 60), ruleCatalogFingerprint: fp,
                                      writerVersionsFingerprint: writers), [.expired])
        XCTAssertEqual(plan.staleness(now: reference, ruleCatalogFingerprint: "x",
                                      writerVersionsFingerprint: AICleanupPlanner.writerVersionsFingerprint([codex(version: "1.0.0")])),
                       [.ruleCatalogChanged, .writerVersionsChanged])
    }

    func testExistingExecutorAllowListIsUnchangedAndAIRootsNeverAuthorizeCleanup() {
        XCTAssertEqual(Set(CleanupOperation.allCases), [.trashDerivedData, .deleteUnavailableSimulator, .deleteBuildProducts, .cleanPackageCache])
        // M19 added the cache command of a package tool; it names a tool, never a path, so no AI folder can be its target.
        XCTAssertEqual(CleanupOperation.allCases.filter(\.isExecutable), [.deleteBuildProducts, .cleanPackageCache])
        for spec in AIRootCatalog.all + [syntheticRoot] {
            XCTAssertEqual(AIRootOperation.allCases.filter { spec.authorizes($0) }, [.metadataInventory], spec.id)
        }
        XCTAssertTrue(AICleanupRuleCatalog.repository.allSatisfy {
            if case .reviewOnly = $0.eligibility { return $0.origin == .repository }
            return false
        }, "no repository rule can produce a real candidate in M8-D")
    }

    // MARK: 15, 16 Link safety and partial measurement

    func testSymlinksAndHardLinksBlockCandidates() async throws {
        try eligibleFixture()
        try tree.symlink("home/.synthetic-ai/debug/link", to: "/etc/hosts")
        try setAge(".synthetic-ai/debug", 120)
        var r = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule()])
        XCTAssertTrue(try artifact(r, "synthetic.debug").reasons.contains("symlinks_present"))
        try FileManager.default.removeItem(atPath: tree.path("home/.synthetic-ai/debug/link"))
        try tree.hardlink("home/.synthetic-ai/debug/twin", to: "home/.synthetic-ai/debug/a.log")
        try setAge(".synthetic-ai/debug", 120)
        r = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule()])
        let a = try artifact(r, "synthetic.debug")
        XCTAssertEqual(a.disposition, .reviewRequired)
        XCTAssertTrue(a.reasons.contains("hard_links_present"))
    }

    func testPartialMeasurementNeverYieldsCandidateBytes() async throws {
        try eligibleFixture()
        for i in 0..<1_100 { _ = try tree.file("home/.synthetic-ai/debug/f\(i)", bytes: 1) }
        let r = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule()],
                                 budget: ScanBudget(maxDurationSeconds: 60, maxEntries: 1_000))
        XCTAssertEqual(r.scanCompleteness.status, .partial)
        XCTAssertEqual(r.counts.verifiedCandidates, 0)
        XCTAssertEqual(r.estimate.status, "partial")
        XCTAssertNil(r.estimate.allocatedBytes.value)
        XCTAssertTrue(r.artifacts.filter { $0.categoryID == "synthetic.debug" }.allSatisfy { $0.reasons.contains("measurement_incomplete") })
    }

    // MARK: 17 Evaluated zero versus not evaluated

    func testEvaluatedZeroDiffersFromNotEvaluated() async throws {
        try file(".synthetic-ai/debug/recent.log", bytes: 100, ageDays: 3)
        let evaluated = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule()])
        XCTAssertEqual(evaluated.estimate.status, "evaluated")
        XCTAssertEqual(evaluated.estimate.allocatedBytes.value, 0)
        XCTAssertTrue(try artifact(evaluated, "synthetic.debug").reasons.contains("recent_modification"))
        XCTAssertEqual(AICleanupPlanner.plan(evaluated, rules: [syntheticRule()], discoveries: [codex()]).status,
                       "no_eligible_candidates")
        let notScanned = try await review([syntheticRoot], discoveries: [codex()], rules: [syntheticRule()], scan: false)
        XCTAssertEqual(notScanned.estimate.status, "not_evaluated")
        XCTAssertNil(notScanned.estimate.allocatedBytes.value)
        let unsupported = try await review([syntheticRoot], discoveries: [codex()], rules: [])
        XCTAssertEqual(unsupported.estimate.status, "unsupported")
    }

    // MARK: 18 Before/after verification

    func testBeforeAfterVerificationNeverClaimsPhysicalReclaim() {
        let t0 = reference
        let before = AIScopeMeasurement(takenAt: t0, logicalBytes: 5_000, allocatedBytes: 8_192, volumeAvailableBytes: 1_000_000,
                                        complete: true)
        let after = AIScopeMeasurement(takenAt: t0.addingTimeInterval(5), logicalBytes: 0, allocatedBytes: 0,
                                       volumeAvailableBytes: 1_000_000, complete: true)
        let trash = AICleanupVerification.verify(planID: "aiplan_x", mode: .trash, before: before, after: after,
                                                 concurrentActivity: nil, synthetic: true)
        XCTAssertEqual(trash.outcome, "scope_reduced_space_pending_trash")
        XCTAssertEqual(trash.allocatedDelta.deltaBytes, -8_192)
        XCTAssertEqual(trash.volumeAvailableDelta.deltaBytes, 0, "a Trash move frees nothing")
        XCTAssertEqual(trash.reclaimedPhysicalSpace, "none_until_trash_emptied")
        XCTAssertTrue(trash.uncertainty.contains("concurrent_disk_activity_possible"))
        let permanent = AICleanupVerification.verify(planID: "aiplan_x", mode: .permanent, before: before, after: after,
                                                     concurrentActivity: false, synthetic: true)
        XCTAssertEqual(permanent.outcome, "scope_reduced")
        XCTAssertEqual(permanent.reclaimedPhysicalSpace, "not_established")
        XCTAssertFalse(permanent.uncertainty.contains("concurrent_disk_activity_possible"))
        var partial = after
        partial.complete = false
        XCTAssertEqual(AICleanupVerification.verify(planID: "p", mode: .trash, before: before, after: partial,
                                                    concurrentActivity: false, synthetic: true).outcome, "not_verifiable")
        XCTAssertEqual(AICleanupVerification.verify(planID: "p", mode: .trash, before: before, after: before,
                                                    concurrentActivity: false, synthetic: true).outcome, "no_change")
    }
}
