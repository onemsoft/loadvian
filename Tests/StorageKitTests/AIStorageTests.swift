import Darwin
import Foundation
import SRMCore
@testable import StorageKit
import XCTest

/// M8-B focused tests: discovery, root policy, normalization (TD-M8A-01), classification, accounting,
/// cleanup isolation and budgets. Synthetic fixtures only; no real provider data is read.
final class AIStorageTests: XCTestCase {
    private var tree: FixtureTree!
    private var home: String { tree.path("home") }
    private var apps: String { tree.path("Applications") }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        ScanAdmission.isolateForUnitTests()
        tree = try FixtureTree("ai")
        try tree.dir("home")
        try tree.dir("Applications")
    }

    override func tearDown() {
        tree.cleanup()
    }

    // MARK: Fixture helpers

    private func app(_ name: String, id: String, version: String?, build: String? = nil) throws {
        try tree.dir("Applications/\(name)/Contents")
        var info: [String: Any] = ["CFBundleIdentifier": id]
        if let version { info["CFBundleShortVersionString"] = version }
        if let build { info["CFBundleVersion"] = build }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: tree.path("Applications/\(name)/Contents/Info.plist")))
    }

    private func installAll() throws {
        try app("Claude.app", id: "com.anthropic.claudefordesktop", version: "19.9903.1")
        try tree.dir("home/Library/Application Support/Claude/claude-code/2.1.341")
        try tree.dir("home/Library/Application Support/Claude/claude-code-vm/2.1.345")
        try tree.dir("home/Library/Application Support/Claude/claude-code/not-a-version")
        try app("Cursor.app", id: "com.todesktop.230313mzl4w4u92", version: "3.34.8")
        try app("ChatGPT.app", id: "com.openai.codex", version: "26.1209.21633", build: "38623")
        try tree.file("Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", bytes: 10)
        let pkg = try JSONSerialization.data(withJSONObject: ["version": "0.177.0-alpha.2.1"])
        try pkg.write(to: URL(fileURLWithPath: tree.path("Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-package.json")))
        try tree.file("home/.local/share/claude/versions/2.1.337", bytes: 100)
        try tree.dir("home/.local/bin")
        try tree.symlink("home/.local/bin/claude", to: tree.path("home/.local/share/claude/versions/2.1.337"))
    }

    private func discovery(standalone: [String] = []) -> AIProviderDiscovery {
        AIProviderDiscovery(homeDirectory: home, applicationDirectories: [apps], standaloneCodexLocations: standalone)
    }

    private func scan(_ specs: [AIStorageRootSpec], budget: ScanBudget = ScanBudget(),
                      pressure: MemoryPressureState = .normal) async throws -> (roots: [AIResolvedRoot], scans: [AIRootScan]) {
        let roots = AIRootPolicy.resolve(specs, homeDirectory: home)
        let scanner = AIStorageInventoryScanner(pressure: { pressure })
        let scans = try await scanner.scan(roots, budget: budget)
        return (roots, scans)
    }

    private func report(_ discoveries: [AIVariantDiscovery], _ roots: [AIResolvedRoot], _ scans: [AIRootScan]?,
                        budget: ScanBudget = ScanBudget()) -> AIStorageReport {
        AIStorageReportBuilder.build(.init(now: now, families: [], discoveries: discoveries, overrides: [:], roots: roots,
                                           scans: scans, refusal: nil, budget: budget))
    }

    private func spec(_ id: String, _ rel: String, kind: AIRootKind = .directory, owners: [AIProviderVariant] = [.codexCLI],
                      depth: Int = 1, cls: AIArtifactClass = .px) -> AIStorageRootSpec {
        AIStorageRootSpec(id: id, homeRelativePath: rel, kind: kind, owners: owners, groupDepth: depth,
                          defaultCategory: AIArtifactCategory("test.\(id)", cls, "test", .localObservation))
    }

    // MARK: 1–2 Discovery, missing providers and versions

    func testDiscoveryFromSyntheticInstallationsWithoutExecution() throws {
        try installAll()
        try app("Codex.app", id: "com.example.other", version: "9.9")   // wrong bundle id: ignored
        let d = Dictionary(uniqueKeysWithValues: discovery().discover(at: now).map { ($0.variant, $0) })
        XCTAssertEqual(d[.claudeCodeCLI]?.installations.first?.version, "2.1.337")
        XCTAssertEqual(d[.claudeCodeCLI]?.installations.first?.versionSource, "launcher link target")
        XCTAssertEqual(d[.claudeDesktop]?.installations.first?.version, "19.9903.1")
        XCTAssertEqual(d[.claudeDesktop]?.installations.first?.embeddedRuntimeVersions, ["2.1.341", "2.1.345"])
        XCTAssertEqual(d[.claudeDesktop]?.writerVersions, ["19.9903.1", "2.1.341", "2.1.345"])
        XCTAssertEqual(d[.cursorIDE]?.installations.first?.version, "3.34.8")
        XCTAssertEqual(d[.codexDesktop]?.installations.count, 1)
        XCTAssertEqual(d[.codexDesktop]?.installations.first?.build, "38623")
        XCTAssertEqual(d[.codexCLI]?.installations.first?.kind, .embeddedCLI)
        XCTAssertEqual(d[.codexCLI]?.installations.first?.version, "0.177.0-alpha.2.1")
        for v in AIProviderVariant.allCases { XCTAssertEqual(d[v]?.status, .installed, v.rawValue) }
        // Matching exact versions keep the registry evidence.
        XCTAssertEqual(AICompatibilityRegistry.evaluate(d[.claudeDesktop]!).versionMatched, true)
        // Verified only for the exact versions of a complete native real-host run; never for cleanup or attribution.
        XCTAssertEqual(AICompatibilityRegistry.evaluate(d[.claudeCodeCLI]!).status(.metadataInventory), .verified)
        // M8-F.2C production evidence (V-2201, V-2301): metadata inventory verified for every exact version,
        // nothing else promoted.
        for v in AIProviderVariant.allCases {
            let c = AICompatibilityRegistry.evaluate(d[v]!)
            XCTAssertTrue(c.versionMatched, v.rawValue)
            XCTAssertEqual(c.status(.metadataInventory), .verified, v.rawValue)
            XCTAssertEqual(c.status(.rootDiscovery), .partiallyVerified, v.rawValue)
            XCTAssertEqual(c.status(.artifactClassification), .partiallyVerified, v.rawValue)
            XCTAssertEqual(c.status(.projectAttribution), .unsupported, v.rawValue)
            XCTAssertEqual(c.validationDate, "2026-12-12", v.rawValue)
            XCTAssertTrue(c.knownLimitations.contains { $0.contains("known authorized roots only") }, v.rawValue)
        }
        XCTAssertTrue(AICompatibilityRegistry.entries.allSatisfy { e in
            e.evidenceSources.contains { $0.contains("V-2201, V-2301") } })
        XCTAssertTrue(d.values.allSatisfy { AICompatibilityRegistry.evaluate($0).status(.cleanupPlanning) == .unsupported })
    }

    func testMissingProvidersAndUnknownVersionsAreExplicit() throws {
        let none = discovery().discover(at: now)
        XCTAssertTrue(none.allSatisfy { $0.status == .notInstalled && $0.installations.isEmpty })
        for d in none {
            let c = AICompatibilityRegistry.evaluate(d)
            XCTAssertTrue(AICapability.allCases.allSatisfy { c.status($0) == .notInstalled })
        }
        // A launcher that is not a link and a standalone CLI are installed with an unknown version (never executed).
        try tree.file("home/.local/bin/claude", bytes: 10)
        try tree.file("bin/codex", bytes: 10)
        let d = Dictionary(uniqueKeysWithValues: discovery(standalone: [tree.path("bin/codex")]).discover(at: now)
            .map { ($0.variant, $0) })
        XCTAssertEqual(d[.claudeCodeCLI]?.status, .installedVersionUnknown)
        XCTAssertEqual(d[.codexCLI]?.status, .installedVersionUnknown)
        XCTAssertEqual(d[.codexCLI]?.installations.first?.kind, .standaloneCLI)
        let c = AICompatibilityRegistry.evaluate(d[.claudeCodeCLI]!)
        XCTAssertEqual(c.status(.metadataInventory), .untestedVersion)
        XCTAssertEqual(c.status(.cleanupPlanning), .unsupported)
        XCTAssertEqual(c.status(.projectAttribution), .unsupported)
    }

    /// M12: Claude Desktop points the launcher at its own build. Only that exact layout gives a version.
    func testLauncherManagedByClaudeDesktop() throws {
        func version(_ target: String) throws -> String? {
            try? FileManager.default.removeItem(atPath: tree.path("home/.local/bin/claude"))
            try tree.symlink("home/.local/bin/claude", to: target)
            return discovery().discover(at: now).first { $0.variant == .claudeCodeCLI }?.installations.first?.version
        }
        try tree.dir("home/.local/bin")
        let base = "home/Library/Application Support/Claude/claude-code/"
        for v in ["2.1.355", "latest"] { try tree.file(base + v + "/ade3/claude.app/Contents/MacOS/claude", bytes: 10) }
        XCTAssertEqual(try version(tree.path(base + "2.1.355/ade3/claude.app/Contents/MacOS/claude")), "2.1.355")
        XCTAssertNil(try version(tree.path(base + "latest/ade3/claude.app/Contents/MacOS/claude")))
        XCTAssertNil(try version(tree.path(base + "2.1.356/ade3/claude.app/Contents/MacOS/claude")), "the build does not exist")
        XCTAssertNil(try version(tree.path(base + "2.1.355/../claude.app/Contents/MacOS/claude")))
    }

    func testDifferentVersionOrRuntimeIsUntestedNotInherited() throws {
        try app("Cursor.app", id: "com.todesktop.230313mzl4w4u92", version: "3.35.0")
        try app("Claude.app", id: "com.anthropic.claudefordesktop", version: "19.9903.1")
        try tree.dir("home/Library/Application Support/Claude/claude-code/2.1.400")
        let d = Dictionary(uniqueKeysWithValues: discovery().discover(at: now).map { ($0.variant, $0) })
        let cursor = AICompatibilityRegistry.evaluate(d[.cursorIDE]!)
        XCTAssertFalse(cursor.versionMatched)
        XCTAssertEqual(cursor.status(.artifactClassification), .untestedVersion)
        XCTAssertEqual(cursor.installedVersions, ["3.35.0"])
        XCTAssertEqual(AICompatibilityRegistry.evaluate(d[.claudeDesktop]!).status(.metadataInventory), .untestedVersion)
    }

    /// D-301: installed again after the rename it is "Grok Build.app" with the old identifier. Both must match.
    func testTheRenamedCursorIsFound() throws {
        try app("Grok Build.app", id: "com.example.other", version: "9.0")
        XCTAssertEqual(discovery().discover(.cursorIDE, at: now).status, .notInstalled, "the name alone is not enough")
        try app("Grok Build.app", id: "com.todesktop.230313mzl4w4u92", version: "3.36.4")
        let found = discovery().discover(.cursorIDE, at: now)
        XCTAssertEqual(found.installations.map(\.version), ["3.36.4"])
        XCTAssertEqual(found.family, .cursor)
    }

    // MARK: 3–5 Root policy, overrides, single-file roots

    func testRootResolutionNeverFollowsSymlinksAndChecksType() throws {
        try tree.dir("elsewhere")
        try tree.symlink("home/.codex", to: tree.path("elsewhere"))
        try tree.dir("home/.claude.json")      // wrong type for a file root
        try tree.file("home/.cursor", bytes: 1) // wrong type for a directory root
        let roots = AIRootPolicy.resolve(AIRootCatalog.all, homeDirectory: home)
        let by = Dictionary(uniqueKeysWithValues: roots.map { ($0.spec.id, $0) })
        XCTAssertEqual(by["codex-home"]?.resolution, .symbolicLink)
        XCTAssertEqual(by["claude-state-file"]?.resolution, .unexpectedType)
        XCTAssertEqual(by["cursor-home"]?.resolution, .unexpectedType)
        XCTAssertEqual(by["claude-home"]?.resolution, .missing)
        XCTAssertTrue(AIRootCatalog.all.allSatisfy { !$0.homeRelativePath.hasPrefix("/") && !$0.homeRelativePath.contains("..") })
    }

    func testUnsafeEnvironmentOverridesAreRejectedAndNeverScanned() throws {
        try tree.dir("home/.claude")
        try tree.dir("home/projects/app")
        func eval(_ v: String?) -> AIEnvironmentOverride {
            AIRootPolicy.evaluateOverride(variable: "CLAUDE_CONFIG_DIR", value: v, defaultRelativePath: ".claude",
                                          homeDirectory: home)
        }
        XCTAssertEqual(eval(nil).status, .notSet)
        for unsafe in ["", "/", "relative/dir", home, tree.root, "/System/Library", "/tmp/x", home + "/../home",
                       home + "/./.claude", "/Volumes/External/claude"] {
            XCTAssertEqual(eval(unsafe).status, .rejectedUnsafe, unsafe)
        }
        XCTAssertEqual(eval(home + "/.claude").status, .matchesDefault)
        XCTAssertEqual(eval(home + "/.claude/").status, .matchesDefault)
        XCTAssertEqual(eval(home + "/projects/app").status, .unsupported)
        XCTAssertEqual(eval(home + "/does-not-exist").status, .unresolved)
        // The override never adds a root: resolution only ever uses the fixed catalog.
        let roots = AIRootPolicy.resolve(AIRootCatalog.all, homeDirectory: home)
        XCTAssertFalse(roots.contains { $0.path?.hasSuffix("/projects/app") == true })
        XCTAssertEqual(eval(home + "/projects/app").reason, "outside_supported_roots")
    }

    func testSingleFileRootIsMeasuredFromMetadata() async throws {
        try tree.file("home/.claude.json", bytes: 5_000)
        let (roots, scans) = try await scan([AIRootCatalog.claudeStateFile])
        let r = report([], roots, scans)
        let root = try XCTUnwrap(r.roots.first)
        XCTAssertEqual(root.kind, .file)
        XCTAssertEqual(root.measurement.logicalBytes.value, 5_000)
        XCTAssertEqual(root.measurement.stats.files, 1)
        XCTAssertEqual(r.categories.map(\.id), ["claude.account-state"])
        XCTAssertEqual(r.categories.first?.artifactClass, .p0)
    }

    // MARK: 6–9 Normalization (TD-M8A-01), shared roots, hard links, symlinks

    func testDuplicateAndNestedRootsAreCountedOnce() async throws {
        try tree.file("home/outer/a.bin", bytes: 4_096)
        try tree.file("home/outer/inner/b.bin", bytes: 8_192)
        try tree.symlink("home/outer/inner/link", to: "/etc")
        try tree.symlink("home/outer/link", to: "/etc")
        let outer = spec("outer", "outer")
        let inner = spec("inner", "outer/inner", owners: [.codexDesktop])
        let dup = spec("outer-again", "outer", owners: [.codexDesktop])
        let (roots, scans) = try await scan([outer, inner, dup])
        let by = Dictionary(uniqueKeysWithValues: roots.map { ($0.spec.id, $0) })
        XCTAssertEqual(by["outer-again"]?.resolution, .duplicate)
        XCTAssertEqual(by["outer-again"]?.duplicateOf, "outer")
        XCTAssertEqual(by["outer"]?.owners, [.codexCLI, .codexDesktop])
        XCTAssertEqual(by["inner"]?.nestedIn, ["outer"])
        XCTAssertNil(scans.first { $0.rootID == "outer-again" })
        let s = Dictionary(uniqueKeysWithValues: scans.map { ($0.rootID, $0.result) })
        XCTAssertEqual(s["outer"]?.total.logicalBytes, 4_096 + UInt64(("/etc" as String).utf8.count))
        XCTAssertEqual(s["outer"]?.total.stats.symlinks, 1)
        XCTAssertEqual(s["inner"]?.total.stats.symlinks, 1)
        XCTAssertEqual(s["inner"]?.total.stats.files, 1)
        let r = report([], roots, scans)
        XCTAssertEqual(r.totals.measurement.stats.files, 2)
        XCTAssertEqual(r.totals.measurement.stats.symlinks, 2)   // M8-A probe counted these twice
        XCTAssertEqual(r.totals.measurement.completeness.status, .complete)
    }

    func testComponentAwareContainment() {
        XCTAssertTrue(AIRootPolicy.isSameOrDescendant("/a/b/c", of: "/a/b"))
        XCTAssertTrue(AIRootPolicy.isSameOrDescendant("/a/b", of: "/a/b"))
        XCTAssertFalse(AIRootPolicy.isSameOrDescendant("/a/bc", of: "/a/b"))
        XCTAssertFalse(AIRootPolicy.isSameOrDescendant("/a", of: "/a/b"))
    }

    func testSharedRootIsCountedOnceAcrossVariantsAndHardLinksAcrossRoots() async throws {
        try tree.file("home/.codex/sessions/s.jsonl", bytes: 10_000)
        try tree.file("home/.codex/state_5.sqlite", bytes: 20_000)
        try tree.dir("home/Library/Caches/Codex")
        try tree.hardlink("home/Library/Caches/Codex/linked", to: "home/.codex/state_5.sqlite")
        let (roots, scans) = try await scan([AIRootCatalog.codexHome, AIRootCatalog.codexDesktopCaches])
        let r = report([], roots, scans)
        let codexHome = try XCTUnwrap(r.roots.first { $0.id == "codex-home" })
        XCTAssertTrue(codexHome.shared)
        XCTAssertEqual(codexHome.owners, [.codexCLI, .codexDesktop])
        let codex = try XCTUnwrap(r.families.first { $0.family == .codex })
        XCTAssertEqual(codex.measurement.logicalBytes.value, 30_000)
        XCTAssertEqual(codex.measurement.stats.files, 2)
        XCTAssertEqual(codex.measurement.stats.duplicateHardLinks, 1)
        XCTAssertEqual(r.families.count, 3)
        XCTAssertEqual(r.families.first { $0.family == .cursor }?.measurement.completeness.status, .notScanned)
    }

    func testHardLinkTableLimitMakesAccountingUncertain() async throws {
        try tree.file("home/.codex/a", bytes: 10)
        try tree.hardlink("home/.codex/a2", to: "home/.codex/a")
        try tree.file("home/.codex/b", bytes: 10)
        try tree.hardlink("home/.codex/b2", to: "home/.codex/b")
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome], homeDirectory: home)
        let scanner = AIStorageInventoryScanner(pressure: { .normal })
        let scans = try await scanner.scan(roots, budget: ScanBudget(maxHardLinkIdentities: 1))
        let tableFull = await scanner.hardLinkTableFull
        XCTAssertTrue(tableFull)
        XCTAssertTrue(scans[0].result.incompleteReasons.contains("hardlink_table_full"))
        let r = AIStorageReportBuilder.build(.init(now: now, families: [], discoveries: [], overrides: [:], roots: roots,
                                                   scans: scans, refusal: nil, budget: ScanBudget(), hardLinkTableFull: true))
        XCTAssertNil(r.totals.measurement.allocatedBytes.value)
        XCTAssertTrue(r.uncertainty.contains("hardlink_table_full"))
    }

    // MARK: 10–12 Classification, protected accounting, unknown versions

    func testProtectedCategoryDispositions() {
        let codex = AIRootCatalog.codexHome
        func cls(_ key: String, _ root: AIStorageRootSpec = AIRootCatalog.codexHome) -> AIArtifactClass {
            AIArtifactClassifier.category(for: key, in: root, conservative: false).artifactClass
        }
        XCTAssertEqual(cls("auth.json"), .p0)
        XCTAssertEqual(cls("config.toml"), .p0)
        XCTAssertEqual(cls("sessions"), .p1)
        XCTAssertEqual(cls("archived_sessions"), .p1)
        XCTAssertEqual(cls("state_5.sqlite"), .p1)
        XCTAssertEqual(cls("logs_2.sqlite-wal"), .p1)
        XCTAssertEqual(cls("queue_1.sqlite-shm"), .p1)
        XCTAssertEqual(cls("worktrees"), .p1)
        XCTAssertEqual(cls(".tmp"), .p6)
        XCTAssertEqual(cls("..codex-global-state.json.tmp-123"), .p6)
        XCTAssertEqual(cls("log"), .p5)
        XCTAssertEqual(cls("something-new"), .px)
        XCTAssertEqual(cls(""), .px)
        XCTAssertEqual(cls("projects", AIRootCatalog.claudeHome), .p1)
        XCTAssertEqual(cls("file-history", AIRootCatalog.claudeHome), .p2)
        XCTAssertEqual(cls(".credentials.json", AIRootCatalog.claudeHome), .p0)
        XCTAssertEqual(cls("snapshots/stores", AIRootCatalog.cursorSupport), .p2)
        XCTAssertEqual(cls("User/globalStorage", AIRootCatalog.cursorSupport), .p1)
        XCTAssertEqual(cls("User/History", AIRootCatalog.cursorSupport), .p2)
        XCTAssertEqual(cls("vm_bundles", AIRootCatalog.claudeDesktopSupport), .p3)
        // A name such as "cache" or "logs" never implies a weaker class than evidence supports.
        XCTAssertEqual(cls("Cache", AIRootCatalog.cursorSupport), .px)
        XCTAssertNotEqual(cls("cache"), .p4)
        // No rule assigns P4, and every disposition is protected.
        for root in AIRootCatalog.all {
            XCTAssertNotEqual(root.defaultCategory.artifactClass, .p4)
            XCTAssertTrue(root.rules.allSatisfy { $0.category.artifactClass != .p4 })
            XCTAssertEqual(AIArtifactClassifier.disposition(for: root.defaultCategory), .protected)
        }
        // Cursor categories are identified as filesystem observation only.
        XCTAssertTrue(AIRootCatalog.cursorSupport.rules.allSatisfy { $0.category.evidence == .localObservation })
        XCTAssertEqual(codex.overrideVariable, "CODEX_HOME")
    }

    func testProtectedBytesComeFromDispositionsIncludingLogsTemporaryAndUnknown() async throws {
        try tree.file("home/.codex/sessions/s", bytes: 1_000)
        try tree.file("home/.codex/log/l", bytes: 2_000)
        try tree.file("home/.codex/.tmp/t", bytes: 3_000)
        try tree.file("home/.codex/mystery/m", bytes: 4_000)
        try tree.file("home/.codex/auth.json", bytes: 50)
        let (roots, scans) = try await scan([AIRootCatalog.codexHome])
        let r = report([], roots, scans)
        let classes = Set(r.categories.map(\.artifactClass))
        XCTAssertTrue(classes.isSuperset(of: [.p0, .p1, .p5, .p6, .px]))
        XCTAssertTrue(r.categories.allSatisfy { $0.disposition == .protected })
        XCTAssertEqual(r.totals.protectedAllocatedBytes.value, r.totals.measurement.allocatedBytes.value)
        let px = r.categories.filter { $0.artifactClass == .px }.compactMap(\.measurement.allocatedBytes.value).reduce(0, +)
        XCTAssertEqual(r.totals.unknownAllocatedBytes.value, px)
        // Category sums equal the root total: nothing is counted twice across categories.
        let catSum = r.categories.compactMap(\.measurement.allocatedBytes.value).reduce(0, +)
        XCTAssertEqual(catSum, r.totals.measurement.allocatedBytes.value)
        // Report output never contains raw entry names.
        let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(json.contains("mystery"))
    }

    func testUnknownProviderVersionClassifiesConservatively() async throws {
        try tree.file("home/.codex/log/l", bytes: 100)
        try tree.file("home/.codex/.tmp/t", bytes: 100)
        try tree.file("home/.codex/sessions/s", bytes: 100)
        let unknown = AIVariantDiscovery(variant: .codexCLI, family: .codex, status: .installedVersionUnknown,
                                         installations: [AIInstallation(kind: .standaloneCLI, location: "/usr/local/bin/codex",
                                                                        versionSource: "not executed")],
                                         discoveredAt: now, notes: [])
        let (roots, scans) = try await scan([AIRootCatalog.codexHome])
        let r = report([unknown], roots, scans)
        XCTAssertTrue(r.categories.allSatisfy(\.conservative))
        XCTAssertFalse(r.categories.contains { [.p4, .p5, .p6].contains($0.artifactClass) })
        XCTAssertTrue(r.categories.contains { $0.artifactClass == .p1 })
        XCTAssertEqual(AIArtifactClassifier.category(for: "auth.json", in: AIRootCatalog.codexHome, conservative: true)
            .artifactClass, .p0)
    }

    // MARK: 13 Cleanup isolation

    func testAIRootsCannotReachCleanupPlanning() async throws {
        let aiPaths = Set(AIRootCatalog.all.map(\.homeRelativePath))
        XCTAssertTrue(StorageRoot.all.allSatisfy { r in
            !aiPaths.contains { AIRootPolicy.isSameOrDescendant(r.homeRelativePath, of: $0)
                || AIRootPolicy.isSameOrDescendant($0, of: r.homeRelativePath) }
        })
        XCTAssertEqual(StorageRoot.roots(for: Set(StorageCategory.allCases)).count, StorageRoot.all.count)
        for root in AIRootCatalog.all {
            XCTAssertEqual(AIRootOperation.allCases.filter { root.authorizes($0) }, [.metadataInventory])
        }
        try tree.file("home/.codex/x", bytes: 10)
        let (roots, scans) = try await scan([AIRootCatalog.codexHome])
        let r = report([], roots, scans)
        XCTAssertEqual(r.cleanup.capability, "unsupported")
        XCTAssertEqual(r.cleanup.evaluation, "not_evaluated")
        XCTAssertNil(r.totals.candidateBytes.value)
        XCTAssertEqual(r.totals.candidateBytes.validity, .unsupported)
        XCTAssertTrue(r.families.allSatisfy { $0.candidateBytes.value == nil })
    }

    // MARK: 14–15 Missing metrics, partial results, budgets, admission

    func testUnreadableDirectoryMakesResultPartialNotZero() async throws {
        try tree.file("home/.codex/sessions/s", bytes: 100)
        try tree.file("home/.codex/locked/x", bytes: 100)
        chmod(tree.path("home/.codex/locked"), 0)
        let (roots, scans) = try await scan([AIRootCatalog.codexHome])
        let r = report([], roots, scans)
        XCTAssertEqual(r.totals.measurement.completeness.status, .partial)
        XCTAssertTrue(r.totals.measurement.completeness.reasons.contains("permission_denied"))
        XCTAssertNil(r.totals.measurement.allocatedBytes.value)
        XCTAssertNil(r.totals.protectedAllocatedBytes.value)
        XCTAssertEqual(r.totals.measurement.allocatedBytes.validity, .unavailable)
    }

    func testEntryBudgetStopsAndLaterRootsAreNotStarted() async throws {
        for i in 0..<30 { try tree.file("home/.codex/f\(i)", bytes: 1) }
        try tree.file("home/.cursor/x", bytes: 1)
        let (roots, scans) = try await scan([AIRootCatalog.codexHome, AIRootCatalog.cursorHome],
                                            budget: ScanBudget(maxEntries: 10, checkInterval: 1))
        let s = Dictionary(uniqueKeysWithValues: scans.map { ($0.rootID, $0.result) })
        XCTAssertEqual(s["codex-home"]?.stopReason, .entryBudget)
        XCTAssertEqual(s["cursor-home"]?.incompleteReasons, ["not_started"])
        let r = report([], roots, scans)
        XCTAssertEqual(r.scan.stopReason, .entryBudget)
        XCTAssertEqual(r.totals.measurement.completeness.status, .partial)
        XCTAssertNil(r.totals.measurement.logicalBytes.value)
        // A family whose roots never started has no known protected bytes (not 0) (M8-B real-host finding).
        let cursor = try XCTUnwrap(r.families.first { $0.family == .cursor })
        XCTAssertNil(cursor.protectedAllocatedBytes.value)
        XCTAssertNil(cursor.unknownAllocatedBytes.value)
        XCTAssertNil(r.totals.protectedAllocatedBytes.value)
    }

    func testRootDurationsAreNotCumulative() async throws {
        try tree.file("home/.codex/a", bytes: 1)
        try tree.file("home/.cursor/b", bytes: 1)
        let clock = Box<UInt64>(0)
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome, AIRootCatalog.cursorHome], homeDirectory: home)
        let scanner = AIStorageInventoryScanner(pressure: { .normal }, monotonicNanoseconds: {
            clock.update { $0 += 1_000_000_000 }   // every reading advances one second
            return clock.value
        })
        let scans = try await scanner.scan(roots, budget: ScanBudget(maxDurationSeconds: 600))
        let r = report([], roots, scans)
        let perRoot = scans.map(\.result.durationSeconds)
        XCTAssertEqual(r.scan.durationSeconds ?? 0, perRoot.reduce(0, +), accuracy: 0.001)
        XCTAssertLessThan(perRoot[1], Double(clock.value) / 1e9)   // own time, not time since the scan began
    }

    func testPressureAndConcurrentScanAreRefusedBeforeTraversal() async throws {
        try tree.file("home/.codex/x", bytes: 1)
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome], homeDirectory: home)
        do {
            _ = try await AIStorageInventoryScanner(pressure: { .warning }).scan(roots, budget: ScanBudget())
            XCTFail("expected refusal")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
        }
        XCTAssertTrue(ScanAdmission.shared.tryAcquire())
        defer { ScanAdmission.shared.release() }
        do {
            _ = try await AIStorageInventoryScanner(pressure: { .normal }).scan(roots, budget: ScanBudget())
            XCTFail("expected refusal")
        } catch {
            XCTAssertEqual(error.message, ScanAdmission.busy.message)
        }
        let storage = StorageScanner(pressure: { .normal })
        do {
            _ = try await storage.scan([], budget: ScanBudget())
            XCTFail("developer storage scan must share the admission")
        } catch {
            XCTAssertEqual(error.code, .unsafeConditions)
        }
    }

    func testCancellationStopsWithPartialResult() async throws {
        for i in 0..<50 { try tree.file("home/.codex/d/f\(i)", bytes: 1) }
        let roots = AIRootPolicy.resolve([AIRootCatalog.codexHome], homeDirectory: home)
        let task = Task { () -> [AIRootScan] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AIStorageInventoryScanner(pressure: { .normal }).scan(roots, budget: ScanBudget(checkInterval: 1))
        }
        let scans = try await task.value
        XCTAssertEqual(scans.first?.result.stopReason, .cancelled)
        XCTAssertGreaterThanOrEqual(scans.first?.result.durationSeconds ?? -1, 0)
        XCTAssertFalse(ScanAdmission.shared.isHeld)
    }
}
