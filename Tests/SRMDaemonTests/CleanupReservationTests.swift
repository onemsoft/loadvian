import Foundation
import IPCKit
import LeaseKit
import SRMCore
@testable import SRMDaemon
import XCTest

/// M7-B (protocol v5): cleanup reservations. In-memory only; the daemon deletes nothing.
final class CleanupReservationTests: XCTestCase {
    static let dd = "App-abcdefghijklmnopqrstuvwxyzab"
    static let udid = "5F1C0000-0000-4000-8000-00000000000A"
    let idle = CleanupReservationBook.WorkFacts(managedDevices: [], leasedDevice: false, deviceBusy: false, activeWorkloads: 0)

    func failure(_ body: () throws -> Void) -> LeaseReasonCode? {
        do { try body(); return nil } catch { return (error as? LeaseFailure)?.code }
    }

    func testReservationsRefuseActiveWorkManagedDevicesConflictsAndBadTargets() throws {
        let clock = ManualClock()
        let book = CleanupReservationBook(clock: clock)
        let dd = CleanupReserveParams(kind: .derivedData, target: Self.dd, planId: "plan-1")
        let sim = CleanupReserveParams(kind: .simulator, target: Self.udid, planId: "plan-1")

        var busy = idle
        busy.activeWorkloads = 1
        XCTAssertEqual(failure { _ = try book.reserve(dd, facts: busy) }, .cleanupActiveWork)
        var leased = idle
        leased.leasedDevice = true
        XCTAssertEqual(failure { _ = try book.reserve(sim, facts: leased) }, .cleanupActiveWork)
        var deviceBusy = idle
        deviceBusy.deviceBusy = true
        XCTAssertEqual(failure { _ = try book.reserve(sim, facts: deviceBusy) }, .cleanupActiveWork)
        let managed = CleanupReservationBook.WorkFacts(managedDevices: [Self.udid], leasedDevice: false, deviceBusy: false,
                                                       activeWorkloads: 0)
        XCTAssertEqual(failure { _ = try book.reserve(sim, facts: managed) }, .cleanupTargetManaged)

        for bad in ["../x", "ModuleCache.noindex", ".hidden-abcdefghijklmnopqrstuvwxyzab", "A/B-abcdefghijklmnopqrstuvwxyzab"] {
            XCTAssertEqual(failure { _ = try book.reserve(CleanupReserveParams(kind: .derivedData, target: bad, planId: "p"),
                                                         facts: idle) }, .invalidIdentifier, bad)
        }
        XCTAssertEqual(failure { _ = try book.reserve(CleanupReserveParams(kind: .simulator, target: Self.udid.lowercased(),
                                                                          planId: "p"), facts: idle) }, .invalidIdentifier)

        let r = try book.reserve(dd, facts: idle)
        XCTAssertEqual(failure { _ = try book.reserve(dd, facts: idle) }, .cleanupReservationConflict)
        XCTAssertTrue(book.blocksWorkloads())
        XCTAssertTrue(book.release(r.id))
        XCTAssertFalse(book.release(r.id), "released once")
        XCTAssertFalse(book.blocksWorkloads())

        _ = try book.reserve(CleanupReserveParams(kind: .simulator, target: Self.udid, planId: "p", ttlSeconds: 999), facts: idle)
        XCTAssertTrue(book.blocksDevice(Self.udid))
        clock.advance(seconds: Double(CleanupReservationBook.maxTTLSeconds) + 1)
        XCTAssertFalse(book.blocksDevice(Self.udid), "TTL is clamped to 120 s and expires")
    }

    func router(trusted: TrustedSurfacePolicy, book: CleanupReservationBook) -> RequestRouter {
        let authority = LeaseAuthority(store: nil, recovery: nil, clock: ManualClock(), timing: .standard, namespaceKind: .test,
                                       probe: FixtureWorkloadProbe(), instanceId: "ins_t", restart: nil)
        return RequestRouter(authority: authority, snapshots: SnapshotCache(sources: .none, clock: ManualClock()),
                             limits: .standard, trustedSurface: trusted, cleanup: book,
                             status: { DaemonServer.placeholderStatus() })
    }

    func code(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        return err["code"] as? String
    }

    let peer = PeerCredentials(uid: getuid(), gid: getgid(), pid: getpid(), pidStartMicroseconds: nil)

    func reserveRequest(surface: String = "app", v: Int = 5) -> Data {
        Data(#"{"v":\#(v),"id":"r1","method":"cleanup.reserve","params":{"kind":"derived_data","target":"\#(Self.dd)","planId":"plan-1","surface":"\#(surface)"}}"#.utf8)
    }

    func testOnlyTheVerifiedAppCanReserveAndReservationsHoldBackNewWork() throws {
        let book = CleanupReservationBook(clock: ManualClock())
        var ctx = ConnectionContext(id: 1, peer: peer)

        // MCP/agent connections and the CLI are never trusted for cleanup, whatever they claim.
        for policy in [TrustedSurfacePolicy.refuseAll, TrustedSurfacePolicy { _ in .trusted(.cli) }] {
            XCTAssertEqual(code(router(trusted: policy, book: book).handle(reserveRequest(), context: &ctx).payload),
                           "untrusted_approval_surface")
        }
        let app = router(trusted: TrustedSurfacePolicy { _ in .trusted(.app) }, book: book)
        XCTAssertEqual(code(app.handle(reserveRequest(surface: "cli"), context: &ctx).payload), "untrusted_approval_surface",
                       "claimed surface must match the verified one")
        XCTAssertEqual(code(app.handle(reserveRequest(v: 4), context: &ctx).payload), "method_requires_newer_protocol")
        XCTAssertEqual(book.count, 0)

        let out = app.handle(reserveRequest(), context: &ctx).payload
        XCTAssertNil(code(out))
        XCTAssertEqual(book.count, 1)
        let start = Data(#"{"v":5,"id":"w1","method":"workload.start","params":{"request_id":"q","workload_id":"wl_1"}}"#.utf8)
        XCTAssertEqual(code(app.handle(start, context: &ctx).payload), "cleanup_reserved")
        let submit = Data(#"{"v":5,"id":"w2","method":"workload.submit","params":{}}"#.utf8)
        XCTAssertEqual(code(app.handle(submit, context: &ctx).payload), "cleanup_reserved")

        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        let id = try XCTUnwrap(((obj["result"] as? [String: Any])?["reservation"] as? [String: Any])?["id"] as? String)
        let release = Data(#"{"v":5,"id":"x","method":"cleanup.release","params":{"reservationId":"\#(id)","surface":"app"}}"#.utf8)
        XCTAssertNil(code(app.handle(release, context: &ctx).payload))
        XCTAssertEqual(code(app.handle(release, context: &ctx).payload), "cleanup_reservation_not_found")
        XCTAssertEqual(code(app.handle(start, context: &ctx).payload), "session_required", "no longer held back")
    }
}
