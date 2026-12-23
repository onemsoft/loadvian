import Foundation
@testable import ProviderKit
import SRMCore
import XCTest

/// H-01 (M9-R1): the real verifier on real files. The "tool" is a small script that leaves a trace when it runs.
final class SimSlimTrustTests: XCTestCase {
    private var base: String!
    private var trace: String { base + "/ran" }
    private var installed: String { base + "/bin/simslim" }
    private var tools: String { base + "/tools" }
    private let profiles = #"[{"id":"widgets","name":"W","labels":["com.apple.a"]}]"#

    override func setUpWithError() throws {
        let tmp = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(tmp) }
        base = String(cString: tmp) + "/trust-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: base + "/bin", withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: base) }

    private func script(_ name: String) -> Data {
        Data("#!/bin/sh\necho \(name) $1 >> '\(trace)'\n[ \"$1\" = profiles ] && printf '%s' '\(profiles)'\nexit 0\n".utf8)
    }

    private func write(_ data: Data, _ path: String, mode: Int = 0o755) throws {
        try? FileManager.default.removeItem(atPath: path)
        try data.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    private func identity() -> OptimizationToolIdentity {
        OptimizationToolIdentity(version: "0.16.0", executableSHA256: SimSlimTrust.sha256(script("good")),
                                 catalogSHA256: SimSlimTrust.sha256(Data(profiles.utf8)))
    }

    private var trust: SimSlimTrust { SimSlimTrust(releases: [identity()], directory: tools) }

    private var optimizer: SessionOptimizer {
        let runner = ProcessCommandRunner()
        return SessionOptimizer(runner: runner, provider: SimSlimProvider(runner: runner, candidates: [installed], trust: trust),
                                sessions: { _ in nil }, storeRoot: base)
    }

    private var runs: [String] { ((try? String(contentsOfFile: trace, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    func testAReplacedToolOrCopyNeverRuns() async throws {
        try write(script("good"), installed)
        let catalog = try await optimizer.catalog().get()
        XCTAssertEqual(catalog.tool, identity())
        XCTAssertEqual(runs, ["good profiles"])

        // The installed file is replaced, with the same name and version text.
        try write(script("evil"), installed)
        let replaced = await optimizer.catalog()
        XCTAssertEqual(replaced, .failure(.incompatible))
        // The private copy itself is changed: noticed before the next start, and not repaired from a foreign file.
        let copy = try XCTUnwrap(trust.verifiedCopy(identity(), source: nil))
        try write(script("evil"), copy, mode: 0o500)
        XCTAssertNil(trust.verifiedCopy(identity(), source: installed))
        XCTAssertEqual(runs, ["good profiles"])
        // The verified file is back: a new copy is made.
        try write(script("good"), installed)
        _ = try await optimizer.catalog().get()
        XCTAssertEqual(runs, ["good profiles", "good profiles"])
    }

    func testUnknownOrUnsafeFilesAreNotIdentified() throws {
        XCTAssertNil(trust.identify(installed), "missing")
        try write(script("other"), installed)
        XCTAssertNil(trust.identify(installed), "unknown digest")
        for mode in [0o775, 0o757, 0o644] {
            try write(script("good"), installed, mode: mode)
            XCTAssertNil(trust.identify(installed), "mode \(String(mode, radix: 8))")
        }
        try write(script("good"), installed)
        XCTAssertEqual(trust.identify(installed), identity())
        let link = base + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: installed)
        XCTAssertEqual(trust.identify(link), identity(), "package managers install links; the resolved file counts")
        XCTAssertNil(trust.identify(base + "/bin"), "a folder")
        XCTAssertNil(trust.verifiedCopy(OptimizationToolIdentity(version: "9", executableSHA256: "x", catalogSHA256: "y"), source: installed))
    }

    func testThePrivateFolderMustBePrivate() throws {
        try write(script("good"), installed)
        try FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        XCTAssertNil(trust.verifiedCopy(identity(), source: installed), "others can enter the folder")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tools)
        let copy = try XCTUnwrap(trust.verifiedCopy(identity(), source: installed))
        let mode = try FileManager.default.attributesOfItem(atPath: copy)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o500)
        try FileManager.default.removeItem(atPath: tools)
        try FileManager.default.createDirectory(atPath: base + "/elsewhere", withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: tools, withDestinationPath: base + "/elsewhere")
        XCTAssertNil(trust.verifiedCopy(identity(), source: installed), "a linked folder")
    }
}
