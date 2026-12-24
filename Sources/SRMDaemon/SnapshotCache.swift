import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import SRMCore

/// Read-only observation sources. Every closure is optional; nil reports the snapshot as disabled.
/// None of them may mutate anything; they run on background tasks, never under the authority lock.
public struct SnapshotSources: Sendable {
    public var resources: (@Sendable () async -> JSONValue?)?
    public var storageVolume: (@Sendable () async -> JSONValue?)?
    public var observedDevices: (@Sendable () async -> Result<[ObservedDevice], LeaseFailure>)?
    /// Phase 05: typed admission signals (`PolicyKit.HostSignals`). nil disables admission
    /// observation: every new workload then waits (`observation_unavailable`).
    public var hostSignals: (@Sendable () async -> HostSignals?)?

    public init(resources: (@Sendable () async -> JSONValue?)? = nil,
                storageVolume: (@Sendable () async -> JSONValue?)? = nil,
                observedDevices: (@Sendable () async -> Result<[ObservedDevice], LeaseFailure>)? = nil,
                hostSignals: (@Sendable () async -> HostSignals?)? = nil) {
        self.resources = resources
        self.storageVolume = storageVolume
        self.observedDevices = observedDevices
        self.hostSignals = hostSignals
    }

    public static let none = SnapshotSources()
}

/// Bounded in-memory cache with exactly four entries. Reads never wait for a refresh: they return
/// the last value with its age and status, and start at most one background refresh per entry
/// (never an overlapping replacement), with failure backoff and explicit shutdown (F-13).
/// Leasing never depends on a snapshot. Phase 05 admission reads `hostSignals` without waiting.
public final class SnapshotCache: @unchecked Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case resources
        case storageVolume = "storage_volume"
        case observedDevices = "observed_devices"
        case hostSignals = "host_signals"
    }

    struct Entry {
        var resources: JSONValue?
        var devices: [ObservedDevice]?
        /// The admission signals as they were read: every tick asks for them, and decoding them each time was most of its cost.
        var signals: HostSignals?
        var observedAt: Date?
        var observedMonotonic: UInt64?
        var refreshing = false
        var lastFailure: LeaseReasonCode?
        var refreshStartedMonotonic: UInt64?
        var consecutiveFailures = 0
        var nextAttemptMonotonic: UInt64 = 0
        var task: Task<Void, Never>?
    }

    public struct Policy: Sendable {
        /// Start a background refresh when the value is older than this.
        public var refreshAfterMilliseconds: Int64
        /// Report `stale` when older than this.
        public var staleAfterMilliseconds: Int64
        /// A refresh running longer than this is reported as hung (`unavailable`). It is never
        /// replaced by an overlapping refresh: the source stays at one task until it finishes (F-13).
        public var refreshTimeoutMilliseconds: Int64
        /// Upper bound on cached observed devices (memory bound).
        public var maxObservedDevices: Int
        /// Failure backoff: refreshAfter × 2^failures, capped here.
        public var maxBackoffMilliseconds: Int64

        public init(refreshAfterMilliseconds: Int64 = 5_000, staleAfterMilliseconds: Int64 = 30_000,
                    refreshTimeoutMilliseconds: Int64 = 20_000, maxObservedDevices: Int = 500,
                    maxBackoffMilliseconds: Int64 = 300_000) {
            self.refreshAfterMilliseconds = refreshAfterMilliseconds
            self.staleAfterMilliseconds = staleAfterMilliseconds
            self.refreshTimeoutMilliseconds = refreshTimeoutMilliseconds
            self.maxObservedDevices = maxObservedDevices
            self.maxBackoffMilliseconds = maxBackoffMilliseconds
        }
    }

    private let lock = NSLock()
    private var entries: [Kind: Entry] = [:]
    private var generation: [Kind: UInt64] = [:]
    private var isShutDown = false
    private let sources: SnapshotSources
    private let clock: any SRMClock
    public let policy: Policy

    public init(sources: SnapshotSources, clock: any SRMClock, policy: Policy = Policy()) {
        self.sources = sources
        self.clock = clock
        self.policy = policy
        for k in Kind.allCases { entries[k] = Entry() }
    }

    private func isEnabled(_ kind: Kind) -> Bool {
        switch kind {
        case .resources: sources.resources != nil
        case .storageVolume: sources.storageVolume != nil
        case .observedDevices: sources.observedDevices != nil
        case .hostSignals: sources.hostSignals != nil
        }
    }

    /// Requests cancellation of running refreshes and prevents new ones. Cancellation is a request,
    /// not proof of termination: an entry stays `refreshing` until its task actually returns.
    public func shutdown() {
        lock.withLock {
            isShutDown = true
            for k in Kind.allCases { entries[k]?.task?.cancel() }
        }
    }

    /// Number of refresh tasks currently running (tests: the per-source bound is one).
    public var refreshesInFlight: Int { lock.withLock { entries.values.filter(\.refreshing).count } }

    /// Returns the view and, if needed, schedules a refresh (never awaited by the caller). `refreshAfter` replaces the usual
    /// age in milliseconds for a reader that only shows the value.
    func view(_ kind: Kind, refreshAfter: Int64? = nil) -> (status: SnapshotStatus, observedAt: Date?, age: Double?, refreshing: Bool,
                                 resources: JSONValue?, devices: [ObservedDevice]?, reason: LeaseReasonCode?) {
        guard isEnabled(kind) else { return (.disabled, nil, nil, false, nil, nil, nil) }
        let now = clock.now().monotonicNanoseconds
        let (entry, hung): (Entry, Bool) = lock.withLock {
            var e = entries[kind] ?? Entry()
            let hung = e.refreshing && (e.refreshStartedMonotonic.map {
                now >= $0 && Int64((now - $0) / 1_000_000) > policy.refreshTimeoutMilliseconds
            } ?? false)
            let ageMs = e.observedMonotonic.map { now >= $0 ? Int64((now - $0) / 1_000_000) : 0 }
            // At most one refresh per source; a hung one is never replaced (bounded tasks).
            if !e.refreshing, !isShutDown, now >= e.nextAttemptMonotonic,
               ageMs.map({ $0 >= refreshAfter ?? policy.refreshAfterMilliseconds }) ?? true {
                e.refreshing = true
                e.refreshStartedMonotonic = now
                generation[kind, default: 0] &+= 1
                e.task = startRefresh(kind, generation: generation[kind] ?? 0)
                entries[kind] = e
            }
            return (e, hung)
        }
        let age = entry.observedMonotonic.map { now >= $0 ? Double(now - $0) / 1e9 : 0 }
        let status: SnapshotStatus
        if hung || entry.observedAt == nil {
            status = .unavailable
        } else if let age, age * 1_000 > Double(policy.staleAfterMilliseconds) {
            status = .stale
        } else {
            status = .fresh
        }
        let reason: LeaseReasonCode? = hung ? .snapshotCollectorHung
            : (status == .unavailable ? (entry.lastFailure ?? .snapshotUnavailable)
               : (status == .stale ? .snapshotStale : nil))
        return (status, entry.observedAt, age, entry.refreshing, hung ? nil : entry.resources,
                hung ? nil : entry.devices, reason)
    }

    /// Called with `lock` held.
    private func startRefresh(_ kind: Kind, generation: UInt64) -> Task<Void, Never> {
        let sources = self.sources
        let clock = self.clock
        let maxDevices = policy.maxObservedDevices
        return Task.detached(priority: .utility) { [weak self] in
            var value: JSONValue?
            var devices: [ObservedDevice]?
            var signals: HostSignals?
            var failure: LeaseReasonCode?
            switch kind {
            case .resources:
                value = await sources.resources?()
                if value == nil { failure = .snapshotUnavailable }
            case .storageVolume:
                value = await sources.storageVolume?()
                if value == nil { failure = .snapshotUnavailable }
            case .hostSignals:
                signals = await sources.hostSignals?()
                value = signals.flatMap { JSONValue.from($0) }
                if value == nil { failure = .snapshotUnavailable }
            case .observedDevices:
                switch await sources.observedDevices?() {
                case .success(let list)?: devices = Array(list.prefix(maxDevices))
                case .failure(let f)?: failure = f.code
                case nil: failure = .snapshotUnavailable
                }
            }
            let t = clock.now()
            self?.complete(kind, generation: generation, value: value, devices: devices, signals: signals, failure: failure, at: t)
        }
    }

    private func complete(_ kind: Kind, generation: UInt64, value: JSONValue?, devices: [ObservedDevice]?, signals: HostSignals?,
                          failure: LeaseReasonCode?, at t: MeasurementTimestamp) {
        lock.withLock {
            guard self.generation[kind] == generation, var e = entries[kind] else { return }
            e.refreshing = false
            e.refreshStartedMonotonic = nil
            e.task = nil
            if let failure {
                e.lastFailure = failure
                e.consecutiveFailures += 1
                let shift = Int64(min(e.consecutiveFailures, 16))
                let backoff = min(policy.refreshAfterMilliseconds &* (Int64(1) << shift), policy.maxBackoffMilliseconds)
                e.nextAttemptMonotonic = t.monotonicNanoseconds &+ UInt64(max(backoff, 0)) &* 1_000_000
            } else {
                e.resources = value
                e.devices = devices
                e.signals = signals
                e.observedAt = t.wallClock
                e.observedMonotonic = t.monotonicNanoseconds
                e.lastFailure = nil
                e.consecutiveFailures = 0
                e.nextAttemptMonotonic = 0
            }
            entries[kind] = e
        }
    }

    public func snapshotView(_ kind: Kind) -> SnapshotView {
        let v = view(kind)
        return SnapshotView(status: v.status, observedAt: v.observedAt, ageSeconds: v.age, refreshInFlight: v.refreshing,
                            value: v.resources, reason: v.reason)
    }

    /// Admission view of the host signals: never waits; a missing value is `unavailable`.
    public func policyObservation() -> PolicyObservation {
        let v = view(.hostSignals)
        let status: PolicyObservation.Status = switch v.status {
        case .fresh: .fresh
        case .stale: .stale
        case .unavailable: .unavailable
        case .disabled: .disabled
        }
        // A collector that hangs gives no value, as for every other kind.
        let signals = v.resources == nil ? nil : lock.withLock { entries[.hostSignals]?.signals }
        return PolicyObservation(status: signals == nil && status != .disabled ? .unavailable : status, signals: signals,
                                 ageMilliseconds: signals == nil ? nil : v.age.map { Int64($0 * 1_000) })
    }

    /// How old the list may get before a reader that only shows it starts `simctl` again (D-412): decisions use the usual age.
    public static let displayRefreshMilliseconds: Int64 = 15_000

    public func observedDevicesView(forDisplay: Bool = false) -> ObservedDevicesView {
        let v = view(.observedDevices, refreshAfter: forDisplay
            ? max(policy.refreshAfterMilliseconds, min(Self.displayRefreshMilliseconds, policy.staleAfterMilliseconds / 2)) : nil)
        return ObservedDevicesView(status: v.status, observedAt: v.observedAt, ageSeconds: v.age, devices: v.devices ?? [],
                                   reason: v.reason)
    }
}
