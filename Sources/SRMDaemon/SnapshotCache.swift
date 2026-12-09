import Foundation
import IPCKit
import LeaseKit
import SRMCore

/// Read-only observation sources. Every closure is optional; nil reports the snapshot as disabled.
/// None of them may mutate anything; they run on background tasks, never under the authority lock.
public struct SnapshotSources: Sendable {
    public var resources: (@Sendable () async -> JSONValue?)?
    public var storageVolume: (@Sendable () async -> JSONValue?)?
    public var observedDevices: (@Sendable () async -> Result<[ObservedDevice], LeaseFailure>)?

    public init(resources: (@Sendable () async -> JSONValue?)? = nil,
                storageVolume: (@Sendable () async -> JSONValue?)? = nil,
                observedDevices: (@Sendable () async -> Result<[ObservedDevice], LeaseFailure>)? = nil) {
        self.resources = resources
        self.storageVolume = storageVolume
        self.observedDevices = observedDevices
    }

    public static let none = SnapshotSources()
}

/// Bounded in-memory cache with exactly three entries. Reads never wait for a refresh: they return
/// the last value with its age and status, and start at most one background refresh per entry.
/// Leasing never depends on a snapshot (no admission decisions in Phase 04).
public final class SnapshotCache: @unchecked Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case resources
        case storageVolume = "storage_volume"
        case observedDevices = "observed_devices"
    }

    struct Entry {
        var resources: JSONValue?
        var devices: [ObservedDevice]?
        var observedAt: Date?
        var observedMonotonic: UInt64?
        var refreshing = false
        var lastFailure: LeaseReasonCode?
        var refreshStartedMonotonic: UInt64?
    }

    public struct Policy: Sendable {
        /// Start a background refresh when the value is older than this.
        public var refreshAfterMilliseconds: Int64
        /// Report `stale` when older than this.
        public var staleAfterMilliseconds: Int64
        /// A refresh that runs longer is considered hung; a new one may start (the old result is dropped).
        public var refreshTimeoutMilliseconds: Int64
        /// Upper bound on cached observed devices (memory bound).
        public var maxObservedDevices: Int

        public init(refreshAfterMilliseconds: Int64 = 5_000, staleAfterMilliseconds: Int64 = 30_000,
                    refreshTimeoutMilliseconds: Int64 = 20_000, maxObservedDevices: Int = 500) {
            self.refreshAfterMilliseconds = refreshAfterMilliseconds
            self.staleAfterMilliseconds = staleAfterMilliseconds
            self.refreshTimeoutMilliseconds = refreshTimeoutMilliseconds
            self.maxObservedDevices = maxObservedDevices
        }
    }

    private let lock = NSLock()
    private var entries: [Kind: Entry] = [:]
    private var generation: [Kind: UInt64] = [:]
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
        }
    }

    /// Returns the view and, if needed, schedules a refresh (never awaited by the caller).
    func view(_ kind: Kind) -> (status: SnapshotStatus, observedAt: Date?, age: Double?, refreshing: Bool,
                                 resources: JSONValue?, devices: [ObservedDevice]?, reason: LeaseReasonCode?) {
        guard isEnabled(kind) else { return (.disabled, nil, nil, false, nil, nil, nil) }
        let now = clock.now().monotonicNanoseconds
        var startRefresh = false
        var myGeneration: UInt64 = 0
        let entry: Entry = lock.withLock {
            var e = entries[kind] ?? Entry()
            let ageMs = e.observedMonotonic.map { now >= $0 ? Int64((now - $0) / 1_000_000) : 0 }
            let hung = e.refreshing && (e.refreshStartedMonotonic.map { now >= $0 && Int64((now - $0) / 1_000_000)
                > policy.refreshTimeoutMilliseconds } ?? false)
            if (!e.refreshing || hung), ageMs.map({ $0 >= policy.refreshAfterMilliseconds }) ?? true {
                e.refreshing = true
                e.refreshStartedMonotonic = now
                generation[kind, default: 0] &+= 1
                myGeneration = generation[kind] ?? 0
                startRefresh = true
                entries[kind] = e
            }
            return e
        }
        if startRefresh { refresh(kind, generation: myGeneration) }
        let age = entry.observedMonotonic.map { now >= $0 ? Double(now - $0) / 1e9 : 0 }
        let status: SnapshotStatus
        if entry.observedAt == nil {
            status = .unavailable
        } else if let age, age * 1_000 > Double(policy.staleAfterMilliseconds) {
            status = .stale
        } else {
            status = .fresh
        }
        let reason: LeaseReasonCode? = status == .unavailable ? (entry.lastFailure ?? .snapshotUnavailable)
            : (status == .stale ? .snapshotStale : nil)
        return (status, entry.observedAt, age, entry.refreshing, entry.resources, entry.devices, reason)
    }

    private func refresh(_ kind: Kind, generation: UInt64) {
        let sources = self.sources
        let clock = self.clock
        let maxDevices = policy.maxObservedDevices
        Task.detached(priority: .utility) { [weak self] in
            var value: JSONValue?
            var devices: [ObservedDevice]?
            var failure: LeaseReasonCode?
            switch kind {
            case .resources:
                value = await sources.resources?()
                if value == nil { failure = .snapshotUnavailable }
            case .storageVolume:
                value = await sources.storageVolume?()
                if value == nil { failure = .snapshotUnavailable }
            case .observedDevices:
                switch await sources.observedDevices?() {
                case .success(let list)?: devices = Array(list.prefix(maxDevices))
                case .failure(let f)?: failure = f.code
                case nil: failure = .snapshotUnavailable
                }
            }
            let t = clock.now()
            self?.complete(kind, generation: generation, value: value, devices: devices, failure: failure, at: t)
        }
    }

    private func complete(_ kind: Kind, generation: UInt64, value: JSONValue?, devices: [ObservedDevice]?,
                          failure: LeaseReasonCode?, at t: MeasurementTimestamp) {
        lock.withLock {
            guard self.generation[kind] == generation, var e = entries[kind] else { return }
            e.refreshing = false
            e.refreshStartedMonotonic = nil
            if let failure {
                e.lastFailure = failure
            } else {
                e.resources = value
                e.devices = devices
                e.observedAt = t.wallClock
                e.observedMonotonic = t.monotonicNanoseconds
                e.lastFailure = nil
            }
            entries[kind] = e
        }
    }

    public func snapshotView(_ kind: Kind) -> SnapshotView {
        let v = view(kind)
        return SnapshotView(status: v.status, observedAt: v.observedAt, ageSeconds: v.age, refreshInFlight: v.refreshing,
                            value: v.resources, reason: v.reason)
    }

    public func observedDevicesView() -> ObservedDevicesView {
        let v = view(.observedDevices)
        return ObservedDevicesView(status: v.status, observedAt: v.observedAt, ageSeconds: v.age, devices: v.devices ?? [],
                                   reason: v.reason)
    }
}
