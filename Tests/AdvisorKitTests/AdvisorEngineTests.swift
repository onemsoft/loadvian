import AdvisorKit
@testable import HostIntelKit
import PolicyKit
import ProviderKit
import SRMCore
import StorageKit
import XCTest

/// M11: every rule, its limits and what must never be recommended. Synthetic facts only.
final class AdvisorEngineTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    let now = AdvisorEngineTests.now
    let t = PolicyConfiguration.standard
    let a = "DE000000-0000-4000-8000-00000000000A", b = "DE000000-0000-4000-8000-00000000000B"
    let gb: UInt64 = 1_000_000_000

    func host(_ p: MemoryPressureState = .normal, swap: Double = 0, cpu: Double = 10, readings: Int = 5, age: TimeInterval = 0) -> HostFacts {
        HostFacts(observedAt: now - age, pressure: p, swapUsedBytes: 1 << 30, windowSeconds: Double(readings) * 5,
                  swapOutBytesPerSecond: Array(repeating: swap, count: readings), cpuBusyPercent: Array(repeating: cpu, count: readings))
    }

    func sim(_ id: String, _ state: DeviceState = .booted, available: Bool? = true, verified: Bool = false, usedDaysAgo: Double? = nil,
             pinned: Bool = false, optimization: OptimizationFact? = nil) -> SimulatorFact {
        SimulatorFact(udid: id, name: "Sim " + id.suffix(1), state: state, available: available, runtimeID: "ios", runtimeName: "iOS", optimizationVerified: verified,
                      lastUsedAt: usedDaysAgo.map { now - $0 * 86_400 }, reportedBytes: 5 * gb, pinned: pinned, optimization: optimization)
    }

    func candidate(_ gb: UInt64 = 3, executable: Bool = true) -> StorageFacts.Candidate {
        .init(id: "App-x", name: "App", upperBytes: gb * 1_000_000_000, executable: executable)
    }

    /// Everything current and quiet.
    func calm(_ edit: (inout AdvisorInput) -> Void = { _ in }) -> AdvisorInput {
        var i = AdvisorInput(now: now)
        i.host = host()
        i.volume = VolumeFacts(observedAt: now, freeBytes: 200 * gb)
        i.coordination = AdvisorCoordination(observedAt: now)
        i.simulators = SimulatorFacts(observedAt: now, devices: [])
        i.runtimes = RuntimeFacts(observedAt: now, withoutDevice: [])
        i.optimizer = OptimizerFacts(name: "SimSlim", version: "1.0", availability: .available, compatibility: .tested)
        i.storage = StorageFacts(observedAt: now - 60)
        i.ai = AIFacts(measuredAt: now - 60, families: [.init(name: "Claude", bytes: gb, protectedBytes: gb)], providersAt: now)
        edit(&i)
        return i
    }

    func run(_ edit: (inout AdvisorInput) -> Void) -> AdvisorReport { AdvisorEngine.evaluate(calm(edit)) }
    func rules(_ r: AdvisorReport) -> [AdvisorRule] { r.recommendations.map(\.rule) }

    func only(_ rule: AdvisorRule, _ edit: (inout AdvisorInput) -> Void, file: StaticString = #filePath, line: UInt = #line) throws -> Recommendation {
        let r = run(edit)
        XCTAssertEqual(rules(r), [rule], file: file, line: line)
        let x = try XCTUnwrap(r.recommendations.first, file: file, line: line)
        XCTAssertEqual(x.category, rule.category, file: file, line: line)
        return x
    }

    func evidence(_ r: Recommendation, _ k: EvidenceKey) -> RecommendationEvidence? { r.evidence.first { $0.key == k } }

    // MARK: Healthy and missing data

    func testAHealthyMacGetsNoRecommendation() {
        let r = AdvisorEngine.evaluate(calm())
        XCTAssertEqual(r.state, .healthy)
        XCTAssertEqual(r.recommendations, [])
        XCTAssertEqual(r.gaps, [])
    }

    func testMissingDataIsAGapAndNeverHealthy() {
        let r = AdvisorEngine.evaluate(AdvisorInput(now: now))
        XCTAssertEqual(r.state, .insufficient)
        XCTAssertEqual(r.recommendations, [])
        XCTAssertEqual(Set(r.gaps.map(\.code)), [.hostUnavailable, .serviceNotObserved, .simulatorsUnavailable, .storageNotScanned, .diskUnknown, .aiNotScanned])
        XCTAssertEqual(r.gaps.first { $0.code == .storageNotScanned }?.action?.availability, .blocked, "no scan while the pressure is unknown")
        let unknown = run { $0.host = self.host(.unknown(rawLevel: nil)) }
        XCTAssertEqual(unknown.state, .insufficient)
        XCTAssertEqual(unknown.gaps.map(\.code), [.pressureUnknown])
    }

    func testStaleAndFutureDataGiveGapsInsteadOfRecommendations() {
        for age in [TimeInterval(30 * 86_400), -3_600] {
            let r = run { i in
                i.host = self.host(.critical, age: age)
                i.volume = VolumeFacts(observedAt: self.now - age, freeBytes: 1)
                i.coordination = AdvisorCoordination(observedAt: self.now - age, queuedWorkloads: 3, pendingApprovals: 2)
                i.simulators = SimulatorFacts(observedAt: self.now - age, devices: [self.sim(self.a), self.sim(self.b)])
                i.runtimes = RuntimeFacts(observedAt: self.now - age, withoutDevice: [.init(id: "r", name: "iOS", reportedBytes: 1)])
                i.storage = StorageFacts(observedAt: self.now - age, derivedDataBytes: 90 * self.gb, candidates: [self.candidate()])
                i.ai = AIFacts(measuredAt: self.now - age, families: [.init(name: "Claude", bytes: 90 * self.gb)])
            }
            XCTAssertEqual(rules(r), [], "\(age)")
            XCTAssertEqual(Set(r.gaps.map(\.code)), [.hostUnavailable, .serviceNotObserved, .simulatorsUnavailable, .storageStale, .diskUnknown, .aiStale])
        }
    }

    func testPartialMeasurementsStayUnknown() throws {
        let r = run { i in
            i.simulators?.partial = true
            i.runtimes?.withoutDevice = [.init(id: "r", name: "iOS", reportedBytes: 9)]
            i.storage = StorageFacts(observedAt: self.now, partial: true, candidates: [.init(id: "App-x", name: "App", upperBytes: nil, executable: true)])
            i.ai = AIFacts(measuredAt: self.now, families: [.init(name: "Claude", bytes: nil), .init(name: "Codex", bytes: 12 * self.gb)])
        }
        XCTAssertEqual(Set(r.gaps.map(\.code)), [.simulatorsPartial, .storagePartial, .aiPartial])
        XCTAssertFalse(rules(r).contains(.runtimesUnreferenced), "an incomplete device list proves nothing")
        let c = try XCTUnwrap(r.recommendations.first { $0.rule == .cleanupCandidates })
        XCTAssertEqual(evidence(c, .reclaimableUpperBound), .init(.reclaimableUpperBound, .unknown, .unavailable))
        XCTAssertNil(c.benefit.upperBoundBytes)
        XCTAssertTrue(c.limitations.contains(.partialScan))
        let ai = try XCTUnwrap(r.recommendations.first { $0.rule == .aiStorageLarge })
        XCTAssertTrue(ai.limitations.contains(.partialScan))
        XCTAssertEqual(evidence(ai, .aiProtectedSize)?.kind, .unknown)
    }

    // MARK: Memory, swap, CPU

    func testMemoryPressureLeadsAndSwapOccupancyAloneDoesNot() throws {
        let warning = try only(.memoryPressure) { $0.host = self.host(.warning) }
        XCTAssertEqual(warning.priority, .high)
        XCTAssertEqual(warning.action.destination, .resources)
        XCTAssertEqual(try only(.memoryPressure) { $0.host = self.host(.critical) }.priority, .critical)
        XCTAssertEqual(run { $0.host?.swapUsedBytes = 20 << 30 }.state, .healthy)
    }

    func testPressureNamesTheLargestProgramOnlyFromACurrentScan() throws {
        func with(_ age: TimeInterval) throws -> Recommendation {
            try only(.memoryPressure) { i in
                i.host = self.host(.warning)
                i.processes = ProcessFacts(observedAt: self.now - age, memoryGroup: "Browser", memoryBytes: 6 * self.gb, memoryComplete: false, cpuGroup: nil)
            }
        }
        let known = try with(10)
        XCTAssertEqual(evidence(known, .largestMeasuredMemoryGroup)?.value, .text("Browser"))
        XCTAssertNil(evidence(known, .largestMemoryGroup), "a partial measurement does not name the largest program")
        XCTAssertTrue(known.limitations.contains(.processGroupsIncomplete))
        XCTAssertNil(evidence(try with(3_600), .largestMeasuredMemoryGroup))
        let complete = try only(.memoryPressure) { i in
            i.host = self.host(.warning)
            i.processes = ProcessFacts(observedAt: self.now, memoryGroup: "Browser", memoryBytes: 6 * self.gb, memoryComplete: true, cpuGroup: nil)
        }
        XCTAssertEqual(evidence(complete, .largestMemoryGroup)?.value, .text("Browser"))
        XCTAssertFalse(complete.limitations.contains(.processGroupsIncomplete))
    }

    /// The leading group can be fully read while another one is not.
    func testOneUnreadProcessAnywhereMakesTheMemoryOrderPartial() {
        func group(_ id: String, _ bytes: UInt64?, unread: Int = 0, _ c: GroupConfidence = .high) -> GroupSummary {
            GroupSummary(id: id, kind: .otherApplication, label: id, key: nil, processCount: 1,
                         footprintBytes: bytes.map { .valid($0, unit: "bytes", source: "t") } ?? .missing(unit: "bytes", source: "t", validity: .permissionDenied),
                         footprintUnreadableCount: unread, residentBytesNonAdditive: .missing(unit: "bytes", source: "t", validity: .insufficientData),
                         cpuPercent: .missing(unit: "%", source: "t", validity: .insufficientData), confidence: c, reasons: [], topProcesses: [])
        }
        func facts(_ groups: [GroupSummary], denied: Int = 0) -> ProcessFacts {
            .make(AttributionScan(collectedAt: MeasurementTimestamp(wallClock: now, monotonicNanoseconds: 1), scanDurationSeconds: 0, processesListed: 2,
                                  processesRead: 2, exitedDuringScan: 0, deniedBasicInfo: denied, groups: groups, simulatorDevices: [],
                                  cpuIntervalSeconds: nil, notes: []))
        }
        let a = group("A", 6 * gb)
        XCTAssertTrue(facts([a, group("B", gb)]).memoryComplete)
        for (n, f) in [facts([a, group("B", gb, unread: 1, .partial)]), facts([a, group("B", nil, unread: 1)]), facts([a, group("B", gb, .unknown)]),
                       facts([a], denied: 1)].enumerated() {
            XCTAssertEqual(f.memoryGroup, "A", "\(n)")
            XCTAssertFalse(f.memoryComplete, "\(n)")
        }
    }

    func testSwapActivityUsesThePolicyLimits() throws {
        let high = try only(.swapActivity) { $0.host = self.host(swap: self.t.swapOutWarnBytesPerSecond) }
        XCTAssertEqual(high.priority, .high)
        XCTAssertEqual(try only(.swapActivity) { $0.host = self.host(swap: self.t.swapOutCriticalBytesPerSecond) }.priority, .critical)
        XCTAssertEqual(run { $0.host = self.host(swap: self.t.swapOutWarnBytesPerSecond - 1) }.state, .healthy)
        let once = try only(.swapActivity) { $0.host = self.host(swap: self.t.swapOutCriticalBytesPerSecond, readings: 1) }
        XCTAssertEqual(once.priority, .medium)
        XCTAssertEqual(once.confidence, .low)
        XCTAssertTrue(once.limitations.contains(.fewReadings))
    }

    func testCPUNeedsALastingLoad() throws {
        let lasting = try only(.cpuSaturated) { $0.host = self.host(cpu: 99) }
        XCTAssertEqual(lasting.confidence, .high)
        XCTAssertEqual(evidence(lasting, .cpuBusy), .init(.cpuBusy, .measured, .percent(99)))
        XCTAssertEqual(try only(.cpuSaturated) { $0.host = self.host(cpu: 99, readings: 1) }.confidence, .low)
        XCTAssertEqual(run { $0.host?.cpuBusyPercent = [5, 100, 6, 5, 7] }.state, .healthy, "one peak is not a load")
        XCTAssertEqual(try only(.cpuSaturated) { $0.host = self.host(cpu: 99); $0.coordination?.activeWorkloads = 1 }.action.destination, .policies)
    }

    func testPressureActionFollowsTheStrongestInfluence() throws {
        let free = try only(.memoryPressure) { i in
            i.host = self.host(.warning)
            i.simulators?.devices = [self.sim(self.a), self.sim(self.b)]
            i.coordination?.leasedDevices = [self.a]
            i.optimizer = nil
        }
        XCTAssertEqual(free.subjects.map(\.id), [b], "a reserved simulator is not proposed")
        XCTAssertEqual(free.action.availability, .reviewOnly)
        XCTAssertEqual(free.includes, [.severalBooted])
        let verified = run { i in
            i.host = self.host(.warning)
            i.simulators?.devices = [self.sim(self.a, verified: true)]
        }
        XCTAssertEqual(verified.recommendations.first?.action.kind, .reviewOptimization)
        let critical = run { i in
            i.host = self.host(.critical)
            i.simulators?.devices = [self.sim(self.a, verified: true)]
        }
        XCTAssertEqual(critical.recommendations.first?.action.kind, .reviewSimulator, "optimizing is refused at critical pressure")
    }

    // MARK: Coordination

    func testCoordinationRules() throws {
        XCTAssertEqual(try only(.approvalsPending) { $0.coordination?.pendingApprovals = 2 }.action.destination, .production)
        XCTAssertEqual(try only(.quarantined) { $0.coordination?.quarantinedDevices = 1 }.priority, .medium)
        XCTAssertEqual(try only(.serviceRecovery) { $0.coordination?.recovery = true; $0.coordination?.quarantinedDevices = 4 }.priority, .high)
        let q = try only(.queueWaiting) { i in
            i.coordination?.queuedWorkloads = 2
            i.coordination?.activeWorkloads = 1
            i.coordination?.leasedDevices = [self.a]
            i.coordination?.waitReasons = [.heavySlotsFull]
        }
        XCTAssertEqual(evidence(q, .waitReason)?.value, .code("heavy_slots_full"))
        XCTAssertEqual(evidence(q, .leasedSimulators)?.value, .count(1))
    }

    // MARK: Partial service data

    func testAFailedServiceRequestIsUnknownAndNeverEmpty() throws {
        let failed: [(String, (inout AdvisorCoordination) -> Void)] = [
            ("leases", { $0.leasedDevices = nil }), ("workloads", { $0.activeWorkloads = nil; $0.queuedWorkloads = nil }), ("pool", { $0.managedDevices = nil; $0.quarantinedDevices = nil })]
        for (name, edit) in failed {
            let r = run { i in
                edit(&i.coordination!)
                i.simulators?.devices = [self.sim(self.a, verified: true)]
                i.storage?.candidates = [self.candidate()]
                i.cleanupExecutable = true
            }
            XCTAssertEqual(r.gaps.map(\.code), [.servicePartial, .optimizationUnknown], name)
            XCTAssertEqual(rules(r), [.cleanupCandidates], "\(name): no optimization while its conditions are unknown")
            XCTAssertEqual(r.recommendations.first?.action.reasons, [.serviceDataIncomplete], name)
            XCTAssertEqual(r.recommendations.first?.action.availability, .blocked, name)
        }
        // The other answers of the same read still count.
        let queue = try XCTUnwrap(run { $0.coordination?.leasedDevices = nil; $0.coordination?.queuedWorkloads = 1 }.recommendations.first)
        XCTAssertEqual(queue.rule, .queueWaiting)
        XCTAssertNil(evidence(queue, .leasedSimulators))
        let policy = run { $0.coordination?.constrained = nil; $0.storage = nil }
        XCTAssertEqual(policy.gaps.first { $0.code == .storageNotScanned }?.action?.reasons, [.serviceDataIncomplete])
    }

    func testRunningSimulatorsWithUnknownReservationsAreNotCalledFree() throws {
        let r = run { i in
            i.host = self.host(.warning)
            i.simulators?.devices = [self.sim(self.a, verified: true), self.sim(self.b, verified: true)]
            i.coordination?.leasedDevices = nil
        }
        let m = try XCTUnwrap(r.recommendations.first)
        XCTAssertEqual(m.rule, .memoryPressure)
        XCTAssertEqual(m.action.kind, .reviewSimulator)
        XCTAssertTrue(m.limitations.contains(.leasesUnknown))
        XCTAssertFalse(m.limitations.contains(.simulatorMayBeInUse))
        XCTAssertNil(evidence(m, .leasedSimulators), "unknown is not zero")
        XCTAssertFalse(m.includes.contains(.optimizationPossible))
        for edit in [{ $0.leasedDevices = nil }, { $0.managedDevices = nil }] as [(inout AdvisorCoordination) -> Void] {
            XCTAssertEqual(rules(run { edit(&$0.coordination!); $0.simulators?.devices = [self.sim(self.a, .shutdown, available: false), self.sim(self.b, .shutdown, usedDaysAgo: 120)] }), [])
        }
    }

    // MARK: One recommendation per cause

    func testTheSameCauseIsReportedOnce() throws {
        let m = try only(.memoryPressure) { i in
            i.host = self.host(.critical, swap: self.t.swapOutCriticalBytesPerSecond)
            i.simulators?.devices = [self.sim(self.a), self.sim(self.b)]
            i.optimizer = nil
            i.coordination?.queuedWorkloads = 1
            i.coordination?.waitReasons = [.memoryPressureCritical]
        }
        XCTAssertEqual(Set(m.includes), [.queueWaiting, .severalBooted])
        XCTAssertNotNil(evidence(m, .waitReason))
        XCTAssertEqual(Set(m.evidence.map(\.key)).count, m.evidence.count)

        let d = try only(.diskLow) { i in
            i.volume?.freeBytes = self.gb
            i.storage?.derivedDataBytes = 40 * self.gb
            i.storage?.candidates = [self.candidate(12)]
            i.coordination?.queuedWorkloads = 1
            i.coordination?.waitReasons = [.diskBelowFloor]
        }
        XCTAssertEqual(d.priority, .high)
        XCTAssertEqual(Set(d.includes), [.queueWaiting, .cleanupCandidates, .derivedDataLarge])
        XCTAssertEqual(d.benefit.upperBoundBytes, 12 * gb)
    }

    func testResultIsDeterministicOrderedAndBounded() {
        let input = calm { i in
            i.host = self.host(.warning, cpu: 99)
            i.simulators?.devices = (0..<40).map { self.sim(String(format: "DE000000-0000-4000-8000-%012d", $0), .shutdown, available: false) }
            i.ai?.growth = (0..<30).map { .init(family: String(format: "p%02d", $0), baselineBytes: 0, currentBytes: 2 * self.gb, baselineAt: self.now - 86_400, currentAt: self.now) }
        }
        let r = AdvisorEngine.evaluate(input)
        XCTAssertEqual(r, AdvisorEngine.evaluate(input))
        XCTAssertEqual(r.recommendations.map(\.priority), r.recommendations.map(\.priority).sorted())
        XCTAssertEqual(r.recommendations.count, AdvisorLimits().maxRecommendations)
        XCTAssertGreaterThan(r.omitted, 0)
        XCTAssertEqual(Set(r.recommendations.map(\.id)).count, r.recommendations.count)
        let gone = r.recommendations.first { $0.rule == .simulatorsUnavailable }
        XCTAssertEqual(gone?.subjects.count, 5)
        XCTAssertEqual(gone?.subjectCount, 40)
    }

    // MARK: Simulators and compatibility

    func testOptimizationIsProposedOnlyWhereItIsVerifiedAndPossible() throws {
        let ok = try only(.optimizationPossible) { $0.simulators?.devices = [self.sim(self.a, verified: true)] }
        XCTAssertEqual(ok.action, RecommendedAction(.reviewOptimization, .simulators, .available, [.needsApproval], command: "loadvian optimize status <UDID>"))
        XCTAssertTrue(ok.limitations.contains(.stopsSimulatorFeatures))
        XCTAssertNil(ok.benefit.upperBoundBytes, "no memory gain is predicted")

        let offline = run { $0.simulators?.devices = [self.sim(self.a, verified: true)]; $0.coordination = nil }
        XCTAssertEqual(rules(offline), [])
        XCTAssertEqual(offline.gaps.map(\.code), [.serviceNotObserved, .optimizationUnknown])

        let refused = OptimizationFact(alreadyChanged: false, needsRecovery: false, refusal: "leased")
        let done = OptimizationFact(alreadyChanged: true, needsRecovery: false, refusal: nil)
        for s in [sim(a, verified: true, optimization: refused), sim(a, verified: true, optimization: done), sim(a, .shutdown, verified: true)] {
            XCTAssertEqual(rules(run { $0.simulators?.devices = [s] }), [])
        }
        XCTAssertEqual(rules(run { $0.simulators?.devices = [self.sim(self.a, verified: true)]; $0.coordination = AdvisorCoordination(observedAt: self.now, leasedDevices: [self.a.lowercased()]) }), [])
        XCTAssertEqual(rules(run { $0.simulators?.devices = [self.sim(self.a, verified: true)]; $0.optimizer = nil }),
                       rules(run { $0.simulators?.devices = [self.sim(self.a, verified: true)] }), "SimSlim is not needed (D-299)")
        XCTAssertEqual(rules(run { $0.simulators?.devices = [self.sim(self.a)]; $0.optimizer?.availability = .notInstalled }), [], "no notice for someone who does not optimize")
        let broken = OptimizationFact(alreadyChanged: true, needsRecovery: true, refusal: "recovery_needed")
        XCTAssertEqual(try only(.optimizationInterrupted) { $0.simulators?.devices = [self.sim(self.a, verified: true, optimization: broken)] }.priority, .high)
    }

    func testUnknownVersionsAreOnlyReviewed() throws {
        let runtime = try only(.runtimeUnverified) { $0.simulators?.devices = [self.sim(self.a)] }
        XCTAssertEqual(runtime.action.availability, .reviewOnly)
        let ai = run { i in
            i.ai?.providers = [.init(id: "codex", name: "Codex CLI", version: nil, status: .untestedVersion), .init(id: "claude", name: "Claude", version: "1", status: .verified),
                               .init(id: "cursor", name: "Cursor", version: "2", status: .unsupported)]
        }
        XCTAssertEqual(ai.recommendations.map(\.id), ["compatibility.ai_provider"], "one recommendation for all tools")
        XCTAssertEqual(ai.recommendations.first?.subjects.map(\.name), ["Codex CLI", "Cursor 2"])
    }

    func testAQuietSimulatorSeemsIdleOnlyWithEnoughEvidence() throws {
        func load(_ cpu: [Double] = [0.4, 1, 0.2], seconds: Double = 180, ago: Double = 1) -> SimulatorLoad {
            SimulatorLoad(observedAt: now - ago, windowSeconds: seconds, cpuPercent: cpu, footprintBytes: 2 * gb)
        }
        func input(_ l: SimulatorLoad?, pinned: Bool = false, _ edit: (inout AdvisorInput) -> Void = { _ in }) -> AdvisorReport {
            run { i in
                var s = self.sim(self.a, pinned: pinned)
                s.load = l
                i.simulators?.devices = [s]
                i.optimizer = nil
                edit(&i)
            }
        }
        let r = try XCTUnwrap(input(load()).recommendations.first)
        XCTAssertEqual(r.rule, .simulatorIdle)
        XCTAssertEqual(r.action.availability, .reviewOnly)
        XCTAssertEqual(r.action.reasons, [.notDoneByLoadvian])
        XCTAssertTrue(r.limitations.contains(.simulatorMayBeInUse))
        XCTAssertEqual(evidence(r, .highestSimulatorCPU)?.value, .percent(1))
        XCTAssertEqual(evidence(r, .simulatorMemory)?.value, .bytes(2 * gb))
        for quiet in [input(nil), input(load([0.1, 0.1])), input(load(seconds: 60)), input(load([0.1, 30, 0.1])), input(load(ago: 3_600)), input(load(), pinned: true),
                      input(load()) { $0.coordination?.leasedDevices = [self.a] }, input(load()) { $0.coordination?.managedDevices = [self.a] },
                      input(load()) { $0.coordination?.activeWorkloads = 1 }, input(load()) { $0.coordination?.leasedDevices = nil }, input(load()) { $0.coordination = nil }] {
            XCTAssertFalse(rules(quiet).contains(.simulatorIdle))
        }
    }

    func testSimulatorReadingsStartOverAfterAGapOrARestart() {
        func scan(_ s: Double, pid: Int32 = 10, cpu: Double? = 1) -> AttributionScan {
            let at = MeasurementTimestamp(wallClock: now + s, monotonicNanoseconds: 0, uptimeNanoseconds: 0)
            let value: Measured<Double> = cpu.map { .valid($0, unit: "%", source: "t") } ?? .missing(unit: "%", source: "t", validity: .insufficientData)
            return AttributionScan(collectedAt: at, scanDurationSeconds: 0, processesListed: 1, processesRead: 1, exitedDuringScan: 0, deniedBasicInfo: 0, groups: [],
                                   simulatorDevices: [SimulatorDeviceAttribution(udid: a.lowercased(), status: .matchedPartial, launchdSimPID: pid, processCount: 1,
                                                                                 footprintBytes: .valid(7, unit: "bytes", source: "t"), cpuPercent: value, notes: [])],
                                   cpuIntervalSeconds: 5, notes: [])
        }
        var h = SimulatorLoadHistory()
        for s in [0.0, 30, 60, 90] { h.add(scan(s)) }
        XCTAssertEqual(h.loads[a]?.cpuPercent.count, 4)
        XCTAssertEqual(h.loads[a]?.windowSeconds, 90)
        h.add(scan(120, pid: 11))
        XCTAssertEqual(h.loads[a]?.cpuPercent.count, 1, "another start")
        h.add(scan(400, pid: 11))
        XCTAssertEqual(h.loads[a]?.cpuPercent.count, 1, "a pause")
        h.add(scan(410, pid: 11, cpu: nil))
        XCTAssertNil(h.loads[a], "a reading without a value ends the series")
        for s in [500.0, 530, 560] { h.add(scan(s)) }
        XCTAssertEqual(h.loads[a]?.cpuPercent.count, 3)
        for kind in [ApplicationKind.xcodebuild, .xctest] {
            var busy = scan(590)
            busy.groups = [GroupSummary(id: kind.rawValue, kind: kind, label: "x", key: nil, processCount: 1,
                                        footprintBytes: .valid(1, unit: "bytes", source: "t"), footprintUnreadableCount: 0,
                                        residentBytesNonAdditive: .valid(1, unit: "bytes", source: "t"),
                                        cpuPercent: .valid(0, unit: "%", source: "t"), confidence: .high, reasons: [], topProcesses: [])]
            h.add(busy)
            XCTAssertNil(h.loads[a], "a running Xcode build or test may use any simulator")
            for s in [600.0, 630, 660] { h.add(scan(s)) }
        }
    }

    /// An app counts as busy only after minutes of load without a pause; work that somebody started never does.
    func testAnAppThatKeepsTheProcessorBusy() throws {
        func scan(_ seconds: Double, _ cpu: Double, kind: ApplicationKind = .brave) -> AttributionScan {
            let at = MeasurementTimestamp(wallClock: now.addingTimeInterval(seconds), monotonicNanoseconds: UInt64((seconds + 1_000) * 1e9))
            return AttributionScan(collectedAt: at, scanDurationSeconds: 0, processesListed: 1, processesRead: 1, exitedDuringScan: 0, deniedBasicInfo: 0,
                                   groups: [GroupSummary(id: kind.rawValue, kind: kind, label: "App", key: nil, processCount: 1, footprintBytes: .valid(1, unit: "bytes", source: "t"), footprintUnreadableCount: 0,
                                                         residentBytesNonAdditive: .valid(1, unit: "bytes", source: "t"), cpuPercent: .valid(cpu, unit: "%", source: "t"), confidence: .high, reasons: [], topProcesses: [])],
                                   simulatorDevices: [], cpuIntervalSeconds: 60, notes: [])
        }
        func busy(_ values: [(Double, Double)], kind: ApplicationKind = .brave) -> [BusyApp] {
            var h = AppLoadHistory()
            for (t, c) in values { h.add(scan(t, c, kind: kind)) }
            return h.busy
        }
        let steady = [(-300.0, 120.0), (-240, 95), (-180, 130), (-120, 110), (-60, 99), (0, 101)]
        let b = busy(steady)
        XCTAssertEqual(b, [BusyApp(id: "brave", name: "App", observedAt: now, seconds: 300, lowestPercent: 95)])
        XCTAssertEqual(busy(Array(steady.dropFirst())), [], "too short")
        XCTAssertEqual(busy(steady.map { ($0.0, $0.0 == -180 ? 10 : $0.1) }), [], "a pause in the load")
        XCTAssertEqual(busy([(-600, 120), (-300, 120), (-200, 120), (-100, 120), (0, 120)]), [], "a gap between the readings")
        for k in [ApplicationKind.xcodebuild, .xctest, .simulatorDevice, .macosServices, .ambiguousRuntime, .otherUsers] { XCTAssertEqual(busy(steady, kind: k), [], k.rawValue) }
        let r = try only(.appBusy) { $0.busyApps = b }
        XCTAssertEqual(r.subjects.map(\.name), ["App"])
        XCTAssertEqual(r.action.destination, .resources)
        XCTAssertTrue(r.limitations.contains(.appMayBeWorking))
        XCTAssertFalse(rules(run { $0.busyApps = [BusyApp(id: "x", name: "x", observedAt: self.now - 86_400, seconds: 900, lowestPercent: 90)] }).contains(.appBusy), "old")
    }

    func testTheStoredMapGivesDatedAdvice() throws {
        let map = MapFacts(measuredAt: now - 3_600, aiTemporaryBytes: 14 * gb, grownID: "x", grownName: "Homebrew", before: gb, after: 4 * gb, since: now - 200_000)
        let r = run { $0.map = map }
        XCTAssertEqual(Set(rules(r)), [.placeGrowth, .aiTemporary])
        let t = try XCTUnwrap(r.recommendations.first { $0.rule == .aiTemporary })
        XCTAssertEqual(t.action.kind, .searchProjects)
        XCTAssertNil(t.benefit.upperBoundBytes, "the size of a folder is no promise")
        XCTAssertEqual(rules(run { i in
            i.map = map
            i.map?.measuredAt = self.now - 30 * 86_400
        }), [], "too old")
        XCTAssertEqual(rules(run { $0.map = MapFacts(measuredAt: self.now, aiTemporaryBytes: 5, grownID: "x", grownName: "x", before: 1, after: 2, since: self.now - 200_000) }), [])
        // A new look is refused under memory pressure; the dated plan is not.
        let low = run { i in
            i.volume?.freeBytes = 1
            i.storage = nil
            i.map = MapFacts(measuredAt: self.now - 86_400)
            i.host = self.host(.warning)
        }
        let d = try XCTUnwrap(low.recommendations.first { $0.rule == .diskLow })
        XCTAssertEqual([d.action.kind.rawValue, d.action.availability.rawValue], ["review_recovery_plan", "available"])
    }

    func testSeveralBootedSimulators() throws {
        let r = try only(.severalBooted) { $0.simulators?.devices = [self.sim(self.a), self.sim(self.b)]; $0.optimizer = nil }
        XCTAssertEqual(r.action.reasons, [.notDoneByLoadvian])
        XCTAssertEqual(rules(run { i in
            i.simulators?.devices = [self.sim(self.a), self.sim(self.b)]
            i.optimizer = nil
            i.coordination?.leasedDevices = [self.a, self.b]
        }), [], "both are reserved")
    }

    func testOldAndUnavailableSimulatorsAreReviewOnly() throws {
        let old = try only(.simulatorsOld) { $0.simulators?.devices = [self.sim(self.a, .shutdown, usedDaysAgo: 120)] }
        XCTAssertEqual(old.confidence, .low)
        XCTAssertTrue(old.limitations.contains(.ageIsNotDisuse))
        XCTAssertEqual(old.action.availability, .reviewOnly)
        XCTAssertEqual(evidence(old, .reportedSize)?.kind, .reported)
        XCTAssertEqual(try only(.simulatorsUnavailable) { $0.simulators?.devices = [self.sim(self.a, .shutdown, available: false)] }.action.availability, .reviewOnly)
        for s in [sim(a, .shutdown), sim(a, .shutdown, usedDaysAgo: 10), sim(a, .shutdown, usedDaysAgo: 120, pinned: true)] {
            XCTAssertEqual(rules(run { $0.simulators?.devices = [s] }), [])
        }
        XCTAssertEqual(rules(run { $0.simulators?.devices = [self.sim(self.a, .shutdown, usedDaysAgo: 120)]; $0.coordination?.managedDevices = [self.a] }), [])
        let rt = try only(.runtimesUnreferenced) { $0.runtimes?.withoutDevice = [.init(id: "r", name: "iOS 26.5", reportedBytes: nil)]; $0.simulators?.runtimeIDs = ["r"] }
        XCTAssertEqual(evidence(rt, .reportedSize)?.kind, .unknown)
        XCTAssertTrue(rt.limitations.contains(.runtimeMayBeNeeded))
        XCTAssertEqual(rt.action.reasons, [.notDoneByLoadvian])
        let open = try only(.runtimesUnreferenced) { $0.runtimes?.withoutDevice = [.init(id: "r", name: "iOS 18", reportedBytes: nil)]; $0.simulators?.runtimeIDs = ["r"]; $0.runtimeRemovable = true }
        XCTAssertEqual(open.action.reasons, [.needsApproval])
        // One that Loadvian needs itself is not proposed: it would refuse to remove it.
        func model(_ build: String) -> RuntimeDependencyModel {
            RuntimeDependencyResolver.resolve(inventory: SimulatorInventory(runtimes: [SimulatorRuntime(identifier: "r", name: "iOS", platform: nil, version: nil, buildVersion: build, availability: .available, isInternal: nil)],
                                                                            deviceTypes: [], devices: [], issues: [], isPartial: false, source: "t", collectedAt: SystemClock().now()), images: [])
        }
        XCTAssertEqual(RuntimeFacts.make(model("22A1"), at: now).withoutDevice.count, 1)
        XCTAssertEqual(RuntimeFacts.make(model(try XCTUnwrap(OptimizationCompatibility.requiredBuilds.first)), at: now).withoutDevice, [])
    }

    /// The runtime overview may be hours older than the device list.
    func testAnUnusedRuntimeMustBeConfirmedByTheCurrentDeviceList() throws {
        func result(_ devices: [SimulatorFact], installed: Set<String> = ["ios", "old"], partial: Bool = false, age: TimeInterval = 60) -> [String] {
            run { i in
                i.runtimes = RuntimeFacts(observedAt: self.now - 3 * 3_600, withoutDevice: [.init(id: "ios", name: "iOS", reportedBytes: 1), .init(id: "old", name: "Old", reportedBytes: 2)])
                i.simulators = SimulatorFacts(observedAt: self.now - age, partial: partial, devices: devices, runtimeIDs: installed)
            }.recommendations.filter { $0.rule == .runtimesUnreferenced }.flatMap(\.subjects).map(\.id)
        }
        XCTAssertEqual(result([]), ["ios", "old"])
        XCTAssertEqual(result([sim(a, .shutdown)]), ["old"], "a simulator was created since")
        XCTAssertEqual(result([sim(a, .shutdown, available: false)]), ["old"], "an unavailable simulator also refers to it")
        XCTAssertEqual(result([], installed: ["old"]), ["old"], "no longer installed")
        XCTAssertEqual(result([], installed: []), [])
        XCTAssertEqual(result([], partial: true), [])
        XCTAssertEqual(result([], age: 3_600), [], "an old device list proves nothing")
        var unnamed = sim(a, .shutdown)
        unnamed.runtimeID = nil
        XCTAssertEqual(result([unnamed]), [])
    }

    // MARK: Storage, cleanup, AI

    func testCleanupIsAvailableOnlyWithAnOpenGateAndTheService() throws {
        let closed = try only(.cleanupCandidates) { $0.storage?.candidates = [self.candidate()] }
        XCTAssertEqual(closed.action.availability, .reviewOnly)
        XCTAssertEqual(closed.action.reasons, [.executionNotInThisBuild])
        XCTAssertEqual(evidence(closed, .reclaimableUpperBound)?.kind, .estimate)
        XCTAssertEqual(closed.benefit, ExpectedBenefit(.freeSpaceUpTo, upperBoundBytes: 3 * gb))
        let open = try only(.cleanupCandidates) { $0.storage?.candidates = [self.candidate(12)]; $0.cleanupExecutable = true }
        XCTAssertEqual(open.action.availability, .available)
        XCTAssertEqual(open.action.reasons, [.needsApproval])
        XCTAssertEqual(open.priority, .medium)
        let alone = run { $0.storage?.candidates = [self.candidate()]; $0.cleanupExecutable = true; $0.coordination = nil }
        XCTAssertEqual(alone.recommendations.first?.action.availability, .blocked)
        let folder = try only(.cleanupCandidates) { $0.storage?.candidates = [self.candidate(executable: false)]; $0.cleanupExecutable = true }
        XCTAssertEqual(folder.action.reasons, [.notDoneByLoadvian])
        XCTAssertEqual(try only(.cleanupUnfinished) { $0.unfinishedCleanups = 1 }.priority, .high)
    }

    func testDiskSpaceAndLargeStorage() throws {
        let low = try only(.diskLow) { $0.volume?.freeBytes = UInt64(self.t.minFreeDiskBytes) - 1; $0.storage = nil }
        XCTAssertEqual(low.action.kind, .runFreshScan)
        XCTAssertEqual(low.benefit.code, .knowWhatUsesSpace)
        XCTAssertEqual(run { $0.volume?.freeBytes = UInt64(self.t.minFreeDiskBytes) }.state, .healthy)
        XCTAssertEqual(try only(.derivedDataLarge) { $0.storage?.derivedDataBytes = 40 * self.gb }.action.availability, .reviewOnly)
        let item = { (days: Double) in StorageFacts.Item(id: "i", name: "Archive", bytes: 2 * self.gb, lastModified: self.now - days * 86_400) }
        XCTAssertTrue(try only(.oldItems) { $0.storage?.reviewItems = [item(200)] }.limitations.contains(.ageIsNotDisuse))
        XCTAssertEqual(rules(run { $0.storage?.reviewItems = [item(5)] }), [])
    }

    func testAIStorageIsProtectedAndNeverACleanup() throws {
        let r = run { i in
            i.ai = AIFacts(measuredAt: self.now, families: [.init(name: "Claude", bytes: 30 * self.gb, protectedBytes: 29 * self.gb)],
                           projects: [.init(id: "p", name: "Shop", bytes: 9 * self.gb, verified: false)], oldScopes: 2, oldBytes: 2 * self.gb,
                           growth: [.init(family: "Claude", baselineBytes: 20 * self.gb, currentBytes: 30 * self.gb, baselineAt: self.now - 86_400, currentAt: self.now)])
        }
        XCTAssertEqual(Set(rules(r)), [.aiStorageLarge, .aiOld, .aiGrowth])
        for x in r.recommendations {
            XCTAssertEqual(x.action.availability, .reviewOnly)
            XCTAssertEqual(x.action.kind, .reviewAIStorage)
            XCTAssertNil(x.benefit.upperBoundBytes, "no space is promised")
        }
        let large = try XCTUnwrap(r.recommendations.first { $0.rule == .aiStorageLarge })
        XCTAssertEqual(large.includes, [.aiProjectLarge])
        XCTAssertEqual(evidence(large, .projectBytes)?.kind, .estimate)
        XCTAssertTrue(large.limitations.contains(.probableAttribution))
        XCTAssertEqual(try only(.aiProjectLarge) { $0.ai?.projects = [.init(id: "p", name: "Shop", bytes: self.gb, verified: false)] }.confidence, .low)
    }

    func testGrowthNeedsTwoComparableMeasurements() {
        let r = run { $0.ai?.growth = [.init(family: "Codex", baselineBytes: nil, currentBytes: nil, baselineAt: self.now - 86_400, currentAt: self.now)] }
        XCTAssertEqual(rules(r), [])
        XCTAssertEqual(r.gaps.map(\.code), [.aiGrowthNotComparable])
        XCTAssertEqual(rules(run { $0.ai?.growth = [.init(family: "Codex", baselineBytes: 9 * self.gb, currentBytes: self.gb, baselineAt: self.now - 86_400, currentAt: self.now)] }), [])
    }

    func testTheDemoOffersNoScanAndNoCleanup() {
        let r = run { $0.demo = true; $0.simulators = nil; $0.ai = nil; $0.storage?.candidates = [self.candidate()]; $0.cleanupExecutable = true }
        XCTAssertEqual(r.gaps, [])
        XCTAssertEqual(r.recommendations.first?.action.availability, .reviewOnly)
        XCTAssertEqual(r.recommendations.first?.action.reasons, [.demo])
    }

    // MARK: Model

    func testReportSurvivesJSON() throws {
        let r = run { i in
            i.host = self.host(.warning, cpu: 99)
            i.storage?.candidates = [self.candidate()]
            i.ai?.growth = [.init(family: "Codex", baselineBytes: self.gb, currentBytes: 5 * self.gb, baselineAt: self.now - 86_400, currentAt: self.now)]
        }
        XCTAssertEqual(try JSONDecoder().decode(AdvisorReport.self, from: JSONEncoder().encode(r)), r)
    }

    func testEveryCodeHasAnEnglishText() {
        func has(_ k: String) { XCTAssertNotNil(AdvisorText.table["advice." + k], k) }
        for r in AdvisorRule.allCases { has("rule.\(r.rawValue).title"); has("rule.\(r.rawValue).body") }
        RecommendationCategory.allCases.forEach { has("category." + $0.rawValue) }
        RecommendationPriority.allCases.forEach { has("priority." + $0.rawValue) }
        RecommendationConfidence.allCases.forEach { has("confidence." + $0.rawValue) }
        EvidenceKind.allCases.forEach { has("kind." + $0.rawValue) }
        EvidenceKey.allCases.forEach { has("evidence." + $0.rawValue) }
        BenefitCode.allCases.forEach { has("benefit." + $0.rawValue) }
        LimitationCode.allCases.forEach { has("limit." + $0.rawValue) }
        ActionKind.allCases.forEach { has("action." + $0.rawValue) }
        ActionAvailability.allCases.forEach { has("availability." + $0.rawValue) }
        ActionReason.allCases.forEach { has("reason." + $0.rawValue) }
        AdvisorGapCode.allCases.forEach { has("gap." + $0.rawValue) }
        for s in AdvisorState.allCases { has("state.\(s.rawValue).title"); has("state.\(s.rawValue).body") }
        for s in [AICompatibilityStatus.untestedVersion, .unsupported, .inaccessible] { has("value." + s.rawValue) }
        for s in ["normal", "warning", "critical", "unknown", "tested", "untested_newer", "untested_older"] { has("value." + s) }
    }

    /// The reducer keeps protected data out of the candidates (synthetic inventory, real review rules).
    func testStorageFactsComeFromTheReviewOnly() {
        let inv = DemoStorageFixture.inventory(at: now)
        let review = CleanupReviewBuilder.review(inv, context: DemoStorageFixture.context)
        let f = StorageFacts.make(inv, review: review)
        let eligible = Set(review.candidates.filter { $0.cleanupClass == .potentiallyEligible }.compactMap(\.target.projectDirectory))
        XCTAssertFalse(eligible.isEmpty)
        XCTAssertEqual(Set(f.candidates.map(\.id)), eligible)
        let protected = Set(review.candidates.filter { $0.cleanupClass == .protected }.map(\.id))
        XCTAssertTrue(f.reviewItems.allSatisfy { !protected.contains($0.id) })
        XCTAssertFalse(f.reviewItems.contains { i in inv.items.first { $0.id == i.id }?.protection.status == .protected })
    }
}
