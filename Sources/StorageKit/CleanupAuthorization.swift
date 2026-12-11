import Darwin
import Foundation
import SRMCore

// M7-B (Q-016): item-specific, single-use cleanup approvals and the checks repeated immediately before
// each operation. Pure except `DerivedDataPathGuard`, which only reads file metadata (`lstat`, `realpath`).

/// Filesystem identity of a directory (`st_dev`, `st_ino`). A replaced directory has a different identity.
public struct FileIdentity: Sendable, Hashable, Codable {
    public var device: UInt64
    public var inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// The exact thing an approval is bound to.
public enum CleanupIdentity: Sendable, Hashable, Codable {
    case directory(canonicalPath: String, identity: FileIdentity)
    case simulator(udid: String, name: String, runtimeIdentifier: String)
}

/// The only surface that may create a cleanup approval: an explicit confirmation in the Loadvian app.
/// Agents (MCP), the CLI and anything else have no way to construct one in this release.
public enum CleanupApprovalSurface: String, Sendable, Hashable, Codable {
    case appConfirmation = "app_confirmation"
    case agent
    case cli
}

public struct CleanupApproval: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    /// Immutable plan identifier (inventory snapshot + rules); a new scan gives a new plan.
    public var planID: String
    public var operation: CleanupOperation
    public var target: CleanupTarget
    public var identity: CleanupIdentity
    public var risk: CleanupRisk
    public var estimatedBytes: UInt64?
    public var issuedAt: Date
    public var expiresAt: Date
    public var surface: CleanupApprovalSurface
}

public enum CleanupApprovalError: String, Error, Sendable, Hashable, Codable {
    case untrustedSurface = "untrusted_surface"
    case notEligible = "not_eligible"
    case notFound = "not_found"
    case replayed
    case expired
    case planMismatch = "plan_mismatch"
    case operationMismatch = "operation_mismatch"
    case targetMismatch = "target_mismatch"
    case identityMismatch = "identity_mismatch"
    case validityOutOfRange = "validity_out_of_range"
    case limit
}

/// In-memory, single-use cleanup approvals. Lives only in the app process; a restart revokes everything.
public final class CleanupApprovalBook: @unchecked Sendable {
    public static let defaultValidity: TimeInterval = 5 * 60
    public static let maxValidity: TimeInterval = 15 * 60
    public static let maxOutstanding = 64

    private let lock = NSLock()
    private var outstanding: [String: CleanupApproval] = [:]
    private var used: Set<String> = []

    public init() {}

    /// Grants one approval for one potentially eligible item. Only an explicit app confirmation may grant.
    public func grant(_ candidate: CleanupCandidate, planID: String, identity: CleanupIdentity,
                      surface: CleanupApprovalSurface, now: Date,
                      validity: TimeInterval = CleanupApprovalBook.defaultValidity) throws(CleanupApprovalError) -> CleanupApproval {
        guard surface == .appConfirmation else { throw .untrustedSurface }
        guard candidate.cleanupClass == .potentiallyEligible, let op = candidate.operation, candidate.blockers.isEmpty else {
            throw .notEligible
        }
        guard Self.identity(identity, matches: candidate.target) else { throw .identityMismatch }
        guard validity > 0, validity <= Self.maxValidity else { throw .validityOutOfRange }
        let approval = CleanupApproval(id: "cleanup-" + UUID().uuidString.lowercased(), planID: planID, operation: op,
                                       target: candidate.target, identity: identity, risk: candidate.risk,
                                       estimatedBytes: candidate.reclaimableUpperBytes, issuedAt: now,
                                       expiresAt: now.addingTimeInterval(validity), surface: surface)
        lock.lock()
        defer { lock.unlock() }
        outstanding = outstanding.filter { $0.value.expiresAt > now }
        guard outstanding.count < Self.maxOutstanding else { throw .limit }
        outstanding[approval.id] = approval
        return approval
    }

    /// Checks an approval without using it.
    public func validate(_ id: String, planID: String, operation: CleanupOperation, target: CleanupTarget,
                         identity: CleanupIdentity, now: Date) throws(CleanupApprovalError) -> CleanupApproval {
        lock.lock()
        defer { lock.unlock() }
        return try check(id, planID: planID, operation: operation, target: target, identity: identity, now: now)
    }

    /// Uses an approval exactly once. A second use is `replayed`, whatever else matches.
    public func consume(_ id: String, planID: String, operation: CleanupOperation, target: CleanupTarget,
                        identity: CleanupIdentity, now: Date) throws(CleanupApprovalError) -> CleanupApproval {
        lock.lock()
        defer { lock.unlock() }
        let a = try check(id, planID: planID, operation: operation, target: target, identity: identity, now: now)
        outstanding[id] = nil
        used.insert(id)
        return a
    }

    public func revokeAll() { lock.withLock { outstanding.removeAll() } }

    public var outstandingCount: Int { lock.withLock { outstanding.count } }

    private func check(_ id: String, planID: String, operation: CleanupOperation, target: CleanupTarget,
                       identity: CleanupIdentity, now: Date) throws(CleanupApprovalError) -> CleanupApproval {
        if used.contains(id) { throw .replayed }
        guard let a = outstanding[id] else { throw .notFound }
        guard a.expiresAt > now, a.issuedAt <= now else {
            outstanding[id] = nil
            throw .expired
        }
        guard a.planID == planID else { throw .planMismatch }
        guard a.operation == operation else { throw .operationMismatch }
        guard a.target == target else { throw .targetMismatch }
        guard a.identity == identity else { throw .identityMismatch }
        return a
    }

    static func identity(_ identity: CleanupIdentity, matches target: CleanupTarget) -> Bool {
        switch (identity, target) {
        case (.directory(let path, _), .derivedData(let dir)): (path as NSString).lastPathComponent == dir
        case (.simulator(let udid, _, _), .simulator(let t)): udid.uppercased() == t.uppercased()
        default: false
        }
    }
}

// MARK: - Path boundaries

public enum CleanupPathProblem: String, Error, Sendable, Hashable, Codable {
    case invalidName = "invalid_name"
    case sharedCache = "shared_cache"
    case rootUnavailable = "root_unavailable"
    case missing
    case symbolicLink = "symbolic_link"
    case notDirectory = "not_directory"
    case notCanonical = "not_canonical"
    case differentVolume = "different_volume"
    case unreadable
}

/// Resolves one DerivedData project directory to its canonical path and identity. Only a direct child of
/// the canonical DerivedData root with an Xcode project-directory name (`<Name>-<28 letters>`) qualifies;
/// symbolic links, shared caches, other volumes and anything outside the root are refused.
public enum DerivedDataPathGuard {
    public static func observe(_ directory: String, resolver: StorageRootResolver)
        -> Result<CleanupIdentity, CleanupPathProblem> {
        guard !directory.isEmpty, !directory.contains("/"), !directory.hasPrefix("."), directory != "..",
              !directory.contains("\0") else { return .failure(.invalidName) }
        if DerivedDataLayout.sharedTopLevel.contains(directory) { return .failure(.sharedCache) }
        guard DerivedDataLayout.projectDirectory(directory) != nil else { return .failure(.invalidName) }
        guard case .success(let root) = resolver.resolve(.derivedData) else { return .failure(.rootUnavailable) }
        var rootStat = stat()
        guard lstat(root, &rootStat) == 0 else { return .failure(.rootUnavailable) }
        let path = root + "/" + directory
        var st = stat()
        guard lstat(path, &st) == 0 else { return .failure(errno == ENOENT ? .missing : .unreadable) }
        if (st.st_mode & S_IFMT) == S_IFLNK { return .failure(.symbolicLink) }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return .failure(.notDirectory) }
        guard st.st_dev == rootStat.st_dev else { return .failure(.differentVolume) }
        guard let r = realpath(path, nil) else { return .failure(.unreadable) }
        defer { free(r) }
        guard String(cString: r) == path else { return .failure(.notCanonical) }
        return .success(.directory(canonicalPath: path,
                                   identity: FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))))
    }
}

// MARK: - Preflight (repeated immediately before each operation)

/// Facts observed immediately before an operation. `nil` means unknown, which always blocks.
public struct CleanupObservation: Sendable, Hashable {
    /// Freshly observed identity, or the path problem that prevented it.
    public var identity: Result<CleanupIdentity, CleanupPathProblem>?
    /// Simulator: state and availability from a fresh `simctl list -j`; nil = not listed or not observed.
    public var deviceState: String?
    public var deviceAvailability: String?
    public var leased: Bool?
    public var managed: Bool?
    public var runningWorkloads: Int?
    public var activity: ActivityObservation
    public var now: MeasurementTimestamp
    public var pressure: MemoryPressureState
    public var pinned: Bool
    /// The coordination service granted a cleanup reservation for this exact target.
    public var reservationHeld: Bool

    public init(identity: Result<CleanupIdentity, CleanupPathProblem>?, deviceState: String? = nil,
                deviceAvailability: String? = nil, leased: Bool?, managed: Bool?, runningWorkloads: Int?,
                activity: ActivityObservation, now: MeasurementTimestamp, pressure: MemoryPressureState, pinned: Bool,
                reservationHeld: Bool) {
        self.identity = identity
        self.deviceState = deviceState
        self.deviceAvailability = deviceAvailability
        self.leased = leased
        self.managed = managed
        self.runningWorkloads = runningWorkloads
        self.activity = activity
        self.now = now
        self.pressure = pressure
        self.pinned = pinned
        self.reservationHeld = reservationHeld
    }
}

public enum CleanupPreflightFailure: String, Error, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case approvalInvalid = "approval_invalid"
    case identityChanged = "identity_changed"
    case pathUnsafe = "path_unsafe"
    case targetMissing = "target_missing"
    case deviceNotShutdown = "device_not_shutdown"
    case deviceAvailable = "device_available"
    case leased
    case managed
    case coordinationUnknown = "coordination_unknown"
    case activeBuildOrTest = "active_build_or_test"
    case runningWorkload = "running_workload"
    case activityUnknown = "activity_unknown"
    case resourcePressure = "resource_pressure"
    case pinned
    case noReservation = "no_reservation"

    public static func < (a: CleanupPreflightFailure, b: CleanupPreflightFailure) -> Bool { a.rawValue < b.rawValue }
}

public enum CleanupPreflight {
    /// Every failure that applies (empty = may proceed to consume the approval). Unknown facts fail.
    public static func check(_ approval: CleanupApproval, _ o: CleanupObservation) -> [CleanupPreflightFailure] {
        var f: Set<CleanupPreflightFailure> = []
        if approval.expiresAt <= o.now.wallClock { f.insert(.approvalInvalid) }
        switch o.identity {
        case nil: f.insert(.targetMissing)
        case .failure(.missing): f.insert(.targetMissing)
        case .failure: f.insert(.pathUnsafe)
        case .success(let id): if id != approval.identity { f.insert(.identityChanged) }
        }
        if o.pinned { f.insert(.pinned) }
        if !o.reservationHeld { f.insert(.noReservation) }
        if ScanPolicy.detailedScanRefusal(o.pressure) != nil { f.insert(.resourcePressure) }
        let a = o.activity
        let fresh = a.isFresh(now: o.now)
        switch approval.operation {
        case .trashDerivedData:
            // Without process arguments a running build cannot be tied to one project: any Xcode,
            // xcodebuild or XCTest activity blocks every DerivedData operation.
            let signals = [a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning]
            if signals.contains(where: { $0 == true }) { f.insert(.activeBuildOrTest) }
            if !fresh || signals.contains(where: { $0 == nil }) { f.insert(.activityUnknown) }
            switch o.runningWorkloads {
            case nil: f.insert(.coordinationUnknown)
            case let n?: if n > 0 { f.insert(.runningWorkload) }
            }
        case .deleteUnavailableSimulator:
            guard let state = o.deviceState else {
                f.insert(.targetMissing)
                break
            }
            if state.lowercased() != "shutdown" { f.insert(.deviceNotShutdown) }
            if o.deviceAvailability?.lowercased() != "unavailable" { f.insert(.deviceAvailable) }
            switch o.leased {
            case nil: f.insert(.coordinationUnknown)
            case true?: f.insert(.leased)
            default: break
            }
            switch o.managed {
            case nil: f.insert(.coordinationUnknown)
            case true?: f.insert(.managed)
            default: break
            }
            if a.simulatorAppRunning == nil || !fresh { f.insert(.activityUnknown) }
        }
        return f.sorted()
    }
}

// MARK: - Results and history

public enum CleanupOutcome: String, Sendable, Hashable, Codable {
    case movedToTrash = "moved_to_trash"
    case deleted
    case refused
    case failed
    case cancelled
    /// The operation ran but its effect could not be confirmed.
    case uncertain
}

/// One operation's result. Sizes are estimates; the free-space change is an observation of the whole
/// volume and can include unrelated activity, so it is never attributed to Loadvian with certainty.
public struct CleanupItemResult: Sendable, Hashable, Codable, Identifiable {
    public var id: String { approvalID }
    public var approvalID: String
    public var operation: CleanupOperation
    public var target: CleanupTarget
    public var label: String
    public var location: String
    public var outcome: CleanupOutcome
    public var failures: [CleanupPreflightFailure]
    /// Stable error code (approval error, command status); never file contents or command output.
    public var errorCode: String?
    public var estimatedBytes: UInt64?
    public var freeBytesBefore: UInt64?
    public var freeBytesAfter: UInt64?
    public var startedAt: Date
    public var finishedAt: Date

    public init(approvalID: String, operation: CleanupOperation, target: CleanupTarget, label: String, location: String,
                outcome: CleanupOutcome, failures: [CleanupPreflightFailure], errorCode: String?, estimatedBytes: UInt64?,
                freeBytesBefore: UInt64?, freeBytesAfter: UInt64?, startedAt: Date, finishedAt: Date) {
        self.approvalID = approvalID
        self.operation = operation
        self.target = target
        self.label = label
        self.location = location
        self.outcome = outcome
        self.failures = failures
        self.errorCode = errorCode
        self.estimatedBytes = estimatedBytes
        self.freeBytesBefore = freeBytesBefore
        self.freeBytesAfter = freeBytesAfter
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }

    public var observedFreeDelta: Int64? {
        guard let b = freeBytesBefore, let a = freeBytesAfter else { return nil }
        return Int64(clamping: a) - Int64(clamping: b)
    }
}

/// Local cleanup history (bounded). Contains labels, sanitized `~/...` locations, codes and sizes only.
public struct CleanupHistory: Sendable, Hashable, Codable {
    public static let maxEntries = 200
    public var entries: [CleanupItemResult]

    public init(entries: [CleanupItemResult] = []) { self.entries = entries }

    public func appending(_ results: [CleanupItemResult]) -> CleanupHistory {
        CleanupHistory(entries: Array((results.reversed() + entries).prefix(Self.maxEntries)))
    }

    public static func load(from url: URL) -> CleanupHistory {
        guard let data = try? Data(contentsOf: url) else { return CleanupHistory() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(CleanupHistory.self, from: data)) ?? CleanupHistory()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(self).write(to: url, options: [.atomic])
    }
}
