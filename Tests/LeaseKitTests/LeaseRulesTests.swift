import Foundation
import XCTest
@testable import LeaseKit

final class LeaseRulesTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func device(_ id: String, _ a: DeviceAvailability, fence: Int64 = 1) -> ManagedDevice {
        ManagedDevice(id: id, name: id, pool: "p", ownership: .syntheticFixture, fenceGeneration: fence, availability: a,
                      availabilityReason: .fixtureEnrolled, availabilitySince: t0, enrolledAt: t0)
    }

    func lease(_ id: String, device: String, session: String = "s1", fence: Int64 = 1, epoch: Int64 = 1,
               state: LeaseState = .active) -> LeaseRecord {
        LeaseRecord(id: id, deviceId: device, sessionId: session, project: "proj", epoch: epoch, fence: fence, state: state,
                    endReason: state == .ended ? .leaseReleased : nil, createdAt: t0, expiresAt: t0, renewedAt: nil,
                    endedAt: state == .ended ? t0 : nil, ttlMilliseconds: 1_000, renewCount: 0,
                    authorityInstanceId: "ins_a")
    }

    func session(_ id: String, _ state: SessionState = .active) -> SessionRecord {
        SessionRecord(id: id, clientId: "c", instanceId: "i", label: nil, clientKind: "test", boundToConnection: false,
                      state: state, endReason: nil, createdAt: t0, lastSeenAt: t0, endedAt: nil,
                      idleTimeoutMilliseconds: 1_000, peerPID: nil)
    }

    let authority = AuthorityRecord(namespaceId: "ns_a", namespaceKind: .test, epoch: 1)

    // MARK: Reason codes

    func testReasonCodesAreUniqueSnakeCase() {
        let raws = LeaseReasonCode.allCases.map(\.rawValue)
        XCTAssertEqual(Set(raws).count, raws.count)
        for r in raws {
            XCTAssertNotNil(r.range(of: "^[a-z][a-z0-9_]*$", options: .regularExpression), r)
        }
        XCTAssertEqual(LeaseReasonCode(stored: "something_new"), .unrecognizedReason)
        XCTAssertEqual(LeaseReasonCode(stored: "stale_fence"), .staleFence)
    }

    // MARK: Availability state machine

    func testReleasedOrExpiredLeaseNeverMakesDeviceAvailableDirectly() {
        XCTAssertFalse(AvailabilityTransitions.canTransition(from: .leased, to: .available))
        XCTAssertTrue(AvailabilityTransitions.canTransition(from: .leased, to: .reconciling))
        XCTAssertTrue(AvailabilityTransitions.canTransition(from: .reconciling, to: .available))
        XCTAssertTrue(AvailabilityTransitions.canTransition(from: .reconciling, to: .quarantined))
    }

    func testUnmanagedHasNoTransitions() {
        for to in DeviceAvailability.allCases {
            XCTAssertFalse(AvailabilityTransitions.canTransition(from: .unmanaged, to: to))
            XCTAssertFalse(AvailabilityTransitions.canTransition(from: to, to: .unmanaged))
        }
    }

    func testOnlyAvailableIsGrantable() {
        XCTAssertEqual(DeviceAvailability.allCases.filter(\.isGrantable), [.available])
    }

    func testLeaseNeverReactivates() {
        XCTAssertTrue(LeaseTransitions.canTransition(from: .active, to: .ended))
        XCTAssertFalse(LeaseTransitions.canTransition(from: .ended, to: .active))
        XCTAssertFalse(LeaseTransitions.canTransition(from: .active, to: .active))
    }

    // MARK: Timing

    func testTTLBounds() {
        let t = LeaseTiming.standard
        XCTAssertEqual(try t.resolveTTL(nil).get(), 30 * 60_000)
        XCTAssertEqual(try t.resolveTTL(8 * 3_600_000).get(), 8 * 3_600_000)
        XCTAssertThrowsError(try t.resolveTTL(8 * 3_600_000 + 1).get())
        XCTAssertThrowsError(try t.resolveTTL(0).get())
        XCTAssertThrowsError(try t.resolveQueueWait(0).get())
        XCTAssertEqual(t.graceMilliseconds, 120_000)
    }

    // MARK: Fencing

    func testFenceValidation() {
        let d = device("synthetic-a", .leased, fence: 3)
        let l = lease("lea", device: "synthetic-a", fence: 3)
        let good = FencingToken(namespaceId: "ns_a", authorityInstanceId: "ins_a", epoch: 1, deviceId: "synthetic-a",
                                generation: 3)
        XCTAssertNil(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s1", presented: good))
        var stale = good
        stale.generation = 2
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s1",
                                                presented: stale)?.code, .staleFence)
        var otherNamespace = good
        otherNamespace.namespaceId = "ns_b"
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s1",
                                                presented: otherNamespace)?.code, .staleEpoch)
        var otherEpoch = good
        otherEpoch.epoch = 2
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s1",
                                                presented: otherEpoch)?.code, .staleEpoch)
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s2",
                                                presented: good)?.code, .leaseSessionMismatch)
        // A newer generation was issued for the device: the old lease's token is stale even if it matches the lease.
        let regranted = device("synthetic-a", .leased, fence: 4)
        XCTAssertEqual(FenceValidation.validate(lease: l, device: regranted, authority: authority, currentInstanceId: "ins_a", sessionId: "s1",
                                                presented: good)?.code, .staleFence)
        let ended = lease("lea", device: "synthetic-a", fence: 3, state: .ended)
        XCTAssertEqual(FenceValidation.validate(lease: ended, device: d, authority: authority, currentInstanceId: "ins_a", sessionId: "s1",
                                                presented: good)?.code, .leaseNotActive)
    }

    func testFenceFromAnotherAuthorityInstanceIsRejected() {
        // F-06: (namespace, epoch, device, generation) can repeat after a database restore; the
        // authority instance id never does.
        let d = device("synthetic-a", .leased, fence: 3)
        let l = lease("lea", device: "synthetic-a", fence: 3)
        let token = FencingToken(namespaceId: "ns_a", authorityInstanceId: "ins_a", epoch: 1, deviceId: "synthetic-a",
                                 generation: 3)
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_b",
                                                sessionId: "s1", presented: token)?.code, .staleAuthorityInstance)
        var forged = token
        forged.authorityInstanceId = "ins_b"
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "ins_b",
                                                sessionId: "s1", presented: forged)?.code, .staleAuthorityInstance)
        XCTAssertEqual(FenceValidation.validate(lease: l, device: d, authority: authority, currentInstanceId: "",
                                                sessionId: "s1", presented: token)?.code, .staleAuthorityInstance)
    }

    // MARK: Lease phases (F-01)

    func testLeasePhaseBoundariesAreExact() {
        let t = LeaseTiming(graceMilliseconds: 1_000)
        let deadline: UInt64 = 10_000_000_000
        XCTAssertEqual(t.phase(now: deadline - 1, deadline: deadline), .active)
        XCTAssertEqual(t.phase(now: deadline, deadline: deadline), .grace)
        XCTAssertEqual(t.phase(now: deadline + 999_999_999, deadline: deadline), .grace)
        XCTAssertEqual(t.phase(now: deadline + 1_000_000_000, deadline: deadline), .expired)
        XCTAssertEqual(t.phase(now: 0, deadline: nil), .expired, "missing deadline fails closed")
        XCTAssertTrue(LeasePhase.active.authorizesNewWork)
        XCTAssertFalse(LeasePhase.grace.authorizesNewWork)
        XCTAssertTrue(LeasePhase.grace.allowsRenewal)
        XCTAssertFalse(LeasePhase.expired.allowsRenewal)
        XCTAssertFalse(LeasePhase.ended.allowsRenewal)
        let noGrace = LeaseTiming(graceMilliseconds: 0)
        XCTAssertEqual(noGrace.phase(now: deadline, deadline: deadline), .expired)
    }

    // MARK: Identifiers

    func testIdentifiers() {
        let id = LeaseIdentifiers.generate(prefix: LeaseIdentifiers.leasePrefix)
        XCTAssertTrue(LeaseIdentifiers.isServerIdentifier(id, prefix: LeaseIdentifiers.leasePrefix))
        XCTAssertFalse(LeaseIdentifiers.isServerIdentifier(id, prefix: LeaseIdentifiers.sessionPrefix))
        XCTAssertFalse(LeaseIdentifiers.isServerIdentifier("lea_XYZ", prefix: LeaseIdentifiers.leasePrefix))
        XCTAssertNotEqual(id, LeaseIdentifiers.generate(prefix: LeaseIdentifiers.leasePrefix))
        XCTAssertTrue(LeaseIdentifiers.isSafeToken("synthetic-iphone.1:a_b"))
        for bad in ["", "a b", "a/b", "a;rm", String(repeating: "x", count: 65), "ü", "a\n"] {
            XCTAssertFalse(LeaseIdentifiers.isSafeToken(bad), bad)
        }
        XCTAssertTrue(LeaseIdentifiers.isSafeDisplayName("Synthetic iPhone (1)"))
        for bad in ["", " a", "a ", "a/b", "a;b", "ü", "a\n", String(repeating: "x", count: 129)] {
            XCTAssertFalse(LeaseIdentifiers.isSafeDisplayName(bad), bad)
        }
    }

    // MARK: Queue

    func testQueueHeadIsStrictFIFOPerPool() {
        func q(_ id: String, _ seq: Int64, _ pool: String, _ state: QueueRequestState = .waiting) -> QueueRecord {
            QueueRecord(id: id, sequence: seq, sessionId: "s", pool: pool, project: "p", ttlMilliseconds: 1, state: state,
                        leaseId: nil, enqueuedAt: t0, waitDeadlineAt: t0, endedAt: nil, endReason: nil)
        }
        let list = [q("c", 3, "p1"), q("a", 1, "p1", .cancelled), q("b", 2, "p1"), q("x", 0, "p2")]
        XCTAssertEqual(QueueRules.head(of: list, pool: "p1")?.id, "b")
        XCTAssertEqual(QueueRules.head(of: list, pool: "p2")?.id, "x")
        XCTAssertNil(QueueRules.head(of: list, pool: "p3"))
        XCTAssertTrue(QueueRules.directAcquireAllowed(waitingInPool: 0))
        XCTAssertFalse(QueueRules.directAcquireAllowed(waitingInPool: 1))
    }

    // MARK: Invariants

    func testConsistentStateHasNoViolations() {
        let v = InvariantChecker.check(authority: authority,
                                       devices: [device("d1", .leased, fence: 2), device("d2", .available, fence: 0)],
                                       activeLeases: [lease("l1", device: "d1", fence: 2)], sessions: [session("s1")],
                                       maxFenceByDevice: ["d1": 2], devicesWithEvidence: ["d1", "d2"])
        XCTAssertEqual(v, [])
    }

    func testInvariantViolationsAreDetected() {
        let v = InvariantChecker.check(
            authority: authority,
            devices: [device("d1", .available, fence: 1), device("d2", .leased, fence: 1), device("d3", .available)],
            activeLeases: [lease("l1", device: "d1"), lease("l2", device: "d1", fence: 1, epoch: 0),
                           lease("l3", device: "d3", session: "gone")],
            sessions: [session("s1")], maxFenceByDevice: ["d3": 5], devicesWithEvidence: ["d1", "d2"],
            grantedQueueWithoutLease: ["que_x"])
        let kinds = Set(v.map(\.kind))
        XCTAssertTrue(kinds.contains(.multipleActiveLeases))
        XCTAssertTrue(kinds.contains(.activeLeaseDeviceNotLeased))
        XCTAssertTrue(kinds.contains(.leasedDeviceWithoutLease))
        XCTAssertTrue(kinds.contains(.activeLeaseForeignEpoch))
        XCTAssertTrue(kinds.contains(.activeLeaseInactiveSession))
        XCTAssertTrue(kinds.contains(.fenceAboveDeviceGeneration))
        XCTAssertTrue(kinds.contains(.missingOwnershipEvidence))
        XCTAssertTrue(kinds.contains(.grantedQueueWithoutLease))
        XCTAssertEqual(v.first { $0.kind == .fenceAboveDeviceGeneration }?.recoveryReason, .fencingContinuityLost)
        XCTAssertEqual(v.first { $0.kind == .missingOwnershipEvidence }?.recoveryReason, .ownershipEvidenceMissing)
    }

    func testModelsRoundTripJSON() throws {
        let l = lease("lea_1", device: "synthetic-a")
        let data = try JSONEncoder().encode(l)
        XCTAssertEqual(try JSONDecoder().decode(LeaseRecord.self, from: data), l)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"state\":\"active\""))
    }
}
