import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// Local notification categories (M4-C). Raw values are stable, language-independent identifiers
/// (preference keys, notification identifiers, thread identifiers).
public enum NotificationCategory: String, Sendable, Hashable, CaseIterable, Codable {
    case criticalPressure = "critical_pressure"
    case prolongedWait = "prolonged_wait"
    case workloadAdmitted = "workload_admitted"
    case buildCompleted = "build_completed"
    case buildFailed = "build_failed"
    case simulatorQuarantined = "simulator_quarantined"
    case approvalPending = "approval_pending"
    case daemonLost = "daemon_lost"
}

/// App screen a notification opens. Raw values are the app's destination identifiers.
public enum NotificationDestination: String, Sendable, Hashable, Codable {
    case overview, resources, simulators, production, workloads, queue
}

/// Typed, language-independent notification argument; the presentation layer localizes it.
/// Deliberately limited: no project paths, labels, process details or credentials (privacy).
public enum NotificationArgument: Sendable, Hashable {
    case count(Int)
    case minutes(Int)
    case category(WorkloadCategory)
    case operation(ApprovalOperation)
    /// Simulator display name (e.g. "iPhone 17 Pro"); never a path.
    case deviceName(String)
    /// First 8 characters of an opaque daemon identifier.
    case shortId(String)
}

public struct NotificationEvent: Sendable, Hashable {
    public var category: NotificationCategory
    /// Deduplication subject (workload id, device id, approval id, `host`, `daemon` or `batch`).
    public var subject: String
    public var args: [NotificationArgument]
    public var destination: NotificationDestination
    /// A coalesced summary of several events of one category in one observation.
    public var isBatch: Bool

    public init(_ category: NotificationCategory, subject: String, args: [NotificationArgument] = [],
                destination: NotificationDestination, isBatch: Bool = false) {
        self.category = category
        self.subject = subject
        self.args = args
        self.destination = destination
        self.isBatch = isBatch
    }

    /// Stable request identifier: the system replaces, never stacks, a repeated delivery.
    public var identifier: String { "loadvian.\(category.rawValue).\(subject)" }
}

/// User notification preferences (persisted with the app preferences).
public struct NotificationSettings: Sendable, Hashable, Codable {
    /// Master switch. Off by default: permission is requested only when the user turns it on.
    public var enabled: Bool
    public var categories: Set<NotificationCategory>
    /// Minimum time before the same category and subject may notify again.
    public var cooldownSeconds: Double
    /// A queued workload notifies once after waiting this long.
    public var prolongedWaitSeconds: Double
    /// A connection loss notifies only after it lasted this long (ignores brief restarts).
    public var daemonLossGraceSeconds: Double

    public static let cooldownChoices: [Double] = [300, 900, 1800, 3600]
    public static let waitChoices: [Double] = [120, 300, 600, 1200]

    public init(enabled: Bool = false, categories: Set<NotificationCategory> = Set(NotificationCategory.allCases),
                cooldownSeconds: Double = 900, prolongedWaitSeconds: Double = 300, daemonLossGraceSeconds: Double = 20) {
        self.enabled = enabled
        self.categories = categories
        self.cooldownSeconds = cooldownSeconds
        self.prolongedWaitSeconds = prolongedWaitSeconds
        self.daemonLossGraceSeconds = daemonLossGraceSeconds
    }

    /// Clamps persisted values into supported bounds.
    public var sanitized: NotificationSettings {
        var s = self
        s.cooldownSeconds = min(86_400, max(60, cooldownSeconds))
        s.prolongedWaitSeconds = min(7_200, max(60, prolongedWaitSeconds))
        s.daemonLossGraceSeconds = min(300, max(5, daemonLossGraceSeconds))
        return s
    }
}

/// Coordination facts the engine compares between observations (from one successful daemon poll).
public struct CoordinationObservation: Sendable, Hashable {
    public struct Workload: Sendable, Hashable {
        public var id: String
        public var category: WorkloadCategory
        public var state: WorkloadState
        public var createdAt: Date

        public init(id: String, category: WorkloadCategory, state: WorkloadState, createdAt: Date) {
            self.id = id
            self.category = category
            self.state = state
            self.createdAt = createdAt
        }
    }

    public var workloads: [String: Workload]
    /// Quarantined managed devices: id → display name.
    public var quarantined: [String: String]
    /// Pending approvals: id → operation.
    public var pendingApprovals: [String: ApprovalOperation]

    public init(workloads: [Workload] = [], quarantined: [String: String] = [:],
                pendingApprovals: [String: ApprovalOperation] = [:]) {
        self.workloads = Dictionary(workloads.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.quarantined = quarantined
        self.pendingApprovals = pendingApprovals
    }

    public static func from(workloads: [WorkloadRecord], devices: [PoolDeviceView],
                            approvals: [ApprovalRecord]) -> CoordinationObservation {
        CoordinationObservation(
            workloads: workloads.map { Workload(id: $0.id, category: $0.category, state: $0.state, createdAt: $0.createdAt) },
            quarantined: Dictionary(devices.filter { $0.effectiveAvailability == .quarantined }
                .map { ($0.device.id, $0.device.name) }, uniquingKeysWith: { a, _ in a }),
            pendingApprovals: Dictionary(approvals.filter { $0.state == .pending }.map { ($0.id, $0.operation) },
                                         uniquingKeysWith: { a, _ in a }))
    }
}

/// One observation of everything the engine watches. `nil` means "not known now" (stale,
/// unavailable or connecting): an unknown value is never treated as a change or a recovery.
public struct NotificationObservation: Sendable {
    public var now: Date
    /// Memory pressure from a fresh host reading only.
    public var pressure: MemoryPressureState?
    public var daemonReachable: Bool?
    /// Present only after a successful daemon poll.
    public var coordination: CoordinationObservation?

    public init(now: Date, pressure: MemoryPressureState? = nil, daemonReachable: Bool? = nil,
                coordination: CoordinationObservation? = nil) {
        self.now = now
        self.pressure = pressure
        self.daemonReachable = daemonReachable
        self.coordination = coordination
    }
}

/// Pure, deterministic notification state machine (M4-C). It reports transitions, never levels:
/// an unchanged condition produces nothing, the first coordination observation is a baseline,
/// each category + subject has a cooldown, and more than `batchLimit` events of one category in a
/// single observation collapse into one summary. It knows nothing about delivery or language.
public struct NotificationEngine: Sendable {
    public static let batchLimit = 3

    private var previous: CoordinationObservation?
    private var lastPressure: MemoryPressureState?
    private var wasConnected = false
    private var disconnectedSince: Date?
    private var lossNotified = false
    private var waitNotified: Set<String> = []
    private var lastFired: [String: Date] = [:]

    public init() {}

    /// Forgets coordination history (target switch, user-initiated daemon stop). The next
    /// coordination observation becomes a new baseline and a planned disconnect is not a "loss".
    public mutating func resetCoordination() {
        previous = nil
        wasConnected = false
        disconnectedSince = nil
        lossNotified = false
        waitNotified = []
    }

    public mutating func observe(_ o: NotificationObservation, settings rawSettings: NotificationSettings)
        -> [NotificationEvent] {
        let settings = rawSettings.sanitized
        var candidates: [NotificationEvent] = []
        candidates += pressureEvents(o)
        candidates += connectionEvents(o, settings)
        if let c = o.coordination {
            candidates += coordinationEvents(c, now: o.now, settings)
            previous = c
        }
        lastFired = lastFired.filter { o.now.timeIntervalSince($0.value) < settings.cooldownSeconds }
        guard settings.enabled else { return [] }

        // Cooldown per category + subject, then per-category coalescing.
        var out: [NotificationEvent] = []
        for category in NotificationCategory.allCases where settings.categories.contains(category) {
            let fresh = candidates.filter { $0.category == category && !coolingDown($0, now: o.now) }
            guard !fresh.isEmpty else { continue }
            if fresh.count > Self.batchLimit {
                let batch = NotificationEvent(category, subject: "batch", args: [.count(fresh.count)],
                                              destination: fresh[0].destination, isBatch: true)
                for e in fresh { lastFired[key(e)] = o.now }
                out.append(batch)
            } else {
                for e in fresh {
                    lastFired[key(e)] = o.now
                    out.append(e)
                }
            }
        }
        return out
    }

    private func key(_ e: NotificationEvent) -> String { e.category.rawValue + "|" + e.subject }

    private func coolingDown(_ e: NotificationEvent, now: Date) -> Bool { lastFired[key(e)] != nil }

    // MARK: Transitions

    private mutating func pressureEvents(_ o: NotificationObservation) -> [NotificationEvent] {
        guard let p = o.pressure else { return [] }
        if case .unknown = p { return [] } // unknown is neither a change nor a recovery
        defer { lastPressure = p }
        if p == .critical, lastPressure != .critical {
            return [NotificationEvent(.criticalPressure, subject: "host", destination: .resources)]
        }
        return []
    }

    private mutating func connectionEvents(_ o: NotificationObservation, _ s: NotificationSettings)
        -> [NotificationEvent] {
        switch o.daemonReachable {
        case true?:
            wasConnected = true
            disconnectedSince = nil
            lossNotified = false
        case false?:
            guard wasConnected else { return [] }
            let since = disconnectedSince ?? o.now
            disconnectedSince = since
            if !lossNotified, o.now.timeIntervalSince(since) >= s.daemonLossGraceSeconds {
                lossNotified = true
                return [NotificationEvent(.daemonLost, subject: "daemon", destination: .overview)]
            }
        case nil:
            break
        }
        return []
    }

    private mutating func coordinationEvents(_ c: CoordinationObservation, now: Date, _ s: NotificationSettings)
        -> [NotificationEvent] {
        var out: [NotificationEvent] = []
        // Prolonged waiting is a one-shot per workload (also at launch: it is already overdue).
        waitNotified.formIntersection(c.workloads.keys)
        for w in c.workloads.values.sorted(by: { $0.createdAt < $1.createdAt }) where w.state == .queued {
            let waited = now.timeIntervalSince(w.createdAt)
            if waited >= s.prolongedWaitSeconds, !waitNotified.contains(w.id) {
                waitNotified.insert(w.id)
                out.append(NotificationEvent(.prolongedWait, subject: w.id,
                                             args: [.category(w.category), .minutes(Int(waited / 60)), .shortId(short(w.id))],
                                             destination: .queue))
            }
        }
        guard let prev = previous else { return out } // first observation: baseline only
        for w in c.workloads.values.sorted(by: { $0.createdAt < $1.createdAt }) {
            let before = prev.workloads[w.id]
            let wasTerminal = before?.state.isTerminal ?? false
            if before?.state == .queued, w.state == .admitted || w.state == .running {
                out.append(NotificationEvent(.workloadAdmitted, subject: w.id,
                                             args: [.category(w.category), .shortId(short(w.id))], destination: .workloads))
            }
            guard w.category.isHeavy, !wasTerminal else { continue }
            switch w.state {
            case .completed:
                out.append(NotificationEvent(.buildCompleted, subject: w.id,
                                             args: [.category(w.category), .shortId(short(w.id))], destination: .workloads))
            case .failed, .expired:
                out.append(NotificationEvent(.buildFailed, subject: w.id,
                                             args: [.category(w.category), .shortId(short(w.id))], destination: .workloads))
            default:
                break
            }
        }
        for (id, name) in c.quarantined.sorted(by: { $0.key < $1.key }) where prev.quarantined[id] == nil {
            out.append(NotificationEvent(.simulatorQuarantined, subject: id, args: [.deviceName(name)],
                                         destination: .simulators))
        }
        for (id, op) in c.pendingApprovals.sorted(by: { $0.key < $1.key }) where prev.pendingApprovals[id] == nil {
            out.append(NotificationEvent(.approvalPending, subject: id, args: [.operation(op)], destination: .production))
        }
        return out
    }

    private func short(_ id: String) -> String { String(id.prefix(8)) }
}
