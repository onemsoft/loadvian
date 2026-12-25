import Foundation
import IPCKit
import SRMCore
@testable import SRMCLI
@testable import StorageKit
import Synchronization
import XCTest

/// M21-F: the service around the removal, with a synthetic Next.js project and a coordination that only records.
final class ArtifactCleanupTests: XCTestCase {
    final class Fake: ArtifactCoordination {
        let calls = Mutex<[String]>([])
        let refuse: String?
        /// Runs when the service would answer `begin`: something changes between the hold and the removal.
        let atBegin: (@Sendable () -> Void)?
        init(refuse: String? = nil, atBegin: (@Sendable () -> Void)? = nil) { (self.refuse, self.atBegin) = (refuse, atBegin) }
        func log(_ s: String) { calls.withLock { $0.append(s) } }

        static func op(_ target: String, _ state: CleanupReservationState = .reserved) -> CleanupReservation {
            CleanupReservation(id: "cln_1", kind: .derivedData, target: target, planId: "p", operation: .deleteDeveloperArtifact, state: state, generation: "g", appInstanceId: "a", createdAt: Date(), expiresAt: nil)
        }

        func reserve(_ target: ArtifactTarget, planID: String) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            log("reserve")
            return refuse == "reserve" ? .failure(.init(code: nil)) : .success(Self.op(target.holdTarget))
        }
        func begin(_ r: CleanupReservation, identity: CleanupIdentityRecord?) async -> Result<CleanupReservation, CleanupReservationRefusal> {
            log("begin")
            atBegin?()
            return refuse == "begin" ? .failure(.init(code: nil)) : .success(r)
        }
        func finish(_ id: String, outcome: CleanupFinishOutcome, reason: String?) async -> CleanupReportAck {
            log("finish \(outcome.rawValue)")
            return .acknowledged
        }
        func reconcile(_ id: String, resolution: CleanupResolution) async -> Result<Void, CleanupReservationRefusal> {
            log("reconcile \(resolution.rawValue)")
            return .success(())
        }
    }

    var root = ""
    var target: ArtifactTarget { .init(provider: .nextJS, project: root + "/web", container: root + "/web", name: ".next") }
    var journal: ArtifactJournal { ArtifactJournal(home: root) }

    override func setUpWithError() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("artc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let r = try XCTUnwrap(realpath(d.path, nil))
        root = String(cString: r)
        free(r)
        for (p, t) in [("package.json", #"{"dependencies": {"next": "16"}}"#), (".next/build-manifest.json", #"{"pages": {}}"#), (".next/server/a.js", "a"), (".next/static/b.js", "b")] {
            let u = URL(fileURLWithPath: root + "/web/" + p)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(t.utf8).write(to: u)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    func guardian(_ use: OpenUse = .none) -> ArtifactGuard {
        let later = Date().addingTimeInterval(7_200)
        return ArtifactGuard(openUse: { _ in use }, busy: { _ in nil }, now: { later })
    }

    func service(_ f: Fake, released: Set<String> = ["next_build"], _ g: ArtifactGuard? = nil) -> ArtifactCleanup {
        ArtifactCleanup(guardian: g ?? guardian(), coordination: f, journal: journal, released: released, freeBytes: { _ in 1_000 })
    }

    var exists: Bool { FileManager.default.fileExists(atPath: target.path + "/server/a.js") }

    func testEveryKindIsClosed() async throws {
        XCTAssertEqual(CleanupReleaseGate.developerArtifacts, [])
        for p in ArtifactProvider.allCases {
            XCTAssertFalse(CleanupReleaseGate.grants(.deleteDeveloperArtifact, target: p.rawValue + ":" + String(repeating: "a", count: 64), in: .default))
        }
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        let s = ArtifactCleanup(guardian: guardian(), coordination: f, journal: journal)
        let o = await s.run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("not_released"))
        XCTAssertEqual(f.calls.withLock { $0 }, [], "the service is not even asked")
        XCTAssertTrue(exists)
    }

    func testOneApprovalRemovesOnce() async throws {
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target), id = try XCTUnwrap(r.identity), ok = try XCTUnwrap(a.grant(r))
        guard case .removed(let stats, 1_000, 1_000) = await service(f).run(id, approval: ok, in: a) else { return XCTFail("not removed") }
        XCTAssertGreaterThan(stats.deleted, 0)
        XCTAssertFalse(exists)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/web/package.json"))
        XCTAssertEqual(f.calls.withLock { $0 }, ["reserve", "begin", "finish completed"])
        XCTAssertEqual(journal.load("cln_1")?.phase, .finished)
        let again = await service(f).run(id, approval: ok, in: a)
        XCTAssertEqual(again, .refused("approval_invalid"))
    }

    func testAnApprovalOfSomethingElseOrWithAnObstacleIsNone() async throws {
        XCTAssertNil(SingleUseApprovals().grant(guardian(.inUse).review(target)))
        let f = Fake(), a = SingleUseApprovals(), r = guardian().review(target)
        var other = try XCTUnwrap(r.identity)
        other.manifest += "x"
        let o = await service(f).run(other, approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("approval_invalid"))
        XCTAssertTrue(exists)
    }

    func testARefusalOfTheServiceChangesNothing() async throws {
        for step in ["reserve", "begin"] {
            let f = Fake(refuse: step), a = SingleUseApprovals(), r = guardian().review(target)
            let o = await service(f).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
            XCTAssertEqual(o, .refused("service_unavailable"))
            XCTAssertTrue(exists, step)
            XCTAssertEqual(f.calls.withLock { $0 }, step == "reserve" ? ["reserve"] : ["reserve", "begin", "finish not_started"])
        }
    }

    func testAChangeWhileTheServiceAnswersStops() async throws {
        let path = target.path
        let f = Fake(atBegin: { try? Data("new".utf8).write(to: URL(fileURLWithPath: path + "/server/new.js")) }), a = SingleUseApprovals(), r = guardian().review(target)
        let o = await service(f).run(try XCTUnwrap(r.identity), approval: try XCTUnwrap(a.grant(r)), in: a)
        XCTAssertEqual(o, .refused("content_changed"))
        XCTAssertTrue(exists)
        XCTAssertEqual(f.calls.withLock { $0 }.last, "finish not_started")
    }

    func testAnInterruptionIsSettledFromTheRecordOnly() async throws {
        let id = try XCTUnwrap(guardian().review(target).identity), f = Fake(), op = Fake.op(target.holdTarget, .uncertain)
        let without = await service(f).recover(op)
        XCTAssertEqual(try without.get(), .unknown("record_missing"))
        XCTAssertTrue(journal.save(ArtifactRecord(id: "cln_1", identity: id, phase: .prepared)))
        let foreign = await service(f).recover(Fake.op("next_build:" + String(repeating: "0", count: 64), .uncertain))
        XCTAssertEqual(try foreign.get(), .unknown("record_missing"), "the record is of another folder")
        let same = await service(f).recover(op)
        XCTAssertEqual(try same.get(), .notApplied)
        XCTAssertEqual(f.calls.withLock { $0 }, ["reconcile not_applied"])
        XCTAssertTrue(exists)
    }

    func testTheCommandOnlyReads() async throws {
        let help = await ArtifactCLI.run(["artifacts", root + "/web", "--execute"], .live(), guardian: guardian(), temporary: root)
        XCTAssertEqual(help.exitCode, .usage)
        XCTAssertTrue(exists)
    }
}
