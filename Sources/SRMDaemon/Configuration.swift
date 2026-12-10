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

/// Physical separation of test and production authority state (F-05). A test namespace must use
/// explicit state and runtime directories that are neither a production default location, nor
/// inside one, nor containing one, after canonicalisation (symlinks, `.`/`..`, trailing slashes) and,
/// on case-insensitive volumes, case folding (C-002).
/// The namespace label stored in SQLite and the client handshake check remain as further layers.
public enum NamespaceIsolation {
    public struct ProductionPaths: Sendable, Hashable {
        public var stateDirectory: String
        public var runtimeDirectory: String
        /// Further production territory: the pre-rename state, product and runtime folders (D-115).
        public var additionalDirectories: [String]

        public init(stateDirectory: String, runtimeDirectory: String, additionalDirectories: [String] = []) {
            self.stateDirectory = stateDirectory
            self.runtimeDirectory = runtimeDirectory
            self.additionalDirectories = additionalDirectories
        }

        public static var system: ProductionPaths {
            let legacyState = LegacyPaths.stateDirectory()
            return ProductionPaths(stateDirectory: SRMPaths.defaultStateDirectory(),
                                   runtimeDirectory: SRMPaths.defaultRuntimeDirectory(),
                                   additionalDirectories: [legacyState, (legacyState as NSString).deletingLastPathComponent,
                                                           LegacyPaths.runtimeDirectory()])
        }
    }

    public enum Rejection: Error, Sendable, Hashable, CustomStringConvertible {
        case relativePath(String)
        case overlapsProduction(which: String)
        case stateRuntimeOverlap
        case unresolvablePath(String)

        public var description: String {
            switch self {
            case .relativePath: "test namespace directories must be absolute paths"
            case .overlapsProduction(let w): "test namespace \(w) directory overlaps a production location"
            case .stateRuntimeOverlap: "test namespace state and runtime directories must not contain each other"
            case .unresolvablePath: "test namespace path contains a component that cannot be resolved (dangling symlink?)"
            }
        }
    }

    /// Canonical form: the deepest existing ancestor is resolved with `realpath` (symlinks such as
    /// /tmp → /private/tmp), the remaining components are appended; `.`/`..` are normalised.
    /// Returns nil if a component exists but cannot be resolved (for example a dangling symlink,
    /// which could later be pointed at a production location).
    public static func canonical(_ path: String) -> String? {
        let standardized = (path as NSString).standardizingPath
        var head = standardized
        var tail: [String] = []
        while !head.isEmpty, head != "/" {
            if let resolved = realpath(head, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return tail.isEmpty ? base : base + "/" + tail.reversed().joined(separator: "/")
            }
            var st = stat()
            if lstat(head, &st) == 0 { return nil } // exists but does not resolve
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    /// Whether the volume holding `path` (its deepest existing ancestor) compares names case-sensitively.
    /// Anything that cannot be determined counts as case-insensitive (fail closed: more overlaps).
    static func isCaseSensitive(_ path: String) -> Bool {
        var head = (path as NSString).standardizingPath
        while true {
            var st = stat()
            if lstat(head, &st) == 0 { return pathconf(head, _PC_CASE_SENSITIVE) == 1 }
            guard !head.isEmpty, head != "/" else { return false }
            head = (head as NSString).deletingLastPathComponent
        }
    }

    /// Comparison key for a canonical path (C-002). APFS and HFS+ treat Unicode-equivalent names as the
    /// same name, and on a case-insensitive volume also differently capitalised names, including
    /// components that do not exist yet (they are created on the volume of their existing ancestor).
    static func comparisonKey(_ path: String, foldCase: Bool) -> String {
        let normalized = path.decomposedStringWithCanonicalMapping
        return foldCase ? normalized.folding(options: [.caseInsensitive], locale: nil) : normalized
    }

    /// Containment in either direction (or equality). Case is folded unless both paths live on
    /// case-sensitive volumes.
    static func overlaps(_ a: String, _ b: String) -> Bool {
        let fold = !(isCaseSensitive(a) && isCaseSensitive(b))
        let x = comparisonKey(a, foldCase: fold)
        let y = comparisonKey(b, foldCase: fold)
        return x == y || x.hasPrefix(y.hasSuffix("/") ? y : y + "/") || y.hasPrefix(x.hasSuffix("/") ? x : x + "/")
    }

    /// `runtimeDirectory` nil checks the state directory only (`loadviand recover`).
    public static func validateTest(stateDirectory: String, runtimeDirectory: String?,
                                    production: ProductionPaths) throws(Rejection) {
        for p in [stateDirectory] + [runtimeDirectory].compactMap({ $0 }) where !p.hasPrefix("/") {
            throw .relativePath(p)
        }
        func resolve(_ p: String) throws(Rejection) -> String {
            guard let c = canonical(p) else { throw .unresolvablePath(p) }
            return c
        }
        let state = try resolve(stateDirectory)
        var runtime: String?
        if let r = runtimeDirectory { runtime = try resolve(r) }
        // Production locations that cannot be resolved are compared in their standardised form.
        let prod = ([production.stateDirectory, production.runtimeDirectory,
                    // The whole product folder under Application Support is production territory.
                    (production.stateDirectory as NSString).deletingLastPathComponent] + production.additionalDirectories).map {
            canonical($0) ?? ($0 as NSString).standardizingPath
        }
        for p in prod {
            if overlaps(state, p) { throw .overlapsProduction(which: "state") }
            if let runtime, overlaps(runtime, p) { throw .overlapsProduction(which: "runtime") }
        }
        if let runtime, overlaps(state, runtime) { throw .stateRuntimeOverlap }
    }
}
