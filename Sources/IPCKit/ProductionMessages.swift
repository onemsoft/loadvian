import CryptoKit
import Foundation
import LeaseKit
import PolicyKit

// M4-B (protocol v4, additive): production activation, user approvals, managed real devices and the
// controlled real execution adapter. Every method here requires request version 4.

// MARK: - Approvals

/// Operations that need an explicit user decision on the trusted local approval surface. There is
/// no blanket permission: every approval names one operation, one exact target and a validity.
public enum ApprovalOperation: String, Codable, Sendable, CaseIterable, Hashable {
    case activateProduction = "activate_production"
    case deactivateProduction = "deactivate_production"
    case enrollDevice = "enroll_device"
    case unenrollDevice = "unenroll_device"
    case resolveQuarantine = "resolve_quarantine"
    case bootDevice = "boot_device"
    case shutdownDevice = "shutdown_device"
    /// Standing, time-boxed authorization for real builds of one exact project or workspace,
    /// limited to the listed schemes, configurations and actions.
    case authorizeProject = "authorize_project"
    /// Admits one queued workload that policy marked `request_user_approval` (Q-036).
    case admitWorkload = "admit_workload"

    /// Applied by the daemon when the user approves (no process is run).
    public var appliesOnDecision: Bool {
        switch self {
        case .activateProduction, .deactivateProduction, .enrollDevice, .unenrollDevice, .resolveQuarantine: true
        default: false
        }
    }

    /// Single-use: consumed by exactly one operation (boot, shutdown, admission).
    public var isSingleUse: Bool { self == .bootDevice || self == .shutdownDevice || self == .admitWorkload }

    /// Default and maximum validity of a granted approval (milliseconds).
    public var validityBounds: (default: Int64, max: Int64) {
        switch self {
        case .authorizeProject: (8 * 3_600_000, 24 * 3_600_000)
        case .bootDevice, .shutdownDevice, .admitWorkload: (10 * 60_000, 60 * 60_000)
        default: (10 * 60_000, 60 * 60_000)
        }
    }
}

public enum ApprovalState: String, Codable, Sendable, CaseIterable, Hashable {
    case pending
    case granted
    case denied
    /// Applied by the daemon at decision time (activation, enrollment, resolution).
    case applied
    /// Used by its single operation.
    case consumed
    case expired
    case revoked

    public var isFinal: Bool { self != .pending && self != .granted }
}

public enum ApprovalDecision: String, Codable, Sendable, Hashable {
    case approve
    case deny
}

/// Which trusted surface took the decision (recorded; the daemon verifies the peer itself).
public enum ApprovalSurface: String, Codable, Sendable, Hashable {
    case cli
    case app
}

public enum BuildAction: String, Codable, Sendable, CaseIterable, Hashable {
    case build
    case test
}

/// Exact scope of an approval. Unused fields stay nil.
public struct ApprovalScope: Codable, Sendable, Hashable {
    public var scopes: [ProductionScope]?
    public var pool: String?
    public var schemes: [String]?
    public var configurations: [String]?
    public var actions: [BuildAction]?

    public init(scopes: [ProductionScope]? = nil, pool: String? = nil, schemes: [String]? = nil,
                configurations: [String]? = nil, actions: [BuildAction]? = nil) {
        self.scopes = scopes
        self.pool = pool
        self.schemes = schemes
        self.configurations = configurations
        self.actions = actions
    }
}

public struct ApprovalRecord: Codable, Sendable, Hashable {
    public var id: String
    public var operation: ApprovalOperation
    /// Exact target: device UDID, canonical project/workspace path, workload id, or `production`.
    public var target: String
    public var scope: ApprovalScope
    public var state: ApprovalState
    /// Session that asked (an agent or client); nil when the user created it on the trusted surface.
    public var requestedBySession: String?
    public var requesterKind: String?
    public var createdAt: Date
    public var decidedAt: Date?
    /// Informational wall-clock end of validity; enforcement uses the monotonic clock.
    public var expiresAt: Date?
    public var validityMilliseconds: Int64
    public var surface: ApprovalSurface?
    /// Why it ended (expired, consumed by, refused application).
    public var reason: LeaseReasonCode?

    public init(id: String, operation: ApprovalOperation, target: String, scope: ApprovalScope, state: ApprovalState,
                requestedBySession: String?, requesterKind: String?, createdAt: Date, decidedAt: Date? = nil,
                expiresAt: Date? = nil, validityMilliseconds: Int64, surface: ApprovalSurface? = nil,
                reason: LeaseReasonCode? = nil) {
        self.id = id
        self.operation = operation
        self.target = target
        self.scope = scope
        self.state = state
        self.requestedBySession = requestedBySession
        self.requesterKind = requesterKind
        self.createdAt = createdAt
        self.decidedAt = decidedAt
        self.expiresAt = expiresAt
        self.validityMilliseconds = validityMilliseconds
        self.surface = surface
        self.reason = reason
    }
}

public struct ApprovalRequestParams: Codable, Sendable, Hashable {
    public var requestId: String
    public var operation: ApprovalOperation
    public var target: String
    public var scope: ApprovalScope
    /// Requested validity once granted (bounded per operation).
    public var validityMilliseconds: Int64?

    public init(requestId: String, operation: ApprovalOperation, target: String, scope: ApprovalScope = ApprovalScope(),
                validityMilliseconds: Int64? = nil) {
        self.requestId = requestId
        self.operation = operation
        self.target = target
        self.scope = scope
        self.validityMilliseconds = validityMilliseconds
    }
}

/// Trusted surface only: decide a pending approval, or create and decide one in a single step
/// (user-initiated operations such as activation or enrollment).
public struct ApprovalDecideParams: Codable, Sendable, Hashable {
    public var approvalId: String?
    public var request: ApprovalRequestParams?
    public var decision: ApprovalDecision
    public var surface: ApprovalSurface

    public init(approvalId: String? = nil, request: ApprovalRequestParams? = nil, decision: ApprovalDecision,
                surface: ApprovalSurface) {
        self.approvalId = approvalId
        self.request = request
        self.decision = decision
        self.surface = surface
    }
}

public struct ApprovalListParams: Codable, Sendable, Hashable {
    public var state: String?
    public var limit: Int?

    public init(state: String? = nil, limit: Int? = nil) {
        self.state = state
        self.limit = limit
    }
}

public struct ApprovalListResult: Codable, Sendable, Hashable {
    public var approvals: [ApprovalRecord]
    public init(approvals: [ApprovalRecord]) { self.approvals = approvals }
}

public struct ApprovalResult: Codable, Sendable, Hashable {
    public var approval: ApprovalRecord
    /// Set when the decision enrolled, unenrolled or resolved a device.
    public var device: ManagedDevice?
    /// Set when the decision changed the activation.
    public var activation: ProductionActivation?

    public init(approval: ApprovalRecord, device: ManagedDevice? = nil, activation: ProductionActivation? = nil) {
        self.approval = approval
        self.device = device
        self.activation = activation
    }
}

// MARK: - Production status

public struct ProductionStatusResult: Codable, Sendable, Hashable {
    public var namespaceKind: AuthorityNamespaceKind
    /// Test namespaces are always active for their synthetic fixtures.
    public var activation: ProductionActivation
    public var pendingApprovals: Int
    public var grantedApprovals: Int
    /// Booted-device idle attribution (S-01 in-device evidence) is disabled until live-verified; a
    /// booted managed device therefore never counts as idle.
    public var bootedDeviceIdleAttribution: Bool
    public var managedDevices: Int
    public var runningExecutions: Int
    public var orphanedExecutions: Int
    /// M5-C: evidence of a running legacy authority (`srmd`). While set, activation and every activated
    /// mutation are refused (`legacy_authority_running`); nil when none is detected. Optional and additive.
    public var legacyAuthority: String?

    public init(namespaceKind: AuthorityNamespaceKind, activation: ProductionActivation, pendingApprovals: Int,
                grantedApprovals: Int, bootedDeviceIdleAttribution: Bool, managedDevices: Int, runningExecutions: Int,
                orphanedExecutions: Int, legacyAuthority: String? = nil) {
        self.legacyAuthority = legacyAuthority
        self.namespaceKind = namespaceKind
        self.activation = activation
        self.pendingApprovals = pendingApprovals
        self.grantedApprovals = grantedApprovals
        self.bootedDeviceIdleAttribution = bootedDeviceIdleAttribution
        self.managedDevices = managedDevices
        self.runningExecutions = runningExecutions
        self.orphanedExecutions = orphanedExecutions
    }
}

// MARK: - Device power (boot / shutdown of managed devices)

public enum DevicePowerAction: String, Codable, Sendable, Hashable {
    case boot
    case shutdown

    public var approvalOperation: ApprovalOperation { self == .boot ? .bootDevice : .shutdownDevice }
}

public enum DevicePowerPhase: String, Codable, Sendable, Hashable {
    /// The daemon validates lease, fence, approval and observed state, consumes the approval and
    /// marks the device busy. The client then runs `simctl boot|shutdown` itself (D-081).
    case authorize
    /// The client reports its result; the busy mark is cleared.
    case report
}

public struct DevicePowerParams: Codable, Sendable, Hashable {
    public var requestId: String
    public var deviceId: String
    public var action: DevicePowerAction
    public var phase: DevicePowerPhase
    public var approvalId: String?
    public var leaseId: String?
    public var fence: FencingToken?
    public var succeeded: Bool?

    public init(requestId: String, deviceId: String, action: DevicePowerAction, phase: DevicePowerPhase,
                approvalId: String? = nil, leaseId: String? = nil, fence: FencingToken? = nil, succeeded: Bool? = nil) {
        self.requestId = requestId
        self.deviceId = deviceId
        self.action = action
        self.phase = phase
        self.approvalId = approvalId
        self.leaseId = leaseId
        self.fence = fence
        self.succeeded = succeeded
    }
}

public struct DevicePowerResult: Codable, Sendable, Hashable {
    public var deviceId: String
    public var action: DevicePowerAction
    public var phase: DevicePowerPhase
    /// True only on the first, non-replayed authorization: the client may run the command once.
    public var authorized: Bool
    public var approvalId: String?

    public init(deviceId: String, action: DevicePowerAction, phase: DevicePowerPhase, authorized: Bool,
                approvalId: String?) {
        self.deviceId = deviceId
        self.action = action
        self.phase = phase
        self.authorized = authorized
        self.approvalId = approvalId
    }
}

// MARK: - Real execution (controlled xcodebuild adapter, S-1503)

public enum BuildContainerKind: String, Codable, Sendable, Hashable {
    case project
    case workspace
}

public enum BuildDestination: String, Codable, Sendable, Hashable {
    /// `generic/platform=iOS Simulator`: build only, no device.
    case genericSimulator = "generic_simulator"
    /// `id=<UDID>` of the managed device leased by the same session.
    case leasedDevice = "leased_device"
}

/// Typed execution request. No executable path, no free-form argument and no environment can be
/// expressed; the client adapter builds a fixed argv from these fields only.
public struct ExecutionRequest: Codable, Sendable, Hashable {
    public var containerPath: String
    public var containerKind: BuildContainerKind
    public var scheme: String
    public var configuration: String
    public var action: BuildAction
    public var destination: BuildDestination

    public init(containerPath: String, containerKind: BuildContainerKind, scheme: String, configuration: String,
                action: BuildAction, destination: BuildDestination) {
        self.containerPath = containerPath
        self.containerKind = containerKind
        self.scheme = scheme
        self.configuration = configuration
        self.action = action
        self.destination = destination
    }
}

public enum ExecutionPhase: String, Codable, Sendable, Hashable {
    /// Start authorized; the client has not attached its process yet.
    case launching
    /// Process attached (pid + start time) and alive.
    case running
    /// Still alive (or not yet proven gone) but its session, lease or run deadline ended: kept
    /// accounted, never assumed stopped, never signalled by Loadvian.
    case orphaned
    /// Positive evidence: the process is gone.
    case exited
}

public struct ExecutionInfo: Codable, Sendable, Hashable {
    public var request: ExecutionRequest
    public var derivedDataPath: String
    public var destinationDeviceId: String?
    public var phase: ExecutionPhase
    public var pid: Int32?
    public var pidStartMicroseconds: Int64?
    public var orphanReason: PolicyReasonCode?
    public var exitStatus: Int32?
    /// Reconstructed from process evidence after a daemon restart.
    public var recovered: Bool
    /// Authority namespace id: the client puts it in the `SRM_NAMESPACE_ID` marker so a restarted
    /// daemon recognizes only its own namespace's builds.
    public var namespaceId: String?
    /// Descendants of the primary build process (process tree, or inherited marker) observed alive at
    /// the last check; they keep the reservation for a bounded grace after the primary exits.
    public var relatedProcessCount: Int?
    /// Descendants still alive when the grace ended: reported, never signalled, no longer reserved.
    public var detachedHelperCount: Int?

    public init(request: ExecutionRequest, derivedDataPath: String, destinationDeviceId: String?,
                phase: ExecutionPhase, pid: Int32? = nil, pidStartMicroseconds: Int64? = nil,
                orphanReason: PolicyReasonCode? = nil, exitStatus: Int32? = nil, recovered: Bool = false,
                namespaceId: String? = nil) {
        self.namespaceId = namespaceId
        self.request = request
        self.derivedDataPath = derivedDataPath
        self.destinationDeviceId = destinationDeviceId
        self.phase = phase
        self.pid = pid
        self.pidStartMicroseconds = pidStartMicroseconds
        self.orphanReason = orphanReason
        self.exitStatus = exitStatus
        self.recovered = recovered
    }
}

public struct WorkloadAttachParams: Codable, Sendable, Hashable {
    public var requestId: String
    public var workloadId: String
    public var pid: Int32
    public var pidStartMicroseconds: Int64

    public init(requestId: String, workloadId: String, pid: Int32, pidStartMicroseconds: Int64) {
        self.requestId = requestId
        self.workloadId = workloadId
        self.pid = pid
        self.pidStartMicroseconds = pidStartMicroseconds
    }
}

/// Environment markers the adapter sets on the build process. The daemon reads only these
/// `SRM_*` variables of same-user processes (never other environment values) to attribute a
/// running build to its workload, also after a restart.
public enum ExecutionMarker {
    public static let prefix = "SRM_"
    public static let workloadId = "SRM_WORKLOAD_ID"
    public static let namespaceId = "SRM_NAMESPACE_ID"
    public static let project = "SRM_PROJECT_ID"
    public static let category = "SRM_WORKLOAD_CATEGORY"
    public static let deviceId = "SRM_DEVICE_UDID"
    public static let buildIdentity = "SRM_BUILD_IDENTITY"
}

/// Pure validation shared by the daemon (authorization) and the client adapter (argv).
public enum ExecutionValidation {
    /// Scheme and configuration names: letters, digits, space, `_ - . +`, 1–64 characters, no
    /// leading `-` (never parsed as an option).
    public static func isSafeName(_ value: String) -> Bool {
        guard (1...64).contains(value.count), !value.hasPrefix("-"), !value.hasPrefix(" "), !value.hasSuffix(" ") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { s in
            (s.value < 128 && (CharacterSet.alphanumerics.contains(s) || " _-.+".unicodeScalars.contains(s)))
        }
    }

    /// Canonical absolute container path: resolved symlinks, `.xcodeproj` or `.xcworkspace`
    /// matching `kind`, an existing directory, no control characters. Nil when invalid.
    public static func canonicalContainer(_ path: String, kind: BuildContainerKind) -> String? {
        guard path.hasPrefix("/"), path.count <= 1_024,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let canonical = String(cString: resolved)
        let ext = kind == .project ? "xcodeproj" : "xcworkspace"
        guard (canonical as NSString).pathExtension == ext else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else { return nil }
        return canonical
    }

    /// A shared or user scheme file must exist for the scheme (autogenerated schemes are refused:
    /// listing them would need `xcodebuild -list`, which can resolve packages and touch the project).
    public static func schemeExists(container: String, scheme: String) -> Bool {
        let fm = FileManager.default
        var dirs = [container + "/xcshareddata/xcschemes"]
        if let users = try? fm.contentsOfDirectory(atPath: container + "/xcuserdata") {
            dirs += users.filter { $0.hasSuffix(".xcuserdatad") }.map { container + "/xcuserdata/\($0)/xcschemes" }
        }
        // A workspace's schemes may live in its member projects; only the workspace's own and the
        // projects next to it (one level) are searched, never recursively.
        if container.hasSuffix(".xcworkspace") {
            let parent = (container as NSString).deletingLastPathComponent
            if let items = try? fm.contentsOfDirectory(atPath: parent) {
                dirs += items.filter { $0.hasSuffix(".xcodeproj") }.map { parent + "/\($0)/xcshareddata/xcschemes" }
            }
        }
        return dirs.contains { fm.fileExists(atPath: $0 + "/" + scheme + ".xcscheme") }
    }

    /// Stable build identity of (container, scheme, configuration): one DerivedData directory per
    /// identity, never shared by two concurrent workloads (`build_identity_busy`).
    public static func buildIdentity(container: String, scheme: String, configuration: String) -> String {
        let digest = SHA256.hash(data: Data("\(container)\n\(scheme)\n\(configuration)".utf8))
        return "bid-" + digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a project authorization covers a request.
    public static func covers(_ scope: ApprovalScope, scheme: String, configuration: String, action: BuildAction) -> Bool {
        (scope.schemes ?? []).contains(scheme) && (scope.configurations ?? []).contains(configuration)
            && (scope.actions ?? []).contains(action)
    }
}
