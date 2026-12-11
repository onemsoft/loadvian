import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M8-C focused tests: age buckets in the same traversal, hard-link-safe age accounting, conservative
/// attribution, comparability, growth, version tracking, privacy and continued cleanup isolation.
/// Synthetic fixtures only.
final class AIHistoryTests: XCTestCase {
    private var tree: FixtureTree!
    private var home: String { tree.path("home") }
    private let reference = Date(timeIntervalSince1970: 1_800_000_000)
    private let day = 86_400.0

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        tree = try FixtureTree("aih")
        try tree.dir("home")
    }

    override func tearDown() { tree.cleanup() }

    private func file(_ rel: String, bytes: Int, ageDays: Double) throws {
        let p = try tree.file("home/" + rel, bytes: bytes)
        try FileManager.default.setAttributes([.modificationDate: reference.addingTimeInterval(-ageDays * day)], ofItemAtPath: p)
    }

    private func scanReport(_ specs: [AIStorageRootSpec], projects: [AIRegisteredProject]?,
                            discoveries: [AIVariantDiscovery] = []) async throws -> AIStorageReport {
        let roots = AIRootPolicy.resolve(specs, homeDirectory: home)
        let scanner = AIStorageInventoryScanner(pressure: { .normal })
        let scans = try await scanner.scan(roots, budget: ScanBudget(), ageReference: reference)
        return AIStorageReportBuilder.build(.init(now: reference, families: [], discoveries: discoveries, overrides: [:],
                                                  roots: roots, scans: scans, refusal: nil, budget: ScanBudget(),
                                                  ageReference: reference, projects: projects))
    }

    private func project(_ id: String, _ root: String, availability: AIProjectRootAvailability = .available) -> AIRegisteredProject {
        AIRegisteredProject(id: id, displayName: id.uppercased(), provider: nil, registeredAt: reference, rootPath: root,
                            rootAvailability: availability)
    }

    // MARK: Age

    func testAgeBucketBoundariesUseCompletedDays() {
        let r = reference.timeIntervalSince1970
        func b(_ days: Double) -> ModificationAgeBucket { .bucket(modification: r - days * day, reference: r) }
        XCTAssertEqual(b(0), .days0to7)
        XCTAssertEqual(b(7.99), .days0to7)
        XCTAssertEqual(b(8), .days8to30)
        XCTAssertEqual(b(30.99), .days8to30)
        XCTAssertEqual(b(31), .days31to90)
        XCTAssertEqual(b(91), .days91to180)
        XCTAssertEqual(b(181), .days181to365)
        XCTAssertEqual(b(365.99), .days181to365)
        XCTAssertEqual(b(366), .over365)
        XCTAssertEqual(ModificationAgeBucket.bucket(modification: r + 1, reference: r), .unknown, "future-dated")
        XCTAssertEqual(ModificationAgeBucket.bucket(modification: nil, reference: r), .unknown)
        XCTAssertEqual(ModificationAgeBucket.bucket(modification: 0, reference: r), .unknown)
        XCTAssertEqual(ModificationAgeBucket.bucket(modification: .nan, reference: r), .unknown)
    }

    func testAgeIsCollectedInTheSameTraversalAndIsHardLinkSafe() async throws {
        try file(".codex/sessions/a.jsonl", bytes: 1_000, ageDays: 2)
        try file(".codex/log/old.log", bytes: 2_000, ageDays: 400)
        try file(".codex/future.bin", bytes: 10, ageDays: -3)
        try tree.dir("home/Library/Caches/Codex")
        try tree.hardlink("home/Library/Caches/Codex/linked", to: "home/.codex/sessions/a.jsonl")
        let r = try await scanReport([AIRootCatalog.codexHome, AIRootCatalog.codexDesktopCaches], projects: nil)
        let codex = try XCTUnwrap(r.families.first { $0.family == .codex })
        let age = try XCTUnwrap(codex.age)
        XCTAssertEqual(age.buckets.map(\.bucket), ModificationAgeBucket.allCases)
        XCTAssertEqual(age.histogram.files, codex.measurement.stats.files, "every counted file is in exactly one bucket")
        XCTAssertEqual(age.buckets.first { $0.bucket == .days0to7 }?.files, 1, "the hard link is not counted twice")
        XCTAssertEqual(age.buckets.first { $0.bucket == .over365 }?.logicalBytes, 2_000)
        XCTAssertEqual(age.buckets.first { $0.bucket == .unknown }?.files, 1)
        XCTAssertEqual(age.futureDatedFiles, 1)
        XCTAssertEqual(age.disposition, .protected)
        XCTAssertEqual(age.basis, "modification-time")
        XCTAssertTrue(age.complete)
        XCTAssertNotNil(r.categories.first { $0.id == "codex.logs" }?.age)
        XCTAssertEqual(r.totals.candidateBytes.validity, .unsupported, "old files never become cleanup candidates")
    }

    func testScanWithoutAgeReferenceCollectsNoAgeData() async throws {
        try file(".codex/a", bytes: 10, ageDays: 1)
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome], homeDirectory: home)
        let scans = try await AIStorageInventoryScanner(pressure: { .normal }).scan(roots, budget: ScanBudget())
        XCTAssertNil(scans.first?.result.total.age)
    }

    // MARK: Attribution

    func testAttributionIsProbableAtMostAndNeverDoubleCounts() async throws {
        let a = "/Users/dev/Sites/app-one", b = "/Users/dev/Sites/app.two"
        let encA = "-Users-dev-Sites-app-one", encB = "-Users-dev-Sites-app-two"
        try file(".claude/projects/\(encA)/s1.jsonl", bytes: 5_000, ageDays: 3)
        try file(".claude/projects/\(encB)/s2.jsonl", bytes: 7_000, ageDays: 200)
        // Directory modification is evidence too: the project directory itself is as old as its file.
        try FileManager.default.setAttributes([.modificationDate: reference.addingTimeInterval(-200 * day)],
                                              ofItemAtPath: tree.path("home/.claude/projects/\(encB)"))
        try file(".claude/projects/-Users-dev-unregistered/s3.jsonl", bytes: 1_000, ageDays: 1)
        try file(".claude/file-history/sess/x", bytes: 300, ageDays: 1)
        try file(".claude/settings.json", bytes: 50, ageDays: 1)
        try file("Library/Caches/claude-cli-nodejs/\(encA)/c", bytes: 40, ageDays: 1)
        let projects = [project("prj_a", a), project("prj_b", b, availability: .unavailable)]
        let r = try await scanReport([AIRootCatalog.claudeHome, AIRootCatalog.claudeCLICache], projects: projects)
        let att = try XCTUnwrap(r.attribution)
        XCTAssertTrue(att.evaluated)
        let claude = try XCTUnwrap(att.families.first { $0.family == .claude })
        func amount(_ s: AIAttributionState) -> UInt64 { claude.states.first { $0.state == s }!.amount.allocatedBytes }
        XCTAssertEqual(amount(.verified), 0, "no verified attribution without permitted evidence (Q-055)")
        let total = try XCTUnwrap(r.families.first { $0.family == .claude }?.measurement.allocatedBytes.value)
        XCTAssertEqual(amount(.probable) + amount(.shared) + amount(.unattributed), total, "every byte in exactly one state")
        XCTAssertTrue(claude.states.first { $0.state == .unattributed }!.reasons.contains("no_registered_project"))
        XCTAssertTrue(claude.states.first { $0.state == .unattributed }!.reasons.contains("session_identifier"))

        let pa = try XCTUnwrap(att.projects.first { $0.projectID == "prj_a" })
        XCTAssertEqual(pa.state, .probable)
        XCTAssertEqual(pa.amount.logicalBytes, 5_040, "Claude projects + CLI cache, same project")
        XCTAssertEqual(pa.reasons.first, "lossy_encoded_name_match")
        XCTAssertNotNil(pa.confidenceLimitation)
        XCTAssertTrue(pa.observations.contains(.recentlyModified))
        let pb = try XCTUnwrap(att.projects.first { $0.projectID == "prj_b" })
        XCTAssertEqual(pb.newestModification, .days181to365)
        XCTAssertTrue(pb.observations.contains(.rootUnavailable))
        XCTAssertTrue(pb.observations.contains(.notModifiedWithinRange))
        XCTAssertTrue(pb.observations.contains(.possibleHistoricalWorkspace))
        XCTAssertFalse(pb.observations.contains(.recentlyModified))
        XCTAssertEqual(amount(.probable), pa.amount.allocatedBytes + pb.amount.allocatedBytes)
    }

    func testEncodingCollisionsAndDuplicatesStayOutOfProjectTotals() async throws {
        // `/w/a.b` and `/w/a-b` encode to the same directory name.
        try file(".claude/projects/-w-a-b/s.jsonl", bytes: 4_000, ageDays: 1)
        let projects = [project("prj_1", "/w/a.b"), project("prj_2", "/w/a-b")]
        let r = try await scanReport([AIRootCatalog.claudeHome], projects: projects)
        let att = try XCTUnwrap(r.attribution)
        XCTAssertEqual(att.collisions, 1)
        for p in att.projects {
            XCTAssertEqual(p.state, .unattributed)
            XCTAssertEqual(p.amount.allocatedBytes, 0)
            XCTAssertTrue(p.observations.contains(.ambiguousOwnership))
        }
        let claude = try XCTUnwrap(att.families.first)
        XCTAssertTrue(claude.states.first { $0.state == .unattributed }!.reasons.contains("encoding_collision"))
    }

    func testWithoutRegistryEverythingPerProjectIsUnattributed() async throws {
        try file(".claude/projects/-x-y/s.jsonl", bytes: 100, ageDays: 1)
        let r = try await scanReport([AIRootCatalog.claudeHome], projects: nil)
        let att = try XCTUnwrap(r.attribution)
        XCTAssertFalse(att.evaluated)
        XCTAssertTrue(att.families[0].states.first { $0.state == .unattributed }!.reasons.contains("registry_not_loaded"))
        XCTAssertEqual(att.families[0].states.first { $0.state == .probable }!.amount.entries, 0)
    }

    func testProjectRootAvailabilityUsesLstatOnly() throws {
        XCTAssertEqual(AIProjectRootAvailability.observe(tree.path("home")), .available)
        XCTAssertEqual(AIProjectRootAvailability.observe(tree.path("missing")), .unavailable)
        let f = try tree.file("plain", bytes: 1)
        XCTAssertEqual(AIProjectRootAvailability.observe(f), .notDirectory)
    }

    // MARK: Snapshots, privacy and cleanup isolation

    func testSnapshotsAreAggregateAndPrivacySafe() async throws {
        let secret = "/Users/dev/secret-client"
        try file(".claude/projects/-Users-dev-secret-client/abc-session-id.jsonl", bytes: 900, ageDays: 2)
        let r = try await scanReport([AIRootCatalog.claudeHome], projects: [project("prj_s", secret)])
        let snaps = AISnapshotBuilder.snapshots(from: r, scanID: "scan_1", startedAt: reference,
                                                completedAt: reference.addingTimeInterval(3), privateMeasured: true)
        XCTAssertEqual(snaps.map(\.family), [.claude], "only scanned families produce snapshots")
        let json = String(decoding: try JSONEncoder().encode(snaps), as: UTF8.self)
            + String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        for leaked in ["secret-client", "abc-session-id", "Users-dev", home, secret] {
            XCTAssertFalse(json.contains(leaked), leaked)
        }
        XCTAssertTrue(json.contains("prj_s"))
        let s = snaps[0]
        XCTAssertEqual(s.measurementValidity, "valid")
        XCTAssertEqual(s.catalogRevision, AIRootCatalog.revision)
        XCTAssertEqual(r.cleanup, .unsupported)
        XCTAssertEqual(r.methodology.pendingRootCoverage.count, 3, "omitted empty roots are recorded, never measured")
        XCTAssertFalse(StorageRoot.all.map(\.homeRelativePath).contains { p in AIRootCatalog.all.contains { $0.homeRelativePath == p } })
    }

    // MARK: Comparability and growth

    private func snap(_ at: Double, allocated: UInt64, complete: Bool = true, version: String = "2.1.337",
                      catalog: String = AIRootCatalog.revision, roots: [String] = ["claude-home"],
                      categories: [(String, UInt64)] = []) -> AIFamilySnapshot {
        AIFamilySnapshot(
            scanID: "scan_\(Int(at))", family: .claude, startedAt: Date(timeIntervalSince1970: at - 10),
            completedAt: Date(timeIntervalSince1970: at), methodologyVersion: 1, catalogRevision: catalog,
            catalogFingerprint: "f", privateMeasured: true,
            variants: [AIVariantObservation(variant: .claudeCodeCLI, status: .installed, versions: [version], runtimeVersions: [],
                                            versionMatched: true, inventoryStatus: .verified, assumedConfiguration: "assumed_default")],
            roots: roots.map { AIRootObservation(id: $0, resolution: .resolved, shared: false, completeness: .complete) },
            completeness: ScanCompleteness(status: complete ? .complete : .partial, reasons: complete ? [] : ["pressure_unsafe"]),
            measurementValidity: complete ? "valid" : "partial",
            measurement: AIFamilyMeasurement(logicalBytes: allocated, allocatedBytes: allocated, privateBytes: nil,
                                             protectedAllocatedBytes: allocated, unknownAllocatedBytes: 0,
                                             sharedRootAllocatedBytes: 0, files: 1, directories: 1),
            categories: categories.map { AICategorySnapshot(id: $0.0, artifactClass: .p1, allocatedBytes: $0.1, logicalBytes: $0.1,
                                                            files: 1, age: nil) },
            age: nil, attribution: nil, uncertainty: [])
    }

    func testBaselineAloneIsInsufficientHistory() {
        let g = AIGrowthAnalyzer.growth(family: .claude, snapshots: [snap(1_000, allocated: 10)], windowDays: nil)
        XCTAssertEqual(g.status, .insufficientHistory)
        XCTAssertTrue(g.scopes.isEmpty, "no growth is manufactured")
        XCTAssertEqual(AIGrowthAnalyzer.growth(family: .claude, snapshots: [], windowDays: 7).status, .insufficientHistory)
    }

    func testGrowthBetweenComparableSnapshotsWithActualDates() throws {
        let g = AIGrowthAnalyzer.growth(family: .claude, snapshots: [
            snap(1_000, allocated: 1_000, categories: [("claude.sessions", 1_000)]),
            snap(2_000, allocated: 1_500, categories: [("claude.sessions", 900), ("claude.debug-logs", 600)]),
        ], windowDays: nil)
        XCTAssertEqual(g.status, .comparable)
        XCTAssertEqual(g.baselineAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(g.currentAt, Date(timeIntervalSince1970: 2_000))
        let fam = try XCTUnwrap(g.scopes.first { $0.scope == "family" })
        XCTAssertEqual(fam.allocated.deltaBytes, 500)
        XCTAssertEqual(fam.allocated.percent ?? 0, 50, accuracy: 0.0001)
        let sessions = try XCTUnwrap(g.scopes.first { $0.scope == "category:claude.sessions" })
        XCTAssertEqual(sessions.allocated.deltaBytes, -100)
        let logs = try XCTUnwrap(g.scopes.first { $0.scope == "category:claude.debug-logs" })
        XCTAssertEqual(logs.note, "appeared")
        XCTAssertNil(logs.allocated.percent)
        XCTAssertEqual(logs.allocated.percentUnavailableReason, "zero_baseline")
        XCTAssertTrue(g.caveats.contains("allocated_delta_is_not_reclaimed_or_consumed_physical_storage"))
    }

    func testVersionAndCatalogChangesStartANewComparabilityWindow() {
        let v = AIGrowthAnalyzer.growth(family: .claude, snapshots: [snap(1_000, allocated: 1), snap(2_000, allocated: 2, version: "2.2.0")],
                                        windowDays: nil)
        XCTAssertEqual(v.status, .notComparable)
        XCTAssertEqual(v.reasons, [.providerVersionChanged])
        let c = AIGrowthAnalyzer.growth(family: .claude, snapshots: [snap(1_000, allocated: 1), snap(2_000, allocated: 2, catalog: "next")],
                                        windowDays: nil)
        XCTAssertEqual(c.reasons, [.rootCatalogChanged])
        let r = AIComparability.reasons(baseline: snap(1_000, allocated: 1),
                                        current: snap(2_000, allocated: 2, roots: ["claude-home", "claude-cli-cache"]))
        XCTAssertEqual(r, [.rootCoverageChanged])
        // After the change, the new window compares with itself again.
        let after = AIGrowthAnalyzer.growth(family: .claude, snapshots: [
            snap(1_000, allocated: 1), snap(2_000, allocated: 2, version: "2.2.0"), snap(3_000, allocated: 5, version: "2.2.0"),
        ], windowDays: nil)
        XCTAssertEqual(after.status, .comparable)
        XCTAssertEqual(after.baselineSnapshotID, "scan_2000")
    }

    func testPartialSnapshotsNeverReplaceTheCompleteBaseline() {
        XCTAssertEqual(AIComparability.reasons(baseline: snap(1_000, allocated: 1), current: snap(2_000, allocated: 9, complete: false)),
                       [.currentPartial])
        let g = AIGrowthAnalyzer.growth(family: .claude, snapshots: [
            snap(1_000, allocated: 100), snap(2_000, allocated: 9, complete: false), snap(3_000, allocated: 150),
        ], windowDays: nil)
        XCTAssertEqual(g.status, .comparable)
        XCTAssertEqual(g.baselineSnapshotID, "scan_1000")
        XCTAssertEqual(g.currentSnapshotID, "scan_3000")
    }

    func testWindowNeedsSuitableHistoryAndNeverExtrapolates() {
        let d = day
        let snaps = [snap(10 * d, allocated: 1), snap(14 * d, allocated: 2), snap(16 * d, allocated: 3)]
        XCTAssertEqual(AIGrowthAnalyzer.growth(family: .claude, snapshots: snaps, windowDays: 30).status, .insufficientHistory)
        let w = AIGrowthAnalyzer.growth(family: .claude, snapshots: snaps, windowDays: 3)
        XCTAssertEqual(w.status, .comparable)
        XCTAssertEqual(w.baselineSnapshotID, "scan_\(Int(10 * d))", "newest comparable snapshot at least 3 days older")
    }

    func testByteDeltaHandlesZeroAndUnavailable() {
        XCTAssertEqual(AIByteDelta.make(0, 0).percentUnavailableReason, "zero_baseline")
        XCTAssertEqual(AIByteDelta.make(0, 0).deltaBytes, 0)
        XCTAssertNil(AIByteDelta.make(nil, 5).deltaBytes)
        XCTAssertEqual(AIByteDelta.make(nil, 5).percentUnavailableReason, "measurement_unavailable")
        XCTAssertNil(AIByteDelta.make(0, UInt64.max).deltaBytes)
    }

    // MARK: Provider version changes

    func testVersionTrackerReportsChangesDisappearanceAndUnknownVersions() {
        var gone = snap(3_000, allocated: 1)
        gone.variants[0].status = .notInstalled
        gone.variants[0].versions = []
        var back = snap(4_000, allocated: 1, version: "")
        back.variants[0].versions = []
        let events = AIVersionTracker.events([snap(1_000, allocated: 1), snap(2_000, allocated: 1, version: "2.2.0"), gone, back])
        let kinds = events.map(\.kind)
        XCTAssertTrue(kinds.contains(.versionChanged))
        XCTAssertTrue(kinds.contains(.disappeared))
        XCTAssertTrue(kinds.contains(.reinstalled))
        XCTAssertTrue(kinds.contains(.unknownVersion))
        let changed = events.first { $0.kind == .versionChanged }
        XCTAssertEqual(changed?.from, ["2.1.337"])
        XCTAssertEqual(changed?.to, ["2.2.0"])
    }
}
