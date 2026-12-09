import Foundation

/// Stable, language-independent identifiers for every storage explanation that appears in
/// machine-readable output (R-016, D-045, D-047). Raw values are part of the JSON contract:
/// never rename one; add a new case instead. Human-readable text is produced only by presentation
/// layers (the CLI keeps the English fallback catalog; Turkish follows in Phase 07).
public enum StorageReasonCode: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    // Risk assessment
    case categoryBaseline = "category_baseline"
    case protected
    case notMeasured = "not_measured"
    case measurementIncomplete = "measurement_incomplete"
    case attributionUnknown = "attribution_unknown"
    case requiresReview = "requires_review"
    case attributionAmbiguous = "attribution_ambiguous"
    case attributionHeuristic = "attribution_heuristic"

    // Plan-level notes and per-entry contract fields
    case previewOnly = "preview_only"
    case candidatesNotAuthorized = "candidates_not_authorized"
    case trashDoesNotReclaim = "trash_does_not_reclaim"
    case inventoryNotMeasured = "inventory_not_measured"
    case activityStale = "activity_stale"
    case irreversibleOnceExecuted = "irreversible_once_executed"
    case singleUseApprovalRequired = "single_use_approval_required"

    // Reclaimable estimate bases
    case allocatedUpperBound = "allocated_upper_bound"
    case candidateUpperBoundSum = "candidate_upper_bound_sum"
    case notACandidate = "not_a_candidate"
    case noCandidates = "no_candidates"
    case candidatesIncomplete = "candidates_incomplete"
    case runtimeRemovalDisabled = "runtime_removal_disabled"
    case measurementOverflow = "measurement_overflow"

    // Reclaimable caveats
    case lowerBoundNotEstablished = "lower_bound_not_established"
    case snapshotsMayRetainBlocks = "snapshots_may_retain_blocks"
    case sharedCloneBlocks = "shared_clone_blocks"
    case hardLinksMayRetainBlocks = "hard_links_may_retain_blocks"
    case openFilesMayRetainBlocks = "open_files_may_retain_blocks"
    case concurrentWrites = "concurrent_writes"
    case purgeableSpaceNotAttributed = "purgeable_space_not_attributed"
    case cloneDoubleCountAcrossItems = "clone_double_count_across_items"

    // Attribution notes
    case sharedByAllProjects = "shared_by_all_projects"
    case topLevelEntries = "top_level_entries"
    case runtimeDependency = "runtime_dependency"
    case deviceCount = "device_count"
    case unmanagedNoOwnershipJournal = "unmanaged_no_ownership_journal"
    case deviceState = "device_state"
    case deviceAvailability = "device_availability"
    case deviceDirectoryMissing = "device_directory_missing"
    case notListedBySimctl = "not_listed_by_simctl"
    case hashMatchesWorkspace = "hash_matches_workspace"
    case hashUnverified = "hash_unverified"
    case nameMismatch = "name_mismatch"
    case infoPlistUnreadable = "info_plist_unreadable"
    case workspacePathMissing = "workspace_path_missing"
    case multipleWorktreesOrCheckouts = "multiple_worktrees_or_checkouts"
    case duplicateWorkspace = "duplicate_workspace"

    // Runtime notes
    case noDiscoveredDeviceReference = "no_discovered_device_reference"
    case listedOnlyByRuntimeList = "listed_only_by_runtime_list"
    case noRuntimeImageMatched = "no_runtime_image_matched"
    case runtimeReportedOnce = "runtime_reported_once"

    // Inventory, volume and command notes
    case decimalUnitsInHumanOutput = "decimal_units_in_human_output"
    case allocatedIsNotReclaimable = "allocated_is_not_reclaimable"
    case noFileModified = "no_file_modified"
    case lightweightNotMeasured = "lightweight_not_measured"
    case apfsContainerSharedCapacity = "apfs_container_shared_capacity"
    case importantCapacityIncludesPurgeable = "important_capacity_includes_purgeable"
    case estimatesNotAddedToCapacity = "estimates_not_added_to_capacity"
    case devicesUnmanagedNotDisposable = "devices_unmanaged_not_disposable"
    case reportedSizeIsLogical = "reported_size_is_logical"

    public static func < (lhs: StorageReasonCode, rhs: StorageReasonCode) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A reason code with typed, language-independent arguments (identifiers, counts, enum raw values).
/// Arguments never contain prose or absolute paths.
public struct StorageReason: Sendable, Hashable, Codable, Comparable {
    public var code: StorageReasonCode
    public var args: [String: String]

    public init(_ code: StorageReasonCode, _ args: [String: String] = [:]) {
        self.code = code
        self.args = args
    }

    public static func < (lhs: StorageReason, rhs: StorageReason) -> Bool {
        if lhs.code != rhs.code { return lhs.code < rhs.code }
        return lhs.args.sorted { $0.key < $1.key }.description < rhs.args.sorted { $0.key < $1.key }.description
    }

    private enum CodingKeys: String, CodingKey { case code, args }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(StorageReasonCode.self, forKey: .code)
        args = try c.decodeIfPresent([String: String].self, forKey: .args) ?? [:]
    }

    /// `args` is omitted when empty to keep the contract compact.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        if !args.isEmpty { try c.encode(args, forKey: .args) }
    }
}
