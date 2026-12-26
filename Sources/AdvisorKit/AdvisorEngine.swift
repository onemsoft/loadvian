import Darwin
import Foundation
import PolicyKit
import SRMCore
import StorageKit

// M11: deterministic rules over `AdvisorInput`. Same input, same report. No I/O, no clock, no state, no learning.
//
//   facts → current? (else a gap) → rules → one recommendation per cause → order → limit
//
// Memory, swap, CPU and free-disk thresholds are the policy engine's, so the app, the service and the advisor describe the
// Mac with the same numbers. The other limits only decide what is worth mentioning; like those of the policy engine they
// are chosen, not calibrated.

public struct AdvisorLimits: Sendable, Hashable {
    public var hostSeconds: TimeInterval = 90
    public var volumeSeconds: TimeInterval = 300
    public var coordinationSeconds: TimeInterval = 120
    public var processSeconds: TimeInterval = 300
    public var simulatorSeconds: TimeInterval = 900
    /// Same as the "older than" label of the Storage page.
    public var storageSeconds: TimeInterval = 6 * 3_600
    public var aiSeconds: TimeInterval = 7 * 86_400
    public var clockTolerance: TimeInterval = 60
    /// Fewer readings, or a shorter time, do not show a lasting load.
    public var lastingReadings = 3
    public var lastingSeconds: TimeInterval = 10
    /// A simulator "seems idle" when no reading over this time reaches this share of one core. Starting values, not calibrated.
    public var idleSeconds: TimeInterval = 120
    public var idleCPUPercent = 5.0
    public var oldDays = 90
    public var largeBytes: UInt64 = 10_000_000_000
    public var notableBytes: UInt64 = 1_000_000_000
    public var maxRecommendations = 20
    public var maxSubjects = 5
    public var maxEvidence = 10

    public init() {}
}

public enum AdvisorEngine {
    /// Recommendations with the same cause become one.
    enum Cause: Hashable {
        case memory, cpu, disk, aiSize
        case own(String)
    }

    struct Draft {
        var cause: Cause
        var value: Recommendation
    }

    public static func evaluate(_ input: AdvisorInput, limits: AdvisorLimits = AdvisorLimits()) -> AdvisorReport {
        var run = Run(i: input, l: limits)
        run.host()
        run.workloads()
        run.simulators()
        run.storage()
        run.ai()
        run.compatibility()
        let merged = merge(run.drafts, limits).sorted {
            ($0.priority.rank, AdvisorRule.allCases.firstIndex(of: $0.rule)!, $0.id) < ($1.priority.rank, AdvisorRule.allCases.firstIndex(of: $1.rule)!, $1.id)
        }
        let shown = Array(merged.prefix(max(0, limits.maxRecommendations)))
        let blind = run.gaps.contains { $0.code == .hostUnavailable || $0.code == .pressureUnknown }
        let state: AdvisorState = if shown.contains(where: { $0.priority <= .high }) { .attention }
            else if blind { .insufficient } else if !shown.isEmpty { .suggestions } else { .healthy }
        return AdvisorReport(generatedAt: input.now, state: state, recommendations: shown, gaps: run.gaps, omitted: merged.count - shown.count)
    }

    /// The most urgent one of a cause stays and takes over the evidence and limits of the others; earlier rules win ties.
    private static func merge(_ drafts: [Draft], _ l: AdvisorLimits) -> [Recommendation] {
        var order: [Cause] = []
        var groups: [Cause: [Recommendation]] = [:]
        for d in drafts {
            if groups[d.cause] == nil { order.append(d.cause) }
            groups[d.cause, default: []].append(d.value)
        }
        return order.map { cause in
            let all = groups[cause]!
            let lead = all.indices.min { (all[$0].priority.rank, $0) < (all[$1].priority.rank, $1) }!
            var r = all[lead]
            for (n, other) in all.enumerated() where n != lead {
                if other.rule != r.rule, !r.includes.contains(other.rule) { r.includes.append(other.rule) }
                for e in other.evidence where !r.evidence.contains(where: { $0.key == e.key }) { r.evidence.append(e) }
                for c in other.limitations where !r.limitations.contains(c) { r.limitations.append(c) }
                r.observedAt = min(r.observedAt, other.observedAt)
            }
            r.evidence = Array(r.evidence.prefix(l.maxEvidence))
            return r
        }
    }

    struct Run {
        let i: AdvisorInput
        let l: AdvisorLimits
        var drafts: [Draft] = []
        var gaps: [AdvisorGap] = []

        // MARK: Freshness

        func current(_ at: Date, _ seconds: TimeInterval) -> Bool {
            let age = i.now.timeIntervalSince(at)
            return age <= seconds && age >= -l.clockTolerance
        }

        /// The service, only while its state is current.
        var service: AdvisorCoordination? { i.coordination.flatMap { current($0.observedAt, l.coordinationSeconds) ? $0 : nil } }
        var freshHost: HostFacts? { i.host.flatMap { current($0.observedAt, l.hostSeconds) ? $0 : nil } }
        var devices: SimulatorFacts? { i.simulators.flatMap { current($0.observedAt, l.simulatorSeconds) ? $0 : nil } }
        var processes: ProcessFacts? { i.processes.flatMap { current($0.observedAt, l.processSeconds) ? $0 : nil } }
        var scan: StorageFacts? { i.storage.flatMap { $0.scanned && current($0.observedAt, l.storageSeconds) ? $0 : nil } }

        // MARK: Building

        mutating func add(_ rule: AdvisorRule, scope: String? = nil, cause: Cause? = nil, _ priority: RecommendationPriority,
                          _ confidence: RecommendationConfidence, at: Date, _ evidence: [RecommendationEvidence], _ benefit: ExpectedBenefit,
                          _ limitations: [LimitationCode], _ action: RecommendedAction, subjects: [RecommendationSubject] = []) {
            let id = rule.rawValue + (scope.map { ":" + $0 } ?? "")
            drafts.append(Draft(cause: cause ?? .own(id), value: Recommendation(
                id: id, rule: rule, category: rule.category, priority: priority, confidence: confidence, observedAt: at, evidence: evidence,
                benefit: benefit, limitations: limitations, action: action, subjects: Array(subjects.prefix(l.maxSubjects)),
                subjectCount: subjects.count, includes: [])))
        }

        mutating func gap(_ code: AdvisorGapCode, at: Date? = nil, _ action: RecommendedAction? = nil) {
            gaps.append(AdvisorGap(code: code, observedAt: at, action: action))
        }

        /// A detailed scan runs only at normal memory pressure and while the service is not holding work back.
        func freshScan(_ destination: AdvisorDestination, command: String) -> RecommendedAction {
            var reasons: [ActionReason] = []
            if i.demo { reasons.append(.demo) }
            if freshHost?.pressure != .normal { reasons.append(.memoryPressure) }
            if let s = service {
                if s.constrained == nil { reasons.append(.serviceDataIncomplete) } else if s.constrained == true { reasons.append(.policyConstrained) }
            }
            return RecommendedAction(.runFreshScan, destination, reasons.isEmpty ? .available : .blocked, reasons, command: command)
        }

        /// Running simulators without a known reservation (see `reservationLimit`). Nil without a device list.
        var freeBooted: [SimulatorFact]? {
            devices.map { d in d.devices.filter { $0.state == .booted && !(service?.leasedDevices?.contains($0.udid) ?? false) } }
        }

        var reservationLimit: LimitationCode { service?.leasedDevices == nil ? .leasesUnknown : .simulatorMayBeInUse }

        /// Simulators for which the existing optimization workflow can be opened with a real chance. Empty while the
        /// service did not say which simulators are in use.
        var optimizable: [SimulatorFact] { service?.useIsKnown == true ? optimizationCandidates : [] }

        /// What fits apart from reservations and running work.
        var optimizationCandidates: [SimulatorFact] {
            (freeBooted ?? []).filter {
                $0.available == true && $0.optimizationVerified && $0.optimization?.refusal == nil && $0.optimization?.alreadyChanged != true
                    && $0.optimization?.needsRecovery != true
            }
        }

        var optimizationAction: RecommendedAction {
            var reasons: [ActionReason] = []
            if i.demo { reasons.append(.demo) }
            if service == nil { reasons.append(.serviceNotConnected) }
            // The optimization service refuses at critical or unknown pressure.
            if let p = freshHost?.pressure, p == .normal || p == .warning {} else { reasons.append(.memoryPressure) }
            return RecommendedAction(.reviewOptimization, .simulators, reasons.isEmpty ? .available : .blocked,
                                     reasons.isEmpty ? [.needsApproval] : reasons, command: "loadvian optimize status <UDID>")
        }

        func subjects(_ d: [SimulatorFact]) -> [RecommendationSubject] { d.map { .init(id: $0.udid, name: $0.name) } }

        /// Median of the readings. One peak is not a load.
        func lasting(_ values: [Double], _ h: HostFacts) -> (value: Double, confident: Bool)? {
            let v = values.filter { $0.isFinite && $0 >= 0 }.sorted()
            guard !v.isEmpty else { return nil }
            return (v[(v.count - 1) / 2], v.count >= l.lastingReadings && h.windowSeconds >= l.lastingSeconds)
        }

        // MARK: Memory, swap, CPU

        mutating func host() {
            guard let h = freshHost else {
                gap(.hostUnavailable, at: i.host?.observedAt)
                return
            }
            if !h.pressure.isKnown { gap(.pressureUnknown, at: h.observedAt) }
            let swap = lasting(h.swapOutBytesPerSecond, h), cpu = lasting(h.cpuBusyPercent, h)
            if swap == nil || cpu == nil { gap(.ratesPending, at: h.observedAt) }

            let booted = devices?.devices.filter { $0.state == .booted }.count
            func load(_ extra: [RecommendationEvidence]) -> [RecommendationEvidence] {
                var e = extra
                if let booted, booted > 0 { e.append(.init(.bootedSimulators, .measured, .count(booted))) }
                if let n = service?.activeWorkloads, n > 0 { e.append(.init(.activeWorkloads, .measured, .count(n))) }
                return e
            }

            let swapHigh = swap.map { $0.value >= i.thresholds.swapOutWarnBytesPerSecond } ?? false
            let swapCritical = swap.map { $0.value >= i.thresholds.swapOutCriticalBytesPerSecond } ?? false
            if h.pressure == .warning || h.pressure == .critical || swapHigh {
                var e: [RecommendationEvidence] = [.init(.memoryPressure, h.pressure.isKnown ? .measured : .unknown, .code(h.pressure.label))]
                if let swap { e.append(.init(.swapOutRate, .measured, .bytesPerSecond(swap.value))) }
                if let u = h.swapUsedBytes { e.append(.init(.swapUsed, .measured, .bytes(u))) }
                var limits: [LimitationCode] = [.gainNotPredictable]
                if let p = processes, let g = p.memoryGroup, let b = p.memoryBytes {
                    e += [.init(p.memoryComplete ? .largestMemoryGroup : .largestMeasuredMemoryGroup, .measured, .text(g)), .init(.largestMemoryBytes, .measured, .bytes(b))]
                    if !p.memoryComplete { limits.append(.processGroupsIncomplete) }
                }
                // What the user can influence first: an optimization, a free simulator, running work, any program.
                let action: RecommendedAction
                var about: [SimulatorFact] = []
                if h.pressure != .critical, !optimizable.isEmpty, optimizationAction.availability == .available {
                    action = optimizationAction
                    about = optimizable
                } else if let free = freeBooted, !free.isEmpty {
                    action = RecommendedAction(.reviewSimulator, .simulators, .reviewOnly, [.notDoneByLoadvian])
                    about = free
                    limits.append(reservationLimit)
                } else if let n = service?.activeWorkloads, n > 0 {
                    action = RecommendedAction(.reviewWorkloadPolicy, .policies)
                } else {
                    action = RecommendedAction(.reviewResources, .resources)
                }
                let byPressure = h.pressure == .warning || h.pressure == .critical
                let sure = byPressure || swap?.confident == true
                if !sure { limits.append(.fewReadings) }
                let priority: RecommendationPriority = h.pressure == .critical || (swapCritical && sure) ? .critical : (sure ? .high : .medium)
                add(byPressure ? .memoryPressure : .swapActivity, cause: .memory, priority, sure ? .high : .low, at: h.observedAt, load(e),
                    ExpectedBenefit(.lessMemoryLoad), limits, action, subjects: subjects(about))
            }

            if let cpu, cpu.value >= i.thresholds.cpuBusyDeferPercent {
                var e: [RecommendationEvidence] = [.init(.cpuBusy, .measured, .percent(cpu.value))]
                if let g = processes?.cpuGroup { e.append(.init(.largestCPUGroup, .measured, .text(g))) }
                let working = (service?.activeWorkloads ?? 0) > 0
                add(.cpuSaturated, cause: .cpu, cpu.confident ? .medium : .low, cpu.confident ? .high : .low, at: h.observedAt, load(e),
                    ExpectedBenefit(.lessCPULoad), cpu.confident ? [.gainNotPredictable] : [.gainNotPredictable, .fewReadings],
                    working ? RecommendedAction(.reviewWorkloadPolicy, .policies) : RecommendedAction(.reviewResources, .resources))
            }
            for a in i.busyApps.prefix(3) where current(a.observedAt, l.processSeconds) {
                add(.appBusy, scope: a.id, .medium, .high, at: a.observedAt,
                    [.init(.lowestAppCPU, .measured, .percent(a.lowestPercent)), .init(.busyMinutes, .measured, .count(Int(a.seconds / 60)))],
                    ExpectedBenefit(.lessCPULoad), [.appMayBeWorking, .gainNotPredictable], RecommendedAction(.reviewResources, .resources),
                    subjects: [RecommendationSubject(id: a.id, name: a.name)])
            }
        }

        // MARK: Coordination

        mutating func workloads() {
            guard let s = service else {
                gap(.serviceNotObserved, at: i.coordination?.observedAt, RecommendedAction(.startService, .overview))
                return
            }
            if s.partial { gap(.servicePartial, at: s.observedAt) }
            if s.recovery {
                add(.serviceRecovery, .high, .high, at: s.observedAt, [], ExpectedBenefit(.coordinationRecovers), [],
                    RecommendedAction(.reviewWorkloadPolicy, .policies))
            }
            if let n = s.pendingApprovals, n > 0 {
                add(.approvalsPending, .medium, .high, at: s.observedAt, [.init(.pendingApprovals, .measured, .count(n))],
                    ExpectedBenefit(.waitingWorkStarts), [], RecommendedAction(.reviewApprovals, .production, .available, [.needsApproval]))
            }
            // In recovery mode every managed device counts as quarantined: the service itself is the cause.
            if let n = s.quarantinedDevices, n > 0, !s.recovery {
                add(.quarantined, .medium, .high, at: s.observedAt, [.init(.quarantinedDevices, .measured, .count(n))],
                    ExpectedBenefit(.deviceUsableAgain), [], RecommendedAction(.reviewSimulator, .production, .available, [.needsApproval],
                                                                              command: "loadvian pool list"))
            }
            if let n = s.queuedWorkloads, n > 0 {
                var e: [RecommendationEvidence] = [.init(.queuedWorkloads, .measured, .count(n))]
                if let r = s.waitReasons.first { e.append(.init(.waitReason, .measured, .code(r.rawValue))) }
                if let a = s.activeWorkloads, a > 0 { e.append(.init(.activeWorkloads, .measured, .count(a))) }
                if let d = s.leasedDevices, !d.isEmpty { e.append(.init(.leasedSimulators, .measured, .count(d.count))) }
                add(.queueWaiting, cause: Self.cause(of: s.waitReasons), .medium, .high, at: s.observedAt, e, ExpectedBenefit(.waitingWorkStarts), [],
                    RecommendedAction(.reviewWorkloadPolicy, .queue))
            }
        }

        /// Work that waits because of the Mac's condition is a consequence of that condition.
        static func cause(of reasons: [PolicyReasonCode]) -> Cause? {
            switch reasons.first {
            case .memoryPressureCritical, .memoryPressureWarning, .swapActivityCritical, .swapActivityHigh: .memory
            case .cpuSaturated: .cpu
            case .diskBelowFloor: .disk
            default: nil
            }
        }

        // MARK: Simulators

        mutating func simulators() {
            guard let d = devices else {
                // The demo shows no simulators of this Mac.
                if !i.demo { gap(.simulatorsUnavailable, at: i.simulators?.observedAt) }
                return
            }
            if d.partial { gap(.simulatorsPartial, at: d.observedAt) }
            let booted = d.devices.filter { $0.state == .booted }
            let free = freeBooted ?? []

            let interrupted = d.devices.filter { $0.optimization?.needsRecovery == true }
            if !interrupted.isEmpty {
                add(.optimizationInterrupted, .high, .high, at: d.observedAt, [.init(.interruptedOperations, .measured, .count(interrupted.count))],
                    ExpectedBenefit(.deviceUsableAgain), [],
                    RecommendedAction(.reviewOptimization, .simulators, service == nil ? .blocked : .available, service == nil ? [.serviceNotConnected] : [],
                                      command: "loadvian optimize status <UDID>"), subjects: subjects(interrupted))
            }
            // "Seems idle", never "unused": an open app that waits for the user looks the same.
            let idle = free.filter { x in
                guard service?.useIsKnown == true, service?.activeWorkloads == 0, !x.pinned, service?.managedDevices?.contains(x.udid) == false,
                      let load = x.load, current(load.observedAt, l.hostSeconds) else { return false }
                return load.cpuPercent.count >= l.lastingReadings && load.windowSeconds >= l.idleSeconds
                    && load.cpuPercent.allSatisfy { $0 < l.idleCPUPercent }
            }
            if !idle.isEmpty {
                let loads = idle.compactMap(\.load), sizes = loads.compactMap(\.footprintBytes)
                add(.simulatorIdle, .low, .medium, at: loads.map(\.observedAt).min() ?? d.observedAt,
                    [.init(.highestSimulatorCPU, .measured, .percent(loads.flatMap(\.cpuPercent).max() ?? 0)),
                     .bytes(.simulatorMemory, .measured, sizes.count == idle.count ? StorageInventoryBuilder.saturatingSum(sizes) : nil)],
                    ExpectedBenefit(.lessMemoryLoad), [.simulatorMayBeInUse, .gainNotPredictable],
                    i.simulatorShutdown ? RecommendedAction(.reviewSimulator, .simulators, .available, [.needsApproval])
                        : RecommendedAction(.reviewSimulator, .simulators, .reviewOnly, [.notDoneByLoadvian]), subjects: subjects(idle))
            }
            if booted.count >= 2, !free.isEmpty {
                var e: [RecommendationEvidence] = [.init(.bootedSimulators, .measured, .count(booted.count))]
                if let held = service?.leasedDevices { e.append(.init(.leasedSimulators, .measured, .count(booted.filter { held.contains($0.udid) }.count))) }
                let optimize = !optimizable.isEmpty && optimizationAction.availability == .available
                add(.severalBooted, cause: .memory, .medium, .high, at: d.observedAt, e, ExpectedBenefit(.lessMemoryLoad),
                    [.gainNotPredictable, reservationLimit],
                    optimize ? optimizationAction : RecommendedAction(.reviewSimulator, .simulators, .reviewOnly, [.notDoneByLoadvian]),
                    subjects: subjects(optimize ? optimizable : free))
            }
            // Without reservations and running work the answer is unknown, whether the service is missing or only one request failed.
            if !optimizationCandidates.isEmpty, service?.useIsKnown != true {
                gap(.optimizationUnknown, at: service?.observedAt, service == nil ? RecommendedAction(.startService, .overview) : nil)
            }
            if !optimizable.isEmpty {
                let asked = optimizable.allSatisfy { $0.optimization != nil }
                add(.optimizationPossible, cause: .memory, .low, asked ? .high : .medium, at: d.observedAt,
                    [.init(.eligibleSimulators, .measured, .count(optimizable.count))], ExpectedBenefit(.fewerBackgroundServices),
                    [.gainNotPredictable, .stopsSimulatorFeatures, .untilNextStart], optimizationAction, subjects: subjects(optimizable))
            }

            // Never proposed for what is in use, managed or pinned, nor while that is unknown.
            func untouched(_ x: SimulatorFact) -> Bool {
                guard let managed = service?.managedDevices, let leased = service?.leasedDevices else { return false }
                return x.state == .shutdown && !x.pinned && !managed.contains(x.udid) && !leased.contains(x.udid)
            }
            func reported(_ x: [SimulatorFact]) -> RecommendationEvidence {
                let sizes = x.compactMap(\.reportedBytes)
                return .bytes(.reportedSize, .reported, sizes.count == x.count ? StorageInventoryBuilder.saturatingSum(sizes) : nil)
            }
            let review = RecommendedAction(.reviewSimulator, .simulators, .reviewOnly, [.notDoneByLoadvian])
            let gone = d.devices.filter { $0.available == false && untouched($0) }
            if !gone.isEmpty {
                add(.simulatorsUnavailable, .low, .high, at: d.observedAt, [.init(.unavailableSimulators, .measured, .count(gone.count)), reported(gone)],
                    ExpectedBenefit(.freeSpaceUnknown), [.simulatorDataIsLost, .reportedNotMeasured, .runtimeMayBeNeeded], review, subjects: subjects(gone))
            }
            let limit = i.now.addingTimeInterval(-Double(l.oldDays) * 86_400)
            let old = d.devices.filter { x in x.available == true && untouched(x) && (x.lastUsedAt.map { $0 < limit } ?? false) }
            if !old.isEmpty {
                add(.simulatorsOld, .low, .low, at: d.observedAt, [.init(.unusedSinceDays, .reported, .count(l.oldDays)), reported(old)],
                    ExpectedBenefit(.freeSpaceUnknown), [.ageIsNotDisuse, .simulatorDataIsLost, .reportedNotMeasured], review, subjects: subjects(old))
            }
            // The runtime overview can be hours older than the device list. Both must agree: still installed, and no simulator
            // of the current, complete list uses it. A simulator without a named runtime could use any of them.
            let used = d.devices.map(\.runtimeID)
            let unused = d.partial || used.contains(nil) ? [] : (i.runtimes?.withoutDevice ?? []).filter { d.runtimeIDs.contains($0.id) && !used.contains($0.id) }
            if let r = i.runtimes, current(r.observedAt, l.storageSeconds), !unused.isEmpty {
                let sizes = unused.compactMap(\.reportedBytes)
                add(.runtimesUnreferenced, .low, .medium, at: min(r.observedAt, d.observedAt),
                    [.init(.runtimeCount, .measured, .count(unused.count)),
                     .bytes(.reportedSize, .reported, sizes.count == unused.count ? StorageInventoryBuilder.saturatingSum(sizes) : nil)],
                    ExpectedBenefit(.freeSpaceUnknown), [.runtimeMayBeNeeded, .reportedNotMeasured],
                    !i.demo && i.runtimeRemovable
                        ? RecommendedAction(.reviewSimulator, .simulators, .available, [.needsApproval], command: "loadvian storage runtimes")
                        : RecommendedAction(.reviewSimulator, .simulators, .reviewOnly, [.notDoneByLoadvian], command: "loadvian storage runtimes"),
                    subjects: unused.map { .init(id: $0.id, name: $0.name) })
            }
        }

        // MARK: Storage and cleanup

        /// The plan can be read at any time; removing needs the gate and an approval.
        func cleanupAction(_ candidates: [StorageFacts.Candidate]) -> RecommendedAction {
            if i.demo { return RecommendedAction(.reviewCleanupPlan, .storage, .reviewOnly, [.demo]) }
            guard candidates.contains(where: \.executable) else { return RecommendedAction(.reviewCleanupPlan, .storage, .reviewOnly, [.notDoneByLoadvian]) }
            guard i.cleanupExecutable else { return RecommendedAction(.reviewCleanupPlan, .storage, .reviewOnly, [.executionNotInThisBuild]) }
            guard let s = service else { return RecommendedAction(.reviewCleanupPlan, .storage, .blocked, [.serviceNotConnected]) }
            guard s.useIsKnown else { return RecommendedAction(.reviewCleanupPlan, .storage, .blocked, [.serviceDataIncomplete]) }
            return RecommendedAction(.reviewCleanupPlan, .storage, .available, [.needsApproval])
        }

        mutating func storage() {
            let rescan = freshScan(.storage, command: "loadvian storage scan")
            if let s = i.storage, s.scanned {
                if !current(s.observedAt, l.storageSeconds) { gap(.storageStale, at: s.observedAt, rescan) } else if s.partial { gap(.storagePartial, at: s.observedAt, rescan) }
            } else {
                gap(.storageNotScanned, rescan)
            }
            let candidates = scan?.candidates ?? []
            let sizes = candidates.compactMap(\.upperBytes)
            let upper = sizes.isEmpty ? nil : StorageInventoryBuilder.saturatingSum(sizes)
            let partial: [LimitationCode] = scan?.partial == true ? [.partialScan] : []

            if let v = i.volume, current(v.observedAt, l.volumeSeconds), let free = v.freeBytes {
                let floor = UInt64(max(0, i.thresholds.minFreeDiskBytes))
                if free < floor {
                    var e: [RecommendationEvidence] = [.init(.freeDisk, .measured, .bytes(free)), .init(.freeDiskFloor, .measured, .bytes(floor))]
                    if let s = scan, let c = s.largestCategory, let b = s.largestCategoryBytes {
                        e += [.init(.largestCategory, .measured, .code(c)), .init(.largestCategoryBytes, .measured, .bytes(b))]
                    }
                    // Under memory pressure a new look is refused, so the dated plan is the way that is open.
                    let plan = !i.demo && i.map != nil && (scan == nil || candidates.isEmpty)
                    let action = plan ? RecommendedAction(.reviewRecoveryPlan, .storage, command: "loadvian map --last --goal 50GB") : scan == nil ? rescan : cleanupAction(candidates)
                    add(.diskLow, cause: .disk, .high, .high, at: v.observedAt, e,
                        upper.map { ExpectedBenefit(.freeSpaceUpTo, upperBoundBytes: $0) } ?? ExpectedBenefit(scan == nil ? .knowWhatUsesSpace : .freeSpaceUnknown),
                        partial, action)
                }
            } else {
                gap(.diskUnknown, at: i.volume?.observedAt)
            }

            if i.unfinishedCleanups > 0 {
                add(.cleanupUnfinished, .high, .high, at: i.now, [.init(.interruptedOperations, .measured, .count(i.unfinishedCleanups))],
                    ExpectedBenefit(.freeSpaceUnknown), [],
                    RecommendedAction(.reviewCleanupPlan, .storage, i.cleanupExecutable ? .available : .reviewOnly,
                                      i.cleanupExecutable ? [.needsApproval] : [.executionNotInThisBuild], command: "loadvian cleanup history"))
            }
            if !i.demo, let m = i.map, current(m.measuredAt, l.aiSeconds) {
                if let id = m.grownID, let name = m.grownName, let b = m.before, let a = m.after, let since = m.since, a > b, a - b >= l.notableBytes {
                    add(.placeGrowth, .low, .high, at: m.measuredAt,
                        [.init(.growthDelta, .measured, .bytes(a - b)), .init(.growthBaseline, .measured, .bytes(b)), .init(.growthCurrent, .measured, .bytes(a)),
                         .init(.growthSince, .measured, .date(since))],
                        ExpectedBenefit(.knowWhatUsesSpace), [], RecommendedAction(.reviewRecoveryPlan, .storage, command: "loadvian map --last"), subjects: [.init(id: id, name: name)])
                }
                if let b = m.aiTemporaryBytes, b >= l.notableBytes {
                    add(.aiTemporary, b >= l.largeBytes ? .medium : .low, .high, at: m.measuredAt, [.init(.aiTemporarySize, .measured, .bytes(b))],
                        ExpectedBenefit(.freeSpaceUnknown), [.sessionMayNeedIt], RecommendedAction(.searchProjects, .storage, .available, [.needsApproval], command: "loadvian artifacts /private/tmp/claude-\(getuid())"))
                }
            }
            guard let s = scan else { return }
            if !candidates.isEmpty {
                add(.cleanupCandidates, cause: .disk, (upper ?? 0) >= l.largeBytes ? .medium : .low, .medium, at: s.observedAt,
                    [.init(.cleanupProjects, .measured, .count(candidates.count)), .bytes(.reclaimableUpperBound, .estimate, upper)],
                    upper.map { ExpectedBenefit(.freeSpaceUpTo, upperBoundBytes: $0) } ?? ExpectedBenefit(.freeSpaceUnknown),
                    [.upperBoundOnly, .nextBuildIsSlower, .deletionIsFinal] + partial, cleanupAction(candidates),
                    subjects: candidates.map { .init(id: $0.id, name: $0.name) })
            }
            if let b = s.derivedDataBytes, b >= l.largeBytes {
                add(.derivedDataLarge, cause: .disk, .low, .high, at: s.observedAt, [.init(.derivedDataSize, .measured, .bytes(b))],
                    ExpectedBenefit(.knowWhatUsesSpace), [.clonesCountedTwice] + partial, cleanupAction([]))
            }
            let limit = i.now.addingTimeInterval(-Double(l.oldDays) * 86_400)
            let old = s.reviewItems.filter { $0.lastModified < limit }.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
            let total = StorageInventoryBuilder.saturatingSum(old.map(\.bytes))
            if total >= l.notableBytes {
                add(.oldItems, .low, .low, at: s.observedAt,
                    [.init(.oldItems, .measured, .count(old.count)), .init(.oldItemsSize, .measured, .bytes(total)),
                     .init(.unusedSinceDays, .measured, .count(l.oldDays))],
                    ExpectedBenefit(.freeSpaceUnknown), [.ageIsNotDisuse, .clonesCountedTwice] + partial, cleanupAction([]),
                    subjects: old.map { .init(id: $0.id, name: $0.name) })
            }
        }

        // MARK: AI tools

        mutating func ai() {
            guard !i.demo else { return }
            let rescan = freshScan(.aiOverview, command: "loadvian storage ai scan")
            guard let a = i.ai, let at = a.measuredAt else {
                gap(.aiNotScanned, rescan)
                return
            }
            guard current(at, l.aiSeconds) else {
                gap(.aiStale, at: at, rescan)
                return
            }
            if a.families.contains(where: { $0.bytes == nil }) { gap(.aiPartial, at: at, rescan) }
            // Only completely measured families; the others are named in the gap.
            let known = a.families.filter { $0.bytes != nil }
            let total = StorageInventoryBuilder.saturatingSum(known.compactMap(\.bytes))
            let review: (AdvisorDestination) -> RecommendedAction = { .init(.reviewAIStorage, $0, .reviewOnly, [.protectedData]) }
            if total >= l.largeBytes, let top = known.max(by: { ($0.bytes ?? 0, $1.name) < ($1.bytes ?? 0, $0.name) }) {
                let protected = known.compactMap(\.protectedBytes)
                add(.aiStorageLarge, cause: .aiSize, .low, .high, at: at,
                    [.init(.aiStorageSize, .measured, .bytes(total)),
                     .bytes(.aiProtectedSize, .measured, protected.count == known.count ? StorageInventoryBuilder.saturatingSum(protected) : nil),
                     .init(.largestProvider, .measured, .text(top.name)), .init(.largestProviderBytes, .measured, .bytes(top.bytes ?? 0))],
                    ExpectedBenefit(.knowWhatUsesSpace), known.count < a.families.count ? [.protectedData, .partialScan] : [.protectedData], review(.aiOverview))
            }
            if let p = a.projects.max(by: { ($0.bytes, $1.id) < ($1.bytes, $0.id) }), p.bytes >= l.notableBytes {
                let kind: EvidenceKind = p.verified ? .measured : .estimate
                add(.aiProjectLarge, cause: .aiSize, .low, p.verified ? .high : .low, at: at,
                    [.init(.projectName, kind, .text(p.name)), .init(.projectBytes, kind, .bytes(p.bytes))], ExpectedBenefit(.knowWhatUsesSpace),
                    p.verified ? [.protectedData] : [.probableAttribution, .protectedData], review(.aiProjects), subjects: [.init(id: p.id, name: p.name)])
            }
            if a.oldScopes > 0, (a.oldBytes ?? 0) >= l.notableBytes {
                add(.aiOld, .low, .low, at: at,
                    [.init(.oldItems, .measured, .count(a.oldScopes)), .bytes(.oldItemsSize, .measured, a.oldBytes),
                     .init(.unusedSinceDays, .measured, .count(a.oldDays))],
                    ExpectedBenefit(.knowWhatUsesSpace), [.ageIsNotDisuse, .versionNotVerified],
                    RecommendedAction(.reviewAIStorage, .aiCleanup, .reviewOnly, [.notDoneByLoadvian]))
            }
            var incomparable = false
            for g in a.growth {
                guard let b = g.baselineBytes, let c = g.currentBytes, let from = g.baselineAt, let to = g.currentAt else {
                    incomparable = true
                    continue
                }
                guard current(to, l.aiSeconds), from < to, c > b, c - b >= l.notableBytes else { continue }
                add(.aiGrowth, scope: g.family.lowercased(), .low, .high, at: to,
                    [.init(.growthDelta, .measured, .bytes(c - b)), .init(.growthBaseline, .measured, .bytes(b)),
                     .init(.growthCurrent, .measured, .bytes(c)), .init(.growthSince, .measured, .date(from))],
                    ExpectedBenefit(.knowWhatUsesSpace), [.protectedData], review(.aiGrowth), subjects: [.init(id: g.family.lowercased(), name: g.family)])
            }
            if incomparable { gap(.aiGrowthNotComparable, at: at, RecommendedAction(.reviewAIStorage, .aiGrowth)) }
        }

        // MARK: Compatibility

        mutating func compatibility() {
            if !i.demo, let a = i.ai, let at = a.providersAt, current(at, l.aiSeconds) {
                let open = a.providers.filter { $0.status == .untestedVersion || $0.status == .unsupported || $0.status == .inaccessible }
                    .sorted { $0.id < $1.id }
                if !open.isEmpty {
                    add(.aiVersionUnverified, .low, .high, at: at, [.init(.unverifiedTools, .measured, .count(open.count))],
                        ExpectedBenefit(.knowWhatIsVerified), [.versionNotVerified], RecommendedAction(.reviewCompatibility, .aiCompatibility),
                        subjects: open.map { .init(id: $0.id, name: $0.name + ($0.version.map { " " + $0 } ?? "")) })
                }
            }
            // Only for someone who works with simulator optimization: an installed SimSlim says so (D-299).
            guard let o = i.optimizer, o.availability != .notInstalled else { return }
            if let d = devices {
                let other = d.devices.filter { $0.state == .booted && !$0.optimizationVerified }
                if !other.isEmpty {
                    add(.runtimeUnverified, .low, .high, at: d.observedAt, [.init(.bootedSimulators, .measured, .count(other.count))],
                        ExpectedBenefit(.knowWhatIsVerified), [.versionNotVerified],
                        RecommendedAction(.reviewCompatibility, .simulators, .reviewOnly, [.notDoneByLoadvian], command: "loadvian optimize status <UDID>"),
                        subjects: other.map { .init(id: $0.udid, name: $0.name + " · " + $0.runtimeName) })
                }
            }
        }
    }
}
