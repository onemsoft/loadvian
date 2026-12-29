import XCTest
@testable import PolicyKit

/// Pure policy tests: deterministic inputs, no clock, no I/O.
final class PolicyEngineTests: XCTestCase {
    let config = PolicyConfiguration.standard
    /// Past the 30 s start-up warm-up, no earlier constrained observation.
    let settled = PolicyEngineState(health: .normal, nowMilliseconds: 100_000, startedMilliseconds: 0)

    func signals(_ p: PressureLevel = .normal, swap: Double? = 0, cpu: Double? = 20,
                 disk: Int64? = 100 * 1_073_741_824) -> HostSignals {
        HostSignals(pressure: p, swapOutBytesPerSecond: swap, cpuBusyPercent: cpu, diskAvailableBytes: disk,
                    swapUsedBytes: 15_000_000_000)
    }

    func fresh(_ s: HostSignals) -> PolicyObservation { PolicyObservation(status: .fresh, signals: s, ageMilliseconds: 1_000) }

    func eval(_ category: WorkloadCategory, _ obs: PolicyObservation? = nil, load: CoordinatorLoad = CoordinatorLoad(),
              state: PolicyEngineState? = nil, lease: DeviceLeaseState = .none, identity: String? = nil,
              configuration: PolicyConfiguration? = nil) -> PolicyEvaluation {
        PolicyEngine.evaluate(WorkloadRequest(category: category, projectId: "proj", buildIdentity: identity, lease: lease),
                              observation: obs ?? fresh(signals()), load: load, state: state ?? settled,
                              configuration: configuration ?? config)
    }

    func codes(_ e: PolicyEvaluation) -> [PolicyReasonCode] { e.reasons.filter(\.blocking).map(\.code) }

    func testNormalConditionsAdmitWithExplanation() {
        let e = eval(.build)
        XCTAssertEqual(e.decision, .allow)
        XCTAssertEqual(e.reasons.first?.code, .admitted)
        XCTAssertTrue(e.reasons.contains { $0.code == .swapOccupancyIgnored && !$0.blocking })
        XCTAssertFalse(e.constrained)
        XCTAssertEqual(eval(.simulatorIndependent).decision, .allow)
    }

    func testUnknownAndStaleObservationsFailSafe() {
        for category in WorkloadCategory.allCases {
            XCTAssertEqual(eval(category, .unavailable).decision, .wait, "\(category)")
            XCTAssertEqual(eval(category, .unavailable).reasons.first?.code, .observationUnavailable)
            let stale = PolicyObservation(status: .fresh, signals: signals(), ageMilliseconds: 60_000)
            XCTAssertEqual(eval(category, stale).decision, .wait)
            XCTAssertEqual(eval(category, stale).reasons.first?.code, .observationStale)
            XCTAssertEqual(eval(category, fresh(signals(.unknown))).decision, .wait)
            XCTAssertTrue(codes(eval(category, fresh(signals(.unknown)))).contains(.pressureUnknown))
        }
        // Swap rate is required for anything but light work (first sample has no rate).
        XCTAssertEqual(eval(.build, fresh(signals(swap: nil))).reasons.first?.code, .swapRateUnknown)
        XCTAssertEqual(eval(.simulatorIndependent, fresh(signals(swap: nil))).decision, .allow)
        // Unknown disk capacity blocks heavy work; unknown CPU is only a note.
        XCTAssertEqual(eval(.build, fresh(signals(disk: nil))).reasons.first?.code, .diskCapacityUnknown)
        let cpuUnknown = eval(.build, fresh(signals(cpu: nil)))
        XCTAssertEqual(cpuUnknown.decision, .allow)
        XCTAssertTrue(cpuUnknown.reasons.contains { $0.code == .cpuUnknown && !$0.blocking })
    }

    func testCriticalPressureAndSwapStormAdmitNothing() {
        for category in WorkloadCategory.allCases {
            let lease: DeviceLeaseState = category.requiresDeviceLease ? .active(deviceId: "synthetic-0") : .none
            let critical = eval(category, fresh(signals(.critical)), lease: lease)
            XCTAssertFalse(critical.decision.admits, "\(category)")
            XCTAssertTrue(codes(critical).contains(.memoryPressureCritical))
            let storm = eval(category, fresh(signals(swap: config.swapOutCriticalBytesPerSecond)), lease: lease)
            XCTAssertFalse(storm.decision.admits, "\(category)")
            XCTAssertTrue(codes(storm).contains(.swapActivityCritical))
        }
    }

    func testWarningPressureByCategory() {
        let warn = fresh(signals(.warning))
        XCTAssertEqual(eval(.build, warn).decision, .wait)
        XCTAssertEqual(eval(.test, warn).reasons.first?.code, .memoryPressureWarning)
        let device = eval(.simulatorDependent, warn, lease: .active(deviceId: "synthetic-0"))
        XCTAssertEqual(device.decision, .requestUserApproval)
        var waitMode = config
        waitMode.warnDeviceWork = .wait
        XCTAssertEqual(eval(.simulatorDependent, warn, lease: .active(deviceId: "synthetic-0"),
                            configuration: waitMode).decision, .wait)
        let light = eval(.simulatorIndependent, warn)
        XCTAssertEqual(light.decision, .allow)
        XCTAssertTrue(light.reasons.contains { $0.code == .memoryPressureWarning && !$0.blocking })
        XCTAssertEqual(eval(.build, fresh(signals(swap: config.swapOutWarnBytesPerSecond))).reasons.first?.code,
                       .swapActivityHigh)
    }

    func testHysteresisAndWarmup() {
        let warmup = PolicyEngineState(health: .normal, nowMilliseconds: 10_000, startedMilliseconds: 0)
        XCTAssertEqual(eval(.build, state: warmup).reasons.first?.code, .startupWarmup)
        let recent = PolicyEngineState(health: .normal, nowMilliseconds: 100_000, startedMilliseconds: 0,
                                       lastConstrainedMilliseconds: 50_000)
        let held = eval(.build, state: recent)
        XCTAssertEqual(held.decision, .wait)
        XCTAssertEqual(held.reasons.first?.code, .constrainedHysteresis)
        XCTAssertEqual(held.reasons.first?.args["remaining_ms"], "70000")
        let later = PolicyEngineState(health: .normal, nowMilliseconds: 171_000, startedMilliseconds: 0,
                                      lastConstrainedMilliseconds: 50_000)
        XCTAssertEqual(eval(.build, state: later).decision, .allow)
    }

    func testDiskFloor() {
        let low = fresh(signals(disk: 1_073_741_824))
        XCTAssertEqual(eval(.build, low).reasons.first?.code, .diskBelowFloor)
        XCTAssertEqual(eval(.simulatorIndependent, low).decision, .allow)
    }

    func testConcurrencyLimitsQuotasAndBuildIdentity() {
        XCTAssertEqual(eval(.build, load: CoordinatorLoad(reserved: [.test: 1])).reasons.first?.code, .heavySlotsFull)
        XCTAssertEqual(eval(.simulatorIndependent, load: CoordinatorLoad(reserved: [.build: 1])).decision, .allow)
        XCTAssertEqual(eval(.simulatorIndependent, load: CoordinatorLoad(reserved: [.simulatorIndependent: 4]))
            .reasons.first?.code, .workloadLimitReached)
        var two = config
        two.maxConcurrentHeavyWorkloads = 2
        XCTAssertEqual(eval(.build, load: CoordinatorLoad(reserved: [.build: 1], reservedHeavyByProject: ["proj": 1]),
                            configuration: two).reasons.first?.code, .projectQuotaReached)
        XCTAssertEqual(eval(.build, load: CoordinatorLoad(busyBuildIdentities: ["id1"]), identity: "id1")
            .reasons.first?.code, .buildIdentityBusy)
        let dup = eval(.build, load: CoordinatorLoad(ownBuildIdentities: ["id1"]), identity: "id1")
        XCTAssertEqual(dup.decision, .deny)
        XCTAssertEqual(dup.reasons.first?.code, .duplicateWorkload)
        XCTAssertEqual(eval(.build, load: CoordinatorLoad(sessionNonTerminal: 4)).decision, .deny)
        XCTAssertEqual(eval(.simulatorIndependent, load: CoordinatorLoad(queuedAhead: 2)).reasons.first?.code,
                       .queueHasWaiters)
    }

    /// D-456: a second build only beside one whose measured size was small, and only while every other gate is open.
    func testASecondSmallBuildNeedsAMeasuredFirstOne() {
        let gb: Int64 = 1_073_741_824
        func try2(_ category: WorkloadCategory = .build, _ p: PressureLevel = .normal, available: Int64? = 4 * gb, ran: Int64 = 20_000, took: Int64? = 700_000_000,
                  load: CoordinatorLoad = CoordinatorLoad(reserved: [.build: 1], reservedHeavyByProject: ["other": 1]), rule: SmallBuildRule? = SmallBuildRule()) -> PolicyEvaluation {
            var s = signals(p)
            s.memoryAvailableBytes = available
            var state = settled
            state.lastHeavyAdmissionMilliseconds = 80_000
            state.runningBuild = took.map { BuildMeasurement(runningMilliseconds: ran, peakBytes: $0) }
            var c = config
            c.smallBuilds = rule
            return eval(category, fresh(s), load: load, state: state, configuration: c)
        }
        XCTAssertEqual(try2().decision, .allow, "the cooldown is replaced by the measurement")
        for (name, e) in [("tests", try2(.test)), ("not measured", try2(took: nil)), ("too early", try2(ran: 14_000)), ("too large", try2(took: 2 * gb)),
                          ("too little left", try2(available: 3 * gb)), ("memory unknown", try2(available: nil)), ("older service", try2(rule: nil)),
                          ("a third", try2(load: CoordinatorLoad(reserved: [.build: 2]))), ("beside a test", try2(load: CoordinatorLoad(reserved: [.test: 1])))] {
            XCTAssertEqual(e.reasons.first?.code, .heavySlotsFull, name)
            XCTAssertFalse(e.decision.admits, name)
        }
        XCTAssertEqual(try2(.build, .warning).reasons.first?.code, .memoryPressureWarning)
        XCTAssertFalse(try2(.build, .critical).decision.admits)
        XCTAssertEqual(try2(load: CoordinatorLoad(reserved: [.build: 1], reservedHeavyByProject: ["proj": 1])).reasons.first?.code, .projectQuotaReached)
        XCTAssertEqual(try2(load: CoordinatorLoad(reserved: [.build: 1], queuedAhead: 1)).reasons.first?.code, .queueHasWaiters)
    }

    /// D-462: the values of 1.5.0, until a trial shows a benefit of others.
    func testTheStandardAllowsOneBuildAndWaitsTwoMinutes() {
        XCTAssertNil(PolicyConfiguration().smallBuilds)
        XCTAssertEqual(PolicyConfiguration().constrainedExitHoldMilliseconds, 120_000)
    }

    func testAConfigurationOfAnOlderServiceIsRead() throws {
        var j = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        j["smallBuilds"] = nil
        XCTAssertNil(try JSONDecoder().decode(PolicyConfiguration.self, from: JSONSerialization.data(withJSONObject: j)).smallBuilds)
    }

    func testDeviceLeaseCertaintyAndReuse() {
        let none = eval(.simulatorDependent, load: CoordinatorLoad(availableManagedDevices: 0))
        XCTAssertEqual(none.decision, .defer)
        XCTAssertEqual(none.reasons.first?.code, .leaseRequired)
        XCTAssertTrue(none.reasons.contains { $0.code == .simulatorBootNotAuthorized && !$0.blocking })
        XCTAssertNotNil(none.retryAfterMilliseconds)
        let grace = eval(.simulatorDependent, lease: .grace(deviceId: "synthetic-0"))
        XCTAssertEqual(grace.decision, .deny)
        XCTAssertEqual(grace.reasons.first?.code, .leaseNotAuthorizing)
        let invalid = eval(.simulatorDependent, lease: .invalid(code: "stale_fence"))
        XCTAssertEqual(invalid.decision, .deny)
        XCTAssertEqual(invalid.reasons.first?.args["lease_reason"], "stale_fence")
        let reuse = eval(.simulatorDependent, lease: .active(deviceId: "synthetic-0"))
        XCTAssertEqual(reuse.decision, .reuse)
        XCTAssertEqual(reuse.reasons.first?.args["device_id"], "synthetic-0")
    }

    func testDenyDominatesAndEngineHealthGates() {
        // An invalid lease is denied even while observations are missing (never queued).
        let e = eval(.simulatorDependent, .unavailable, lease: .invalid(code: "lease_not_active"))
        XCTAssertEqual(e.decision, .deny)
        XCTAssertEqual(e.reasons.first?.code, .leaseInvalid)
        XCTAssertTrue(codes(e).contains(.observationUnavailable))
        let shutting = PolicyEngineState(health: .shuttingDown, nowMilliseconds: 100_000, startedMilliseconds: 0)
        let recovery = PolicyEngineState(health: .recovery, nowMilliseconds: 100_000, startedMilliseconds: 0)
        for category in WorkloadCategory.allCases {
            XCTAssertEqual(eval(category, state: shutting).decision, .deny)
            XCTAssertEqual(eval(category, state: shutting).reasons.first?.code, .engineShuttingDown)
            XCTAssertFalse(eval(category, state: recovery).decision.admits)
        }
    }

    func testPacingCooldownAndCPU() {
        let cooling = PolicyEngineState(health: .normal, nowMilliseconds: 100_000, startedMilliseconds: 0,
                                        lastHeavyAdmissionMilliseconds: 80_000)
        let e = eval(.build, state: cooling)
        XCTAssertEqual(e.decision, .defer)
        XCTAssertEqual(e.reasons.first?.code, .heavyAdmissionCooldown)
        XCTAssertEqual(e.retryAfterMilliseconds, 25_000)
        XCTAssertEqual(eval(.simulatorIndependent, state: cooling).decision, .allow)
        XCTAssertEqual(eval(.build, fresh(signals(cpu: 99))).reasons.first?.code, .cpuSaturated)
    }

    func testDeterministicAndCodable() throws {
        let a = eval(.build, fresh(signals(.warning)))
        XCTAssertEqual(a, eval(.build, fresh(signals(.warning))))
        let data = try JSONEncoder().encode(a)
        XCTAssertEqual(try JSONDecoder().decode(PolicyEvaluation.self, from: data), a)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"memory_pressure_warning\""))
        XCTAssertTrue(json.contains("\"wait\""))
        // Reason codes are stable snake_case identifiers.
        for c in PolicyReasonCode.allCases {
            XCTAssertNotNil(c.rawValue.range(of: "^[a-z][a-z_]*$", options: .regularExpression), c.rawValue)
        }
    }
}
