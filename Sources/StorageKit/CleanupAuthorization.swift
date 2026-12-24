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
    /// `root` pins the DerivedData root directory object the approved directory lives in (M7-B.1, H4).
    case directory(canonicalPath: String, identity: FileIdentity, root: FileIdentity)
    case simulator(udid: String, name: String, runtimeIdentifier: String)
    /// M10: the `Build` folder of one project with everything in it, and the Xcode that will rebuild it.
    case buildProducts(canonicalPath: String, project: FileIdentity, build: FileIdentity, root: FileIdentity,
                       content: BuildTreeSummary, toolchain: BuildToolchain)
    /// M10: what an interrupted removal left in Loadvian's staging folder.
    case buildLeftover(canonicalPath: String, build: FileIdentity, root: FileIdentity, content: BuildTreeSummary)
    /// M19: the download cache of one package tool with everything in it, and the program that cleans it.
    case packageCache(tool: PackageTool, canonicalPath: String, cache: FileIdentity, root: FileIdentity, content: BuildTreeSummary,
                      program: PackageToolIdentity)

    /// Shown before the approval (nil: not measured by the identity).
    public var content: BuildTreeSummary? {
        switch self {
        case .buildProducts(_, _, _, _, let c, _), .buildLeftover(_, _, _, let c), .packageCache(_, _, _, _, let c, _): c
        case .directory, .simulator: nil
        }
    }
}

/// The surfaces that may create a cleanup approval: an explicit confirmation in the Loadvian app, or a code typed on an
/// interactive terminal for `loadvian cleanup run|finish` (M10). Agents (MCP) and unattended CLI use cannot.
///
/// Threat model (M7-B.1): `.appConfirmation` is an in-process value. It proves that the call came from the
/// app's confirmation sheet code path, not that a human pressed the button: arbitrary code running as the
/// same user, a modified installation or authorized UI automation are outside this boundary.
public enum CleanupApprovalSurface: String, Sendable, Hashable, Codable {
    case appConfirmation = "app_confirmation"
    case agent
    case cli
    /// M10: a random code was shown and typed back on an interactive terminal.
    case terminalConfirmation = "terminal_confirmation"
}

public struct CleanupApproval: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    /// Immutable plan identifier (inventory snapshot + rules); a new scan gives a new plan.
    public var planID: String
    public var operation: CleanupOperation
    public var target: CleanupTarget
    public var identity: CleanupIdentity
    public var risk: CleanupRisk
    public var reversibility: CleanupReversibility
    public var estimatedBytes: UInt64?
    /// Informational wall-clock times. Validity is enforced with the monotonic clock (`deadline`).
    public var issuedAt: Date
    public var expiresAt: Date
    /// Monotonic deadline (`CLOCK_MONOTONIC_RAW` ns): a wall-clock change cannot extend it.
    public var deadline: UInt64
    public var surface: CleanupApprovalSurface
    /// Build output only: the use of the project at the moment of the approval (TD-3103).
    public var project: ProjectActivity?
}

/// What the user was shown about one item, read from the disk and not from the storage scan.
public struct CleanupEvidence: Sendable, Hashable {
    public var identity: CleanupIdentity
    /// Build output only.
    public var project: ProjectActivity?

    public init(identity: CleanupIdentity, project: ProjectActivity? = nil) {
        self.identity = identity
        self.project = project
    }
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
    /// Risk, reversibility or size estimate differ from what was shown and approved.
    case scopeMismatch = "scope_mismatch"
    /// The target changed between the confirmation sheet being shown and the approval (re-approve).
    case changedSinceReview = "changed_since_review"
    /// TD-3103: the project was used within the last hour, or its use could not be established.
    case projectActive = "project_active"
    case projectUseUnknown = "project_use_unknown"
    case validityOutOfRange = "validity_out_of_range"
    case limit
}

/// In-memory, single-use cleanup approvals. Lives only in the app process; a restart revokes everything.
/// Validity is measured on the monotonic clock at every check (grant, validate, consume).
public final class CleanupApprovalBook: @unchecked Sendable {
    public static let defaultValidity: TimeInterval = 5 * 60
    public static let maxValidity: TimeInterval = 15 * 60
    public static let maxOutstanding = 64

    private let lock = NSLock()
    private let clock: any SRMClock
    private var outstanding: [String: CleanupApproval] = [:]
    private var used: Set<String> = []

    public init(clock: any SRMClock = SystemClock()) { self.clock = clock }

    /// Grants one approval for one potentially eligible item. Only an explicit confirmation by the user may grant.
    /// `reviewed` is the identity bound when the confirmation sheet was displayed; `identity` is observed
    /// now. They must be equal, so a target that changed while the sheet was open needs a new approval.
    /// For build output both must also carry the use of the project (TD-3103): active or unknown refuses, whatever the
    /// storage scan said, and a use since the sheet was shown needs a new review.
    public func grant(_ candidate: CleanupCandidate, planID: String, reviewed: CleanupEvidence, current: CleanupEvidence,
                      surface: CleanupApprovalSurface,
                      validity: TimeInterval = CleanupApprovalBook.defaultValidity) throws(CleanupApprovalError) -> CleanupApproval {
        guard surface == .appConfirmation || surface == .terminalConfirmation else { throw .untrustedSurface }
        guard candidate.cleanupClass == .potentiallyEligible, let op = candidate.operation, candidate.blockers.isEmpty else {
            throw .notEligible
        }
        let identity = current.identity
        guard validity > 0, validity <= Self.maxValidity else { throw .validityOutOfRange }
        let now = clock.now()
        if case .buildProducts = candidate.target {
            switch ProjectActivity.problem(current.project, approved: reviewed.project, at: now.wallClock) {
            case .active: throw .projectActive
            case .unknown: throw .projectUseUnknown
            case .changed: throw .changedSinceReview
            case nil: break
            }
        }
        guard reviewed.identity == identity else { throw .changedSinceReview }
        guard Self.identity(identity, matches: candidate.target) else { throw .identityMismatch }
        let approval = CleanupApproval(id: "cleanup-" + UUID().uuidString.lowercased(), planID: planID, operation: op,
                                       target: candidate.target, identity: identity, risk: candidate.risk,
                                       reversibility: candidate.reversibility, estimatedBytes: candidate.reclaimableUpperBytes,
                                       issuedAt: now.wallClock, expiresAt: now.wallClock.addingTimeInterval(validity),
                                       deadline: now.monotonicNanoseconds &+ UInt64(validity * 1_000_000_000),
                                       surface: surface, project: current.project)
        lock.lock()
        defer { lock.unlock() }
        outstanding = outstanding.filter { $0.value.deadline > now.monotonicNanoseconds }
        guard outstanding.count < Self.maxOutstanding else { throw .limit }
        outstanding[approval.id] = approval
        return approval
    }

    /// Checks an approval without using it.
    public func validate(_ id: String, planID: String, candidate: CleanupCandidate,
                         identity: CleanupIdentity) throws(CleanupApprovalError) -> CleanupApproval {
        let mono = clock.now().monotonicNanoseconds
        lock.lock()
        defer { lock.unlock() }
        return try check(id, planID: planID, candidate: candidate, identity: identity, mono: mono)
    }

    /// Uses an approval exactly once, checking the monotonic deadline now. A second use is `replayed`.
    public func consume(_ id: String, planID: String, candidate: CleanupCandidate,
                        identity: CleanupIdentity) throws(CleanupApprovalError) -> CleanupApproval {
        let mono = clock.now().monotonicNanoseconds
        lock.lock()
        defer { lock.unlock() }
        let a = try check(id, planID: planID, candidate: candidate, identity: identity, mono: mono)
        outstanding[id] = nil
        used.insert(id)
        return a
    }

    public func revokeAll() { lock.withLock { outstanding.removeAll() } }

    public var outstandingCount: Int { lock.withLock { outstanding.count } }

    /// The full authorized scope: plan, operation, target, identity, risk, reversibility and estimate.
    private func check(_ id: String, planID: String, candidate: CleanupCandidate, identity: CleanupIdentity,
                       mono: UInt64) throws(CleanupApprovalError) -> CleanupApproval {
        if used.contains(id) { throw .replayed }
        guard let a = outstanding[id] else { throw .notFound }
        guard a.deadline > mono else {
            outstanding[id] = nil
            throw .expired
        }
        guard a.planID == planID else { throw .planMismatch }
        guard a.operation == candidate.operation else { throw .operationMismatch }
        guard a.target == candidate.target else { throw .targetMismatch }
        guard a.identity == identity else { throw .identityMismatch }
        guard a.risk == candidate.risk, a.reversibility == candidate.reversibility,
              a.estimatedBytes == candidate.reclaimableUpperBytes else { throw .scopeMismatch }
        return a
    }

    static func identity(_ identity: CleanupIdentity, matches target: CleanupTarget) -> Bool {
        switch (identity, target) {
        case (.directory(let path, _, _), .derivedData(let dir)): (path as NSString).lastPathComponent == dir
        case (.buildProducts(let path, _, _, _, _, _), .buildProducts(let dir)):
            path.hasSuffix("/" + dir + "/" + BuildProductsLayout.directoryName)
        case (.buildLeftover(let path, _, _, _), .buildLeftover(let id, _)): (path as NSString).lastPathComponent == id + ".removing"
        case (.packageCache(let tool, _, _, _, _, _), .packageCache(let t)): tool == t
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
    // M10: build output.
    case notOwned = "not_owned"
    /// Something in the folder is not build output.
    case unexpectedContent = "unexpected_content"
    /// Sources, archives, test results or credentials were found in the folder.
    case protectedContent = "protected_content"
    /// Symbols of a build that could have been given to others; no rebuild makes the same ones again (D-298).
    case distributionSymbols = "distribution_symbols"
    case tooLarge = "too_large"
    /// The selected Xcode is unknown or was not verified.
    case toolchainUnverified = "toolchain_unverified"
    /// Without the build database Loadvian cannot keep a build out.
    case interlockUnavailable = "interlock_unavailable"
    case cancelled
    /// M10-R1: another object has the name, or the record that would prove the opposite is missing.
    case identityChanged = "identity_changed"
    /// M10-R2: the list of approved entries is not there (also: removals before M10-R2), or is not the approved one.
    case manifestMissing = "manifest_missing"
    case manifestInvalid = "manifest_invalid"
    // M19: caches of package tools.
    case toolMissing = "tool_missing"
    /// The installed version is not one whose command was checked.
    case toolUnverified = "tool_unverified"
    case alreadyEmpty = "already_empty"
    /// Something in the folder changed minutes ago: an install may be running.
    case recentlyChanged = "recently_changed"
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
        guard lstat(root, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else { return .failure(.rootUnavailable) }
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
                                   identity: FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino)),
                                   root: FileIdentity(device: UInt64(bitPattern: Int64(rootStat.st_dev)),
                                                      inode: UInt64(rootStat.st_ino))))
    }
}

// MARK: - Preflight (repeated immediately before each operation)

/// Facts observed immediately before an operation. `nil` means unknown, which always blocks.
/// The coordination reservation is not a fact here: the daemon validates it itself (`cleanup.begin`,
/// M7-B.1 H1) immediately before the operation, so a locally asserted flag cannot stand in for it.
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
    /// Build output only: the use of the project, read now.
    public var project: ProjectActivity?

    public init(identity: Result<CleanupIdentity, CleanupPathProblem>?, deviceState: String? = nil,
                deviceAvailability: String? = nil, leased: Bool?, managed: Bool?, runningWorkloads: Int?,
                activity: ActivityObservation, now: MeasurementTimestamp, pressure: MemoryPressureState, pinned: Bool,
                project: ProjectActivity? = nil) {
        self.project = project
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
    /// M7-B.1 (H5): Simulator.app is running; a simulator operation is refused.
    case simulatorAppRunning = "simulator_app_running"
    /// M7-B.1: the app entered demo mode, or the execution gate is no longer on.
    case modeChanged = "mode_changed"
    /// TD-3103: the project was used within the last hour, since the approval, or nobody can say.
    case projectActive = "project_active"
    case projectUsed = "project_used_since_review"
    case projectUseUnknown = "project_use_unknown"

    public static func < (a: CleanupPreflightFailure, b: CleanupPreflightFailure) -> Bool { a.rawValue < b.rawValue }
}

extension CleanupPreflightFailure {
    public init(_ p: ProjectActivityProblem) {
        self = switch p {
        case .active: .projectActive
        case .changed: .projectUsed
        case .unknown: .projectUseUnknown
        }
    }
}

public enum CleanupPreflight {
    /// Every failure that applies (empty = may proceed to consume the approval). Unknown facts fail.
    /// Approval validity is checked on the monotonic clock when the approval is consumed.
    public static func check(_ approval: CleanupApproval, _ o: CleanupObservation) -> [CleanupPreflightFailure] {
        var f: Set<CleanupPreflightFailure> = []
        if approval.deadline <= o.now.monotonicNanoseconds { f.insert(.approvalInvalid) }
        switch o.identity {
        case nil: f.insert(.targetMissing)
        case .failure(.missing): f.insert(.targetMissing)
        case .failure: f.insert(.pathUnsafe)
        case .success(let id): if id != approval.identity { f.insert(.identityChanged) }
        }
        if o.pinned { f.insert(.pinned) }
        if ScanPolicy.detailedScanRefusal(o.pressure) != nil { f.insert(.resourcePressure) }
        let a = o.activity
        let fresh = a.isFresh(now: o.now)
        // Without process arguments a running build cannot be tied to one project or device: any Xcode,
        // xcodebuild or XCTest activity blocks every cleanup operation.
        let builds = [a.xcodeRunning, a.xcodebuildRunning, a.xctestRunning]
        if approval.target.isUsedByBuilds {
            if builds.contains(where: { $0 == true }) { f.insert(.activeBuildOrTest) }
            if !fresh || builds.contains(where: { $0 == nil }) { f.insert(.activityUnknown) }
        }
        switch o.runningWorkloads {
        case nil: f.insert(.coordinationUnknown)
        case let n?: if n > 0 { f.insert(.runningWorkload) }
        }
        if case .buildProducts = approval.target,
           let p = ProjectActivity.problem(o.project, approved: approval.project, at: o.now.wallClock) { f.insert(.init(p)) }
        switch approval.operation {
        case .trashDerivedData, .deleteBuildProducts, .cleanPackageCache:
            break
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
            // H5: a running Simulator.app blocks (previously only an unknown signal did).
            switch a.simulatorAppRunning {
            case nil: f.insert(.activityUnknown)
            case true?: f.insert(.simulatorAppRunning)
            default: break
            }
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
    /// The operation may have started but its effect could not be established. The coordination hold stays
    /// until the outcome is reconciled from the observed host state; nothing is retried automatically.
    case uncertain
    /// M7-B.1 (H4): an unexpected object was found in place of the approved one; it was put back or kept
    /// in Loadvian's staging folder, never deleted.
    case preserved
    /// M10: the removal started and a part is left in Loadvian's staging folder. Not reversible, never retried automatically.
    case partiallyDeleted = "partially_deleted"
}

/// What a permanent removal really did (M10). Every number is counted while removing; nothing is taken from the estimate.
public struct CleanupRemovalStats: Sendable, Hashable, Codable {
    public var deleted = 0
    /// The system refused to remove these.
    public var failed = 0
    /// Not attempted, because the removal was cancelled.
    public var skipped = 0
    /// Sizes of the removed files with one hard link. `allocatedBytes` is an upper bound of what the volume gets back.
    public var logicalBytes: UInt64 = 0
    public var allocatedBytes: UInt64 = 0
    /// M20-R1, caches of package tools only: what is still there.
    public var rest: Rest?

    /// Files and links after a tool's command, compared with the approved list. Sizes are on disk.
    public struct Rest: Sendable, Hashable, Codable {
        /// Approved, and the tool should have removed them.
        public var left: Int
        public var leftBytes: UInt64
        /// The tool keeps these by design.
        public var kept: Int
        public var keptBytes: UInt64
        /// New since the approval.
        public var added: Int

        public init(left: Int, leftBytes: UInt64, kept: Int, keptBytes: UInt64, added: Int) {
            self.left = left
            self.leftBytes = leftBytes
            self.kept = kept
            self.keptBytes = keptBytes
            self.added = added
        }
    }

    public init() {}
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
    /// M10, permanent removal only.
    public var removal: CleanupRemovalStats?
    /// M10: the durable record of this operation (`loadvian cleanup verify <id>`); nil when nothing was recorded.
    public var operationID: String?
    /// M10: false when the result could not be saved.
    public var recordSaved: Bool?

    public init(approvalID: String, operation: CleanupOperation, target: CleanupTarget, label: String, location: String,
                outcome: CleanupOutcome, failures: [CleanupPreflightFailure], errorCode: String?, estimatedBytes: UInt64?,
                freeBytesBefore: UInt64?, freeBytesAfter: UInt64?, startedAt: Date, finishedAt: Date,
                removal: CleanupRemovalStats? = nil, operationID: String? = nil, recordSaved: Bool? = nil) {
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
        self.removal = removal
        self.operationID = operationID
        self.recordSaved = recordSaved
    }

    /// How the result is named to the user: complete, partly, nothing removed, failed or not established. "Nothing removed" is
    /// a failure whose code says so; the stored outcomes stay the ones older versions can read.
    public var verdict: String {
        outcome == .failed && errorCode == "nothing_removed" ? "nothing_removed" : outcome.rawValue
    }

    /// A rest in Loadvian's staging folder, or an outcome nobody knows. What a package tool left is an ordinary cache.
    public var needsRecovery: Bool {
        switch outcome {
        case .uncertain, .preserved: true
        case .partiallyDeleted, .failed: operation != .cleanPackageCache
        case .deleted, .movedToTrash, .refused, .cancelled: false
        }
    }

    public var observedFreeDelta: Int64? {
        guard let b = freeBytesBefore, let a = freeBytesAfter else { return nil }
        return Int64(clamping: a) - Int64(clamping: b)
    }
}
