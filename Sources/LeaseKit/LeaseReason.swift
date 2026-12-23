/// Language-independent reason and error codes for pool, session, lease, queue, IPC and recovery
/// decisions (Phase 04). Raw values are part of the IPC and JSON contract: snake_case English
/// identifiers that are never translated (D-045). Human text lives in presentation layers only.
public enum LeaseReasonCode: String, Codable, Sendable, CaseIterable, Hashable {
    // Availability / transition reasons
    case fixtureEnrolled = "fixture_enrolled"
    case leaseGranted = "lease_granted"
    case leaseReleased = "lease_released"
    case leaseExpired = "lease_expired"
    case sessionExpired = "session_expired"
    case sessionClosed = "session_closed"
    case holderLost = "holder_lost"
    case authorityLostRestart = "authority_lost_restart"
    case reconcileIdleConfirmed = "reconcile_idle_confirmed"
    case workloadBusy = "workload_busy"
    case workloadUnknown = "workload_unknown"
    case reconcileTimeout = "reconcile_timeout"
    case revokedRecovery = "revoked_recovery"
    case recoveryAcknowledged = "recovery_acknowledged"
    case quarantineResolvedTest = "quarantine_resolved_test"
    case queueGranted = "queue_granted"
    case queueCancelled = "queue_cancelled"
    case queueWaitExpired = "queue_wait_expired"

    // Request / protocol errors
    case unsupportedProtocolVersion = "unsupported_protocol_version"
    case malformedRequest = "malformed_request"
    case frameTooLarge = "frame_too_large"
    case unknownMethod = "unknown_method"
    case invalidParams = "invalid_params"
    case rateLimited = "rate_limited"
    case connectionLimit = "connection_limit"
    case requestTimeout = "request_timeout"
    case peerRejected = "peer_rejected"
    case shuttingDown = "shutting_down"
    case responseTooLarge = "response_too_large"

    // Session errors
    case sessionRequired = "session_required"
    case sessionNotFound = "session_not_found"
    case sessionTokenMismatch = "session_token_mismatch"
    case sessionNotActive = "session_not_active"
    case sessionLimit = "session_limit"
    case leaseLimit = "lease_limit"

    // Pool / lease / queue errors
    case notTestNamespace = "not_test_namespace"
    case deviceNotManaged = "device_not_managed"
    case deviceNotAvailable = "device_not_available"
    case poolNotFound = "pool_not_found"
    case noDeviceAvailable = "no_device_available"
    case queueHasWaiters = "queue_has_waiters"
    case queueFull = "queue_full"
    case queueNotFound = "queue_not_found"
    case queueNotWaiting = "queue_not_waiting"
    case leaseNotFound = "lease_not_found"
    case leaseNotActive = "lease_not_active"
    case leaseSessionMismatch = "lease_session_mismatch"
    case staleFence = "stale_fence"
    case staleEpoch = "stale_epoch"
    case ttlOutOfRange = "ttl_out_of_range"
    case idempotencyConflict = "idempotency_conflict"
    case invalidIdentifier = "invalid_identifier"
    // Phase 04-A
    case leaseDeadlineMissing = "lease_deadline_missing"
    case sessionLifetimeExceeded = "session_lifetime_exceeded"
    case requestSequenceStale = "request_sequence_stale"
    case namespaceMismatch = "namespace_mismatch"
    case staleAuthorityInstance = "stale_authority_instance"
    case serverBusy = "server_busy"
    case peerConnectionLimit = "peer_connection_limit"
    case peerSessionLimit = "peer_session_limit"
    case observationStale = "observation_stale"
    case snapshotCollectorHung = "snapshot_collector_hung"
    // Phase 05 (protocol v3): workload coordination errors. Policy decisions themselves use
    // `PolicyReasonCode` and are results, not errors.
    case methodRequiresNewerProtocol = "method_requires_newer_protocol"
    case workloadNotFound = "workload_not_found"
    case workloadSessionMismatch = "workload_session_mismatch"
    case workloadStateConflict = "workload_state_conflict"
    case workloadQueueFull = "workload_queue_full"
    // M4-B (protocol v4): production activation, approvals, managed real devices, real execution.
    case productionNotActivated = "production_not_activated"
    case productionActivated = "production_activated"
    case productionDeactivated = "production_deactivated"
    // M5-C (C-2): a pre-rename `srmd` is running; activation and activated-scope mutations are refused.
    case legacyAuthorityRunning = "legacy_authority_running"
    case untrustedApprovalSurface = "untrusted_approval_surface"
    case approvalNotFound = "approval_not_found"
    case approvalNotGranted = "approval_not_granted"
    case approvalMismatch = "approval_mismatch"
    case approvalLimit = "approval_limit"
    case userEnrolled = "user_enrolled"
    case deviceUnenrolled = "device_unenrolled"
    case quarantineResolvedUser = "quarantine_resolved_user"
    case deviceNotObserved = "device_not_observed"
    case deviceStateConflict = "device_state_conflict"
    case deviceBusy = "device_busy"
    case deviceUnverified = "device_unverified"
    case devicePowerAuthorized = "device_power_authorized"
    case projectNotAuthorized = "project_not_authorized"
    case executionInvalid = "execution_invalid"
    case executionStillRunning = "execution_still_running"
    case executionProcessMismatch = "execution_process_mismatch"
    /// The process exists but its identity cannot be read yet (e.g. during `exec`); retry the attach.
    case executionIdentityPending = "execution_identity_pending"
    // M7-B (protocol v5): cleanup reservations.
    case cleanupReserved = "cleanup_reserved"
    case cleanupReservationConflict = "cleanup_reservation_conflict"
    case cleanupTargetManaged = "cleanup_target_managed"
    case cleanupActiveWork = "cleanup_active_work"
    case cleanupReservationNotFound = "cleanup_reservation_not_found"
    // M7-B.1 (protocol v5): operation lifecycle (owner, daemon generation, state).
    case cleanupOwnerMismatch = "cleanup_owner_mismatch"
    case cleanupGenerationMismatch = "cleanup_generation_mismatch"
    case cleanupStateConflict = "cleanup_state_conflict"
    // M7-B.2 (protocol v5): previous owner may still run; holds only in isolated test namespaces.
    case cleanupOwnerActive = "cleanup_owner_active"
    case cleanupNamespaceRefused = "cleanup_namespace_refused"
    /// M14 (D-278): this service does not optimize simulators in its namespace (release gate closed).
    case optimizationNotReleased = "optimization_not_released"

    // Recovery / persistence
    case recoveryMode = "recovery_mode"
    case storeUnavailable = "store_unavailable"
    case storeCorrupt = "store_corrupt"
    case integrityCheckFailed = "integrity_check_failed"
    case unsupportedSchema = "unsupported_schema"
    case migrationFailed = "migration_failed"
    case invariantViolation = "invariant_violation"
    case persistenceFailure = "persistence_failure"
    case fencingContinuityLost = "fencing_continuity_lost"
    case ownershipEvidenceMissing = "ownership_evidence_missing"
    case storeBusy = "store_busy"
    case internalError = "internal_error"

    // Observation labels
    case workloadAttributionUnverified = "workload_attribution_unverified"
    case snapshotStale = "snapshot_stale"
    case snapshotUnavailable = "snapshot_unavailable"
    case observedUnmanaged = "observed_unmanaged"
    case unrecognizedReason = "unrecognized_reason"

    /// Decodes stored or received raw values; unknown values never crash a reader.
    public init(stored raw: String) {
        self = LeaseReasonCode(rawValue: raw) ?? .unrecognizedReason
    }
}

/// A structured, language-independent failure. `args` carries machine-readable context only
/// (identifiers, numbers); it never contains free text, credentials or process arguments.
public struct LeaseFailure: Error, Sendable, Hashable, Codable {
    public var code: LeaseReasonCode
    public var args: [String: String]

    public init(_ code: LeaseReasonCode, _ args: [String: String] = [:]) {
        self.code = code
        self.args = args
    }
}
