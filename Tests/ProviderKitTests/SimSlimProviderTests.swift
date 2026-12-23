import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

/// Records every spec it receives and answers from a table keyed by label.
private final class RecordingRunner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var _specs: [CommandSpec] = []
    var answers: [String: Result<CommandResult, CommandError>]
    init(_ answers: [String: Result<CommandResult, CommandError>]) { self.answers = answers }
    var specs: [CommandSpec] { lock.withLock { _specs } }
    func run(_ spec: CommandSpec) async throws -> CommandResult {
        lock.withLock { _specs.append(spec) }
        guard let a = answers[spec.label] else { throw CommandError.spawnFailed(label: spec.label, detail: "unexpected") }
        return try a.get()
    }
}

private func ok(_ label: String, _ text: String) -> Result<CommandResult, CommandError> {
    .success(CommandResult(label: label, termination: .exited(0), stdout: Data(text.utf8), stderr: Data()))
}

// Synthetic fixtures in the upstream v0.16.0 JSON shape (fields from profiles.go / features.go).
private let profilesJSON = """
[
  {"id": "widgets", "name": "Widgets & Wallpaper", "description": "d", "downside": "x", "approxMemoryMB": 675,
   "labels": ["com.apple.chronod", "com.apple.liveactivitiesd"], "serviceDescriptions": {"com.apple.chronod": "t"}},
  {"id": "store", "name": "Store", "description": "d", "downside": "x", "approxMemoryMB": 120,
   "labels": ["com.apple.storekitd", "com.apple.apsd"], "serviceDescriptions": {},
   "alwaysEnabled": [{"label": "com.apple.example", "reason": "r"}]},
  {"id": "icloud", "name": "iCloud", "description": "d", "downside": "x", "approxMemoryMB": 90,
   "labels": ["com.apple.cloudd"], "serviceDescriptions": {}}
]
"""
private let featuresJSON = """
[{"id": "push", "name": "Push notifications", "labels": ["com.apple.apsd"]},
 {"id": "app-store", "name": "App Store", "labels": ["com.apple.appstored"]}]
"""
private let exe = "/opt/homebrew/bin/simslim"
private let udid = "FA4E0000-0000-4000-8000-000000000001"

/// Every file is the verified release, except the ones named here. The "private copy" is the file itself.
struct FakeTrust: SimSlimVerifying {
    var identity = OptimizationToolIdentity(version: "0.16.0", executableSHA256: "e", catalogSHA256: "c")
    var untrusted: Set<String> = []
    var kept = false
    func identify(_ path: String) -> OptimizationToolIdentity? { untrusted.contains(path) ? nil : identity }
    func verifiedCopy(_ i: OptimizationToolIdentity, source: String?) -> String? { i == identity ? "/opt/homebrew/bin/simslim" : nil }
    func retained() -> OptimizationToolIdentity? { kept ? identity : nil }

    static func catalog(_ profiles: String, untrusted: Set<String> = [], kept: Bool = false) -> FakeTrust {
        FakeTrust(identity: OptimizationToolIdentity(version: "0.16.0", executableSHA256: "e",
                                                     catalogSHA256: SimSlimTrust.sha256(Data(profiles.utf8))), untrusted: untrusted, kept: kept)
    }
}

private func provider(_ runner: RecordingRunner, installed: Set<String> = [exe], configured: String? = nil,
                      trust: FakeTrust = .catalog(profilesJSON)) -> SimSlimProvider {
    SimSlimProvider(runner: runner, configuredPath: configured, homeDirectory: "/Users/someone", trust: trust,
                    isExecutable: { installed.contains($0) })
}

final class SimSlimProviderTests: XCTestCase {
    func testNotInstalled() async {
        let runner = RecordingRunner([:])
        let s = await provider(runner, installed: []).status(includeCatalog: true)
        XCTAssertEqual(s.availability, .notInstalled)
        XCTAssertEqual(s.errors.first?.code, .providerUnavailable)
        XCTAssertTrue(runner.specs.isEmpty, "nothing is executed when absent")
        XCTAssertTrue(s.capabilities.filter(\.mutates).allSatisfy { !$0.enabled })
        XCTAssertTrue(s.readOnly)
    }

    func testAvailableTestedVersionWithCatalog() async throws {
        let runner = RecordingRunner(["simslim profiles --json": ok("p", profilesJSON),
                                      "simslim doctor --list --json": ok("d", featuresJSON)])
        let s = await provider(runner).status(includeCatalog: true)
        XCTAssertEqual(s.availability, .available)
        XCTAssertEqual(s.version, "0.16.0")
        XCTAssertEqual(s.compatibility, .tested)
        XCTAssertEqual(s.categories?.map(\.id), ["widgets", "store", "icloud"])
        XCTAssertEqual(s.categories?.first?.labelCount, 2)
        XCTAssertEqual(s.features?.map(\.id), ["push", "app-store"])
        XCTAssertTrue(s.errors.isEmpty)
        // Exactly the two allow-listed read-only argv vectors, absolute executable, bounded.
        XCTAssertEqual(runner.specs.map(\.arguments), [["profiles", "--json"], ["doctor", "--list", "--json"]])
        XCTAssertTrue(runner.specs.allSatisfy { $0.executablePath == exe && $0.timeout <= .seconds(10) })
        let enabled = Set(s.capabilities.filter(\.enabled).map(\.operation))
        XCTAssertEqual(enabled, [.version, .listProfiles, .listFeatures])
        XCTAssertEqual(s.capabilities.first { $0.operation == .optimize }?.disabledReason, "user_approval_required")
        XCTAssertEqual(s.capabilities.first { $0.operation == .watch }?.disabledReason, "mutation_disabled_phase_02")
        XCTAssertEqual(s.capabilities.first { $0.operation == .deviceStatus }?.disabledReason, "device_read_pending_validation")
    }

    /// H-01: a file that is not the verified release is not executed at all, not even for its version.
    func testAnUnverifiedExecutableIsNeverRun() async {
        let runner = RecordingRunner([:])
        let s = await provider(runner, trust: .catalog(profilesJSON, untrusted: [exe], kept: true)).status(includeCatalog: true)
        XCTAssertEqual(s.availability, .incompatible)
        XCTAssertNil(s.version)
        XCTAssertEqual(s.errors.first?.code, .providerIncompatible)
        XCTAssertTrue(runner.specs.isEmpty)
        XCTAssertFalse(s.capabilities.contains { $0.enabled })
        let known = await provider(runner).status(includeCatalog: false)
        XCTAssertEqual(known.version, "0.16.0", "the version follows from the digest")
        XCTAssertTrue(runner.specs.isEmpty)
    }

    func testErrorsAreNormalized() async {
        let features = ok("d", featuresJSON)
        let timeout = RecordingRunner(["simslim profiles --json": .failure(.timedOut(label: "simslim profiles --json", timeoutMilliseconds: 10_000)),
                                       "simslim doctor --list --json": features])
        let t = await provider(timeout).status(includeCatalog: true)
        XCTAssertEqual(t.errors.first?.code, .commandTimedOut)
        let failed = RecordingRunner(["simslim profiles --json": .success(CommandResult(label: "v", termination: .exited(2), stdout: Data(), stderr: Data("boom".utf8))),
                                      "simslim doctor --list --json": features])
        let s = await provider(failed).status(includeCatalog: true)
        XCTAssertEqual(s.errors.first?.code, .commandFailed)
        XCTAssertNil(s.categories)
        let badJSON = RecordingRunner(["simslim profiles --json": ok("p", "{not json"), "simslim doctor --list --json": ok("d", "[]")])
        for trust in [FakeTrust.catalog("{not json"), .catalog(profilesJSON)] {
            let s2 = await provider(badJSON, trust: trust).status(includeCatalog: true)
            XCTAssertEqual(s2.availability, .available)
            XCTAssertEqual(s2.errors.first?.code, .invalidOutput)
            XCTAssertNil(s2.categories)
        }
    }

    func testExecutableResolution() async {
        let runner = RecordingRunner(["simslim --version": ok("v", "simslim 0.16.0")])
        let gopath = "/Users/someone/go/bin/simslim"
        let s = await provider(runner, installed: [gopath]).status(includeCatalog: false)
        XCTAssertEqual(s.executable, "~/go/bin/simslim", "home directory is sanitized")
        let rel = await provider(RecordingRunner([:]), configured: "simslim").status(includeCatalog: false)
        XCTAssertEqual(rel.availability, .error, "relative configured path rejected")
        let other = await provider(RecordingRunner([:]), configured: "/bin/sh").status(includeCatalog: false)
        XCTAssertEqual(other.availability, .error, "a different executable name is rejected")
    }

    func testVersionParsing() {
        XCTAssertEqual(SimSlimProvider.parseVersion("simslim 0.16.0\n"), "0.16.0")
        XCTAssertEqual(SimSlimProvider.parseVersion("simslim v0.16.1"), "0.16.1")
        XCTAssertEqual(SimSlimProvider.parseVersion("simslim dev"), "dev")
        XCTAssertNil(SimSlimProvider.parseVersion("something else"))
        XCTAssertNil(SimSlimProvider.parseVersion(""))
        XCTAssertEqual(SimSlimProvider.compatibility(of: "dev"), .unknown)
        XCTAssertEqual(SimSlimProvider.compatibility(of: "0.15.9"), .untestedOlder)
        XCTAssertEqual(SimSlimProvider.compatibility(of: "1.0.0"), .untestedNewer)
        XCTAssertEqual(SimSlimProvider.compatibility(of: "0.16.7"), .tested)
    }

    func testRuntimePersistenceGate() {
        XCTAssertEqual(SimSlimProvider.persistence(platform: "iOS", version: "18.5"), .persistent)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "iOS", version: "18.4"), .sessionOnly)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "iOS", version: "27.2"), .persistent)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "watchOS", version: "11.5"), .persistent)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "watchOS", version: "11.4"), .sessionOnly)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "visionOS", version: "2.5"), .persistent)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "tvOS", version: "17.0"), .sessionOnly)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "macOS", version: "15.0"), .unsupported)
        XCTAssertEqual(SimSlimProvider.persistence(platform: "iOS", version: "x"), .unknown)
        XCTAssertEqual(SimSlimProvider.persistence(platform: nil, version: nil), .unknown)
    }

    func testPlansAreDataOnly() throws {
        let p = SimSlimProvider(runner: RecordingRunner([:]))
        let catalog = try SimSlimProvider.parseCategories(Data(profilesJSON.utf8)).get()
        let plan = try p.optimizationPlan(udid: udid.lowercased(), keepCategories: ["store"], runtimePlatform: "iOS",
                                          runtimeVersion: "17.5", catalog: catalog).get()
        XCTAssertEqual(plan.udid, udid)
        XCTAssertEqual(plan.disableCategories, ["widgets", "icloud"])
        XCTAssertEqual(plan.persistence, .sessionOnly)
        XCTAssertEqual(plan.upstreamCommandPreview, ["simslim", "on", "--except", "store", "--no-reboot", udid])
        XCTAssertTrue(plan.requiresAuthorization)
        XCTAssertFalse(plan.executable)
        guard case .failure(let e) = p.optimizationPlan(udid: "not-a-udid", keepCategories: [], runtimePlatform: nil,
                                                         runtimeVersion: nil, catalog: catalog) else { return XCTFail() }
        XCTAssertEqual(e.code, .invalidIdentifier)
        guard case .failure(let e2) = p.optimizationPlan(udid: udid, keepCategories: ["store; rm -rf"], runtimePlatform: nil,
                                                          runtimeVersion: nil, catalog: catalog) else { return XCTFail() }
        XCTAssertEqual(e2.code, .usage)
        let restore = try p.restorationPlan(udid: udid).get()
        XCTAssertEqual(restore.upstreamCommandPreview, ["simslim", "off", udid])
        XCTAssertFalse(restore.executable)
    }

    func testUDIDValidation() {
        XCTAssertEqual(SimSlimProvider.canonicalUDID(udid.lowercased()), udid)
        XCTAssertNil(SimSlimProvider.canonicalUDID(udid + " "))
        XCTAssertNil(SimSlimProvider.canonicalUDID("FA4E0000-0000-4000-8000-00000000000G"))
        XCTAssertNil(SimSlimProvider.canonicalUDID("--help"))
        XCTAssertNil(SimSlimProvider.canonicalUDID(""))
    }

    func testCatalogIDValidation() {
        XCTAssertTrue(SimSlimProvider.isValidCatalogID("app-store"))
        XCTAssertFalse(SimSlimProvider.isValidCatalogID("App Store"))
        XCTAssertFalse(SimSlimProvider.isValidCatalogID("--keep"), "must start with a letter")
        let bad = Data(#"[{"id":"x y","name":"n"}]"#.utf8)
        guard case .failure(let e) = SimSlimProvider.parseCategories(bad) else { return XCTFail() }
        XCTAssertEqual(e.code, .invalidOutput)
    }

    func testCompatibilityMatrixIsEvidenceBased() {
        let lw = CompatibilityProfiles.lightweightDevelopment
        let required = ["SwiftUI", "UIKit", "SpriteKit", "StoreKit", "Push", "Local notifications", "CloudKit",
                        "Core Location", "MapKit", "Widgets", "Live Activities", "Background tasks", "Accessibility",
                        "Photos", "WebKit", "Networking"]
        for r in required {
            XCTAssertTrue(lw.entries.contains { $0.capability.hasPrefix(r) }, "matrix covers \(r)")
        }
        XCTAssertFalse(lw.entries.contains { $0.status == .verifiedCompatible }, "nothing verified on device yet")
        for entry in lw.entries where entry.status == .verifiedAffected {
            XCTAssertFalse(entry.daemons.isEmpty, "\(entry.capability) cites its daemon")
        }
        XCTAssertTrue(lw.entries.allSatisfy { !$0.evidence.isEmpty })
        XCTAssertTrue(CompatibilityProfiles.standard.entries.isEmpty)
    }
}
