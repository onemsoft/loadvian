import Foundation

/// A violated safety invariant found in persisted state. Any violation puts the daemon into
/// recovery mode (no grants, state preserved, read-only observation).
public struct InvariantViolation: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// I1: more than one active lease for a device.
        case multipleActiveLeases = "multiple_active_leases"
        /// I2: an active lease whose device is not `leased`.
        case activeLeaseDeviceNotLeased = "active_lease_device_not_leased"
        /// I3: a `leased` device without exactly one active lease.
        case leasedDeviceWithoutLease = "leased_device_without_lease"
        /// I4: a lease fence above the device's highest issued generation (fencing continuity lost).
        case fenceAboveDeviceGeneration = "fence_above_device_generation"
        /// I5: an active lease whose session is not active.
        case activeLeaseInactiveSession = "active_lease_inactive_session"
        /// I6: an active lease from another authority epoch.
        case activeLeaseForeignEpoch = "active_lease_foreign_epoch"
        /// I7: a managed device without ownership evidence.
        case missingOwnershipEvidence = "missing_ownership_evidence"
        /// I8: a granted queue request whose lease does not exist.
        case grantedQueueWithoutLease = "granted_queue_without_lease"
        /// I11 (M4-B): test namespaces hold synthetic fixtures only; a default namespace holds only
        /// explicitly enrolled real devices (UDID ids).
        case ownershipNamespaceMismatch = "ownership_namespace_mismatch"
    }

    public var kind: Kind
    public var subject: String

    public init(kind: Kind, subject: String) {
        self.kind = kind
        self.subject = subject
    }

    public var recoveryReason: LeaseReasonCode {
        switch kind {
        case .fenceAboveDeviceGeneration: .fencingContinuityLost
        case .missingOwnershipEvidence: .ownershipEvidenceMissing
        default: .invariantViolation
        }
    }
}

public enum InvariantChecker {
    /// - Parameters:
    ///   - activeLeases: every lease in state `active` (the full history is not needed).
    ///   - sessions: at least every session referenced by `activeLeases`.
    ///   - maxFenceByDevice: highest lease fence ever recorded per device (any lease state).
    ///   - grantedQueueWithoutLease: ids of granted queue requests whose lease row is missing.
    public static func check(authority: AuthorityRecord, devices: [ManagedDevice], activeLeases: [LeaseRecord],
                             sessions: [SessionRecord], maxFenceByDevice: [String: Int64],
                             devicesWithEvidence: Set<String>, grantedQueueWithoutLease: [String] = [])
        -> [InvariantViolation] {
        var out: [InvariantViolation] = []
        let deviceById = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sessionById = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let active = activeLeases.filter { $0.state == .active }
        let activeByDevice = Dictionary(grouping: active, by: \.deviceId)
        for (deviceId, list) in activeByDevice.sorted(by: { $0.key < $1.key }) where list.count > 1 {
            out.append(InvariantViolation(kind: .multipleActiveLeases, subject: deviceId))
        }
        for lease in active.sorted(by: { $0.id < $1.id }) {
            if deviceById[lease.deviceId]?.availability != .leased {
                out.append(InvariantViolation(kind: .activeLeaseDeviceNotLeased, subject: lease.id))
            }
            if sessionById[lease.sessionId]?.state != .active {
                out.append(InvariantViolation(kind: .activeLeaseInactiveSession, subject: lease.id))
            }
            if lease.epoch != authority.epoch {
                out.append(InvariantViolation(kind: .activeLeaseForeignEpoch, subject: lease.id))
            }
        }
        for device in devices.sorted(by: { $0.id < $1.id }) {
            if let maxFence = maxFenceByDevice[device.id], maxFence > device.fenceGeneration {
                out.append(InvariantViolation(kind: .fenceAboveDeviceGeneration, subject: device.id))
            }
            if device.availability == .leased, (activeByDevice[device.id]?.count ?? 0) != 1 {
                out.append(InvariantViolation(kind: .leasedDeviceWithoutLease, subject: device.id))
            }
            if !devicesWithEvidence.contains(device.id) {
                out.append(InvariantViolation(kind: .missingOwnershipEvidence, subject: device.id))
            }
            let expected: DeviceOwnership = authority.namespaceKind == .test ? .syntheticFixture : .userEnrolled
            if device.ownership != expected {
                out.append(InvariantViolation(kind: .ownershipNamespaceMismatch, subject: device.id))
            }
        }
        for id in grantedQueueWithoutLease.sorted() {
            out.append(InvariantViolation(kind: .grantedQueueWithoutLease, subject: id))
        }
        return out
    }
}
