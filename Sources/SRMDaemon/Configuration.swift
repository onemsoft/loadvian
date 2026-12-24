import Foundation
import IPCKit
import LeaseKit
import PolicyKit
import StateStore

/// A test-namespace pool fixture: synthetic devices only. Real devices are never enrolled
/// (`synthetic-` id prefix required; UUID-shaped ids are refused).
public struct PoolFixture: Codable, Sendable, Hashable {
    public struct Device: Codable, Sendable, Hashable {
        public var id: String
        public var name: String
        public var pool: String
        public var deviceType: String?
        public var runtime: String?
        /// What the fixture workload probe reports during reconciliation (default `unknown`).
        public var workload: WorkloadObservation?

        public init(id: String, name: String, pool: String, deviceType: String? = nil, runtime: String? = nil,
                    workload: WorkloadObservation? = nil) {
            self.id = id
            self.name = name
            self.pool = pool
            self.deviceType = deviceType
            self.runtime = runtime
            self.workload = workload
        }
    }

    public var schemaVersion: Int
    public var devices: [Device]

    public init(schemaVersion: Int = 1, devices: [Device]) {
        self.schemaVersion = schemaVersion
        self.devices = devices
    }

    public static let maxBytes = 256 * 1024
    public static let maxDevices = 256
    public static let syntheticPrefix = "synthetic-"

    public static func load(path: String) throws -> PoolFixture {
        let url = URL(fileURLWithPath: path)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw LeaseFailure(.invalidParams, ["fixture": "too_large"]) }
        let fixture = try JSONDecoder().decode(PoolFixture.self, from: data)
        try fixture.validate()
        return fixture
    }

    public func validate() throws {
        guard schemaVersion == 1 else { throw LeaseFailure(.unsupportedSchema, ["fixture_schema": String(schemaVersion)]) }
        guard devices.count <= Self.maxDevices else { throw LeaseFailure(.invalidParams, ["fixture": "too_many_devices"]) }
        var seen: Set<String> = []
        for d in devices {
            guard d.id.hasPrefix(Self.syntheticPrefix), UUID(uuidString: d.id) == nil,
                  LeaseIdentifiers.isSafeToken(d.id), LeaseIdentifiers.isSafeToken(d.pool),
                  LeaseIdentifiers.isSafeDisplayName(d.name), seen.insert(d.id).inserted else {
                throw LeaseFailure(.invalidIdentifier, ["fixture_device": String(d.id.prefix(64))])
            }
        }
    }

    public var specs: [FixtureDeviceSpec] {
        devices.map { FixtureDeviceSpec(id: $0.id, name: $0.name, pool: $0.pool, deviceType: $0.deviceType, runtime: $0.runtime) }
    }
}

public struct DaemonConfiguration: Sendable {
    public var stateDirectory: String
    public var runtimeDirectory: String
    public var namespaceKind: AuthorityNamespaceKind
    public var fixture: PoolFixture?
    public var ipcLimits: IPCLimits
    public var leaseLimits: LeaseLimits
    public var timing: LeaseTiming
    public var tickIntervalMilliseconds: Int
    public var shutdownGraceMilliseconds: Int
    public var storeFaults: StoreFaults?
    /// Production default locations, used to keep a test namespace physically apart (F-05).
    public var productionPaths: NamespaceIsolation.ProductionPaths
    public var maxSessionsPerPeer: Int
    /// Phase 05 admission policy and coordinator bounds (hypotheses, `docs/build-coordinator.md`).
    public var policy: PolicyConfiguration
    public var coordinatorLimits: CoordinatorLimits
    /// M5-C (C-2): read-only check for a running pre-rename `srmd`; returns evidence or nil. While it
    /// reports one, default-namespace activation and every mutation needing an activated scope are
    /// refused (`legacy_authority_running`). Nil disables the check (tests, test namespaces).
    public var legacyAuthorityCheck: (@Sendable () -> String?)?
    /// M14 (D-278): whether the default namespace grants holds that optimize a simulator. Test namespaces always do.
    public var optimizeInDefaultNamespace = OptimizationReleaseGate.defaultNamespaceExecution
    /// Whether the default namespace grants holds that delete build output (D-290).
    public var cleanupInDefaultNamespace = CleanupReleaseGate.defaultNamespaceExecution
    /// Package tools by name; like the gate itself, changed only by tests with a service of their own.
    public var packageCachesInDefaultNamespace = CleanupReleaseGate.packageCaches

    public init(stateDirectory: String, runtimeDirectory: String, namespaceKind: AuthorityNamespaceKind,
                fixture: PoolFixture? = nil, ipcLimits: IPCLimits = .standard, leaseLimits: LeaseLimits = .standard,
                timing: LeaseTiming = .standard, tickIntervalMilliseconds: Int = 250, shutdownGraceMilliseconds: Int = 2_000,
                storeFaults: StoreFaults? = nil,
                productionPaths: NamespaceIsolation.ProductionPaths = .system, maxSessionsPerPeer: Int = 32,
                policy: PolicyConfiguration = .standard, coordinatorLimits: CoordinatorLimits = .standard) {
        self.policy = policy
        self.coordinatorLimits = coordinatorLimits
        self.stateDirectory = stateDirectory
        self.runtimeDirectory = runtimeDirectory
        self.namespaceKind = namespaceKind
        self.fixture = fixture
        self.ipcLimits = ipcLimits
        self.leaseLimits = leaseLimits
        self.timing = timing
        self.tickIntervalMilliseconds = tickIntervalMilliseconds
        self.shutdownGraceMilliseconds = shutdownGraceMilliseconds
        self.storeFaults = storeFaults
        self.productionPaths = productionPaths
        self.maxSessionsPerPeer = maxSessionsPerPeer
    }

    public var socketPath: String { runtimeDirectory + "/" + SRMPaths.socketFileName }
    public var lockPath: String { stateDirectory + "/" + SRMPaths.lockFileName }
    public var databasePath: String { stateDirectory + "/" + SRMPaths.databaseFileName }
}

/// Workload observation used by reconciliation. `unknown` never counts as idle.
public protocol WorkloadProbe: Sendable {
    func observe(deviceId: String) -> WorkloadObservation
}

/// Production probe in Phase 04: simulator workload attribution is unverified (S-01), so every
/// observation is `unknown` and reconciled devices go to quarantine. No real device is managed anyway.
public struct UnverifiedWorkloadProbe: WorkloadProbe {
    public init() {}
    public func observe(deviceId: String) -> WorkloadObservation { .unknown }
}

/// Fixture probe for the test namespace; values can be changed while the daemon runs (tests).
public final class FixtureWorkloadProbe: WorkloadProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: WorkloadObservation]

    public init(_ values: [String: WorkloadObservation] = [:]) { self.values = values }

    public convenience init(fixture: PoolFixture) {
        var v: [String: WorkloadObservation] = [:]
        for d in fixture.devices { v[d.id] = d.workload ?? .unknown }
        self.init(v)
    }

    public func set(_ deviceId: String, _ value: WorkloadObservation) { lock.withLock { values[deviceId] = value } }

    public func observe(deviceId: String) -> WorkloadObservation { lock.withLock { values[deviceId] ?? .unknown } }
}
