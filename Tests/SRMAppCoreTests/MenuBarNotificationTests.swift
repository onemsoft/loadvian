import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore
@testable import SRMAppCore
import XCTest

/// M4-C: menu bar status and the notification state machine, driven by synthetic observations only.
final class MenuBarStatusTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func reading(_ p: MemoryPressureState, swapOut: Double? = nil, used: UInt64 = 8, physical: UInt64 = 16) -> HostReading {
        HostReading(collectedAt: now, pressure: p,
                    memory: MemoryComposition(physicalBytes: physical, appBytes: used, wiredBytes: 0, compressedBytes: 0,
                                              cachedFilesBytes: 0, freeBytes: physical - used),
                    swapOutBytesPerSecond: swapOut)
    }

    func testLevelRespectsStaleAndUnavailableReadings() {
        XCTAssertEqual(MenuBarStatus.level(reading: nil, hostFresh: true, volume: nil), .unavailable)
        // A stale reading is never presented as a live state, even if it was critical.
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.critical), hostFresh: false, volume: nil), .unavailable)
    }

    func testLevelFollowsPressureSwapAndDisk() {
        let t = PolicyConfiguration.standard
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.normal), hostFresh: true, volume: nil), .normal)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.warning), hostFresh: true, volume: nil), .warning)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.unknown(rawLevel: nil)), hostFresh: true, volume: nil), .warning)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.critical), hostFresh: true, volume: nil), .critical)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.normal, swapOut: t.swapOutWarnBytesPerSecond), hostFresh: true,
                                           volume: nil), .warning)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.normal, swapOut: t.swapOutCriticalBytesPerSecond), hostFresh: true,
                                           volume: nil), .critical)
        let low = VolumeReading(collectedAt: now, totalBytes: 100, availableBytes: 1, importantUsageBytes: 1)
        XCTAssertEqual(MenuBarStatus.level(reading: reading(.normal), hostFresh: true, volume: low), .warning)
    }

    /// M5-C release gate: "headroom" only with every required measurement known and an unconstrained policy.
    func testConditionClaimsHeadroomOnlyWhenCompleteAndPolicyAllows() {
        let disk = VolumeReading(collectedAt: now, totalBytes: 500_000_000_000, availableBytes: 200_000_000_000,
                                 importantUsageBytes: 200_000_000_000)
        func c(_ r: HostReading?, fresh: Bool = true, _ v: VolumeReading?, _ constrained: Bool?) -> HostCondition {
            MenuBarStatus.condition(reading: r, hostFresh: fresh, volume: v, policyConstrained: constrained)
        }
        XCTAssertEqual(c(reading(.normal, swapOut: 0), disk, nil), .headroom, "no service: host measurements only")
        XCTAssertEqual(c(reading(.normal, swapOut: 0), disk, false), .headroom)
        XCTAssertEqual(c(reading(.normal), disk, false), .incomplete, "swap-out rate unknown")
        XCTAssertEqual(c(reading(.normal, swapOut: 0), nil, false), .incomplete, "free disk unknown")
        XCTAssertEqual(c(reading(.normal, swapOut: 0), disk, true), .policyConstrained)
        XCTAssertEqual(c(reading(.warning, swapOut: 0), disk, false), .warning)
        XCTAssertEqual(c(reading(.critical), nil, true), .critical)
        XCTAssertEqual(c(reading(.normal, swapOut: 0), fresh: false, disk, false), .unavailable)
        XCTAssertEqual(HostCondition.headroom.level, .normal)
        XCTAssertEqual(HostCondition.policyConstrained.level, .warning)
        XCTAssertEqual(HostCondition.incomplete.level, .unavailable)
    }

    func testMemoryPercent() {
        XCTAssertEqual(MenuBarStatus.memoryPercent(reading(.normal, used: 4, physical: 16)), 25)
        XCTAssertNil(MenuBarStatus.memoryPercent(nil))
    }

    func testPreferencesRoundTripMenuBarAndNotifications() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "srm.test.\(UUID().uuidString)"))
        XCTAssertTrue(AppPreferences.load(d).menuBarEnabled)
        XCTAssertFalse(AppPreferences.load(d).notifications.enabled, "notifications are opt-in")
        XCTAssertFalse(AppPreferences.load(d).startServiceOnLaunch, "service start on launch is opt-in (M5-C)")
        var p = AppPreferences()
        p.startServiceOnLaunch = true
        p.menuBarEnabled = false
        p.menuBarDisplay = .cpu
        p.notifications.enabled = true
        p.notifications.categories = [.buildFailed]
        p.notifications.cooldownSeconds = 1 // clamped on save/load
        p.save(d)
        let q = AppPreferences.load(d)
        XCTAssertFalse(q.menuBarEnabled)
        XCTAssertEqual(q.menuBarDisplay, .cpu)
        XCTAssertTrue(q.notifications.enabled)
        XCTAssertEqual(q.notifications.categories, [.buildFailed])
        XCTAssertEqual(q.notifications.cooldownSeconds, 60)
        XCTAssertTrue(q.startServiceOnLaunch)
    }
}

final class NotificationEngineTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var settings = NotificationSettings(enabled: true, cooldownSeconds: 900, prolongedWaitSeconds: 300,
                                        daemonLossGraceSeconds: 20)

    func w(_ id: String, _ state: WorkloadState, _ c: WorkloadCategory = .build, created: Double = 0)
        -> CoordinationObservation.Workload {
        .init(id: id, category: c, state: state, createdAt: t0.addingTimeInterval(created))
    }

    func obs(_ dt: Double, pressure: MemoryPressureState? = nil, reachable: Bool? = true,
             _ c: CoordinationObservation? = nil) -> NotificationObservation {
        NotificationObservation(now: t0.addingTimeInterval(dt), pressure: pressure, daemonReachable: reachable, coordination: c)
    }

    func testFirstCoordinationObservationIsABaseline() {
        var e = NotificationEngine()
        let c = CoordinationObservation(workloads: [w("a", .completed), w("b", .failed)],
                                        quarantined: ["d1": "iPhone"], pendingApprovals: ["p1": .bootDevice])
        XCTAssertEqual(e.observe(obs(0, c), settings: settings), [])
        XCTAssertEqual(e.observe(obs(5, c), settings: settings), [], "unchanged state never notifies")
    }

    func testWorkloadTransitionsNotifyOnceEach() {
        var e = NotificationEngine()
        _ = e.observe(obs(0, CoordinationObservation(workloads: [w("w1", .queued), w("w2", .running)])), settings: settings)
        let admitted = e.observe(obs(5, CoordinationObservation(workloads: [w("w1", .admitted), w("w2", .running)])),
                                 settings: settings)
        XCTAssertEqual(admitted.map(\.category), [.workloadAdmitted])
        XCTAssertEqual(admitted.first?.args, [.category(.build), .shortId("w1")])
        XCTAssertEqual(admitted.first?.destination, .workloads)
        let ended = e.observe(obs(10, CoordinationObservation(workloads: [w("w1", .completed), w("w2", .expired)])),
                              settings: settings)
        XCTAssertEqual(Set(ended.map(\.category)), [.buildCompleted, .buildFailed])
        XCTAssertEqual(e.observe(obs(15, CoordinationObservation(workloads: [w("w1", .completed), w("w2", .expired)])),
                                 settings: settings), [])
    }

    func testLightWorkloadsDoNotProduceBuildNotifications() {
        var e = NotificationEngine()
        _ = e.observe(obs(0, CoordinationObservation(workloads: [w("x", .running, .simulatorIndependent)])), settings: settings)
        XCTAssertEqual(e.observe(obs(5, CoordinationObservation(workloads: [w("x", .completed, .simulatorIndependent)])),
                                 settings: settings), [])
    }

    func testNewWorkloadThatFinishedBetweenPollsStillNotifies() {
        var e = NotificationEngine()
        _ = e.observe(obs(0, CoordinationObservation()), settings: settings)
        XCTAssertEqual(e.observe(obs(5, CoordinationObservation(workloads: [w("n", .failed, .test)])), settings: settings)
            .map(\.category), [.buildFailed])
    }

    func testCriticalPressureIsTransitionBasedWithCooldown() {
        var e = NotificationEngine()
        XCTAssertEqual(e.observe(obs(0, pressure: .normal), settings: settings), [])
        XCTAssertEqual(e.observe(obs(2, pressure: .critical), settings: settings).map(\.category), [.criticalPressure])
        XCTAssertEqual(e.observe(obs(4, pressure: .critical), settings: settings), [], "unchanged")
        // Unknown or missing (stale) readings are neither a recovery nor a new transition.
        XCTAssertEqual(e.observe(obs(6, pressure: nil), settings: settings), [])
        XCTAssertEqual(e.observe(obs(7, pressure: .unknown(rawLevel: nil)), settings: settings), [])
        XCTAssertEqual(e.observe(obs(8, pressure: .critical), settings: settings), [])
        // Flapping inside the cooldown is suppressed; after it, a new transition notifies again.
        _ = e.observe(obs(10, pressure: .normal), settings: settings)
        XCTAssertEqual(e.observe(obs(12, pressure: .critical), settings: settings), [])
        _ = e.observe(obs(20, pressure: .normal), settings: settings)
        XCTAssertEqual(e.observe(obs(1000, pressure: .critical), settings: settings).map(\.category), [.criticalPressure])
    }

    func testProlongedWaitNotifiesOncePerWorkload() {
        var e = NotificationEngine()
        let c = CoordinationObservation(workloads: [w("q1", .queued, created: 0)])
        XCTAssertEqual(e.observe(obs(100, c), settings: settings), [])
        let fired = e.observe(obs(301, c), settings: settings)
        XCTAssertEqual(fired.map(\.category), [.prolongedWait])
        XCTAssertEqual(fired.first?.args, [.category(.build), .minutes(5), .shortId("q1")])
        XCTAssertEqual(e.observe(obs(2000, c), settings: settings), [], "one-shot, even after the cooldown")
    }

    func testDaemonLossNeedsAPriorConnectionAndTheGracePeriod() {
        var e = NotificationEngine()
        XCTAssertEqual(e.observe(obs(0, reachable: false), settings: settings), [], "never connected: no loss")
        XCTAssertEqual(e.observe(obs(1, reachable: true), settings: settings), [])
        XCTAssertEqual(e.observe(obs(2, reachable: false), settings: settings), [])
        XCTAssertEqual(e.observe(obs(10, reachable: nil), settings: settings), [])
        XCTAssertEqual(e.observe(obs(15, reachable: false), settings: settings), [], "brief restart within the grace")
        XCTAssertEqual(e.observe(obs(23, reachable: false), settings: settings).map(\.category), [.daemonLost])
        XCTAssertEqual(e.observe(obs(60, reachable: false), settings: settings), [], "once per outage")
        // A user-initiated stop is not a loss.
        _ = e.observe(obs(61, reachable: true), settings: settings)
        e.resetCoordination()
        XCTAssertEqual(e.observe(obs(62, reachable: false), settings: settings), [])
        XCTAssertEqual(e.observe(obs(200, reachable: false), settings: settings), [])
    }

    func testQuarantineAndApprovalsNotifyOnlyForNewSubjects() {
        var e = NotificationEngine()
        _ = e.observe(obs(0, CoordinationObservation(quarantined: ["d1": "iPhone 17"], pendingApprovals: ["a1": .bootDevice])),
                      settings: settings)
        let out = e.observe(obs(5, CoordinationObservation(quarantined: ["d1": "iPhone 17", "d2": "iPad Air"],
                                                            pendingApprovals: ["a1": .bootDevice, "a2": .admitWorkload])),
                            settings: settings)
        XCTAssertEqual(out.map(\.category), [.simulatorQuarantined, .approvalPending])
        XCTAssertEqual(out[0].args, [.deviceName("iPad Air")])
        XCTAssertEqual(out[1].args, [.operation(.admitWorkload)])
        XCTAssertEqual(out[1].destination, .production)
        XCTAssertEqual(out[1].identifier, "loadvian.approval_pending.a2")
    }

    func testBurstsCollapseIntoOneSummary() {
        var e = NotificationEngine()
        _ = e.observe(obs(0, CoordinationObservation(workloads: (0..<6).map { w("b\($0)", .running) })), settings: settings)
        let out = e.observe(obs(5, CoordinationObservation(workloads: (0..<6).map { w("b\($0)", .completed) })),
                            settings: settings)
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].isBatch)
        XCTAssertEqual(out[0].args, [.count(6)])
    }

    func testPreferencesGateDelivery() {
        var off = settings
        off.enabled = false
        var e = NotificationEngine()
        _ = e.observe(obs(0, pressure: .normal), settings: off)
        XCTAssertEqual(e.observe(obs(1, pressure: .critical), settings: off), [])
        var only = settings
        only.categories = [.buildFailed]
        var f = NotificationEngine()
        _ = f.observe(obs(0, pressure: .normal), settings: only)
        XCTAssertEqual(f.observe(obs(1, pressure: .critical), settings: only), [])
    }
}
