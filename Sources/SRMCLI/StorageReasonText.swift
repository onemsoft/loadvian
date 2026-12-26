import StorageKit

/// English fallback text for storage reason codes (D-045, R-016). This is the only place where
/// storage explanations become sentences; JSON output carries the codes and arguments. Phase 07 moves
/// these strings to a String Catalog and adds Turkish. The switch is exhaustive, so a new code cannot
/// ship without English text.
enum StorageReasonText {
    static func english(_ reason: StorageReason) -> String {
        let a = reason.args
        func arg(_ k: String) -> String { a[k] ?? "?" }
        switch reason.code {
        case .categoryBaseline: return categoryBaseline(StorageCategory(rawValue: arg("category")))
        case .protected: return "protected: \(arg("protections"))"
        case .notMeasured: return "not measured"
        case .measurementIncomplete: return "measurement incomplete: \(arg("reasons"))"
        case .attributionUnknown: return "ownership or attribution unknown"
        case .requiresReview: return "requires review: \(arg("protections"))"
        case .attributionAmbiguous: return "attribution is ambiguous"
        case .attributionHeuristic: return "attribution relies on a version-dependent heuristic (\(arg("method"))); it authorizes nothing"
        case .previewOnly: return "preview only: executable=false; there is no apply command"
        case .candidatesNotAuthorized: return "potential candidates are not authorized for deletion"
        case .trashDoesNotReclaim: return "moving to Trash does not reclaim space; observed reclaimed space is never reported"
        case .inventoryNotMeasured: return "inventory was not measured in detail: unmeasured entries are insufficient_evidence"
        case .activityStale: return "activity observation missing or stale: activity-dependent items require review"
        case .irreversibleOnceExecuted: return "irreversible once executed; Trash keeps blocks allocated until emptied (the tool never empties Trash)"
        case .singleUseApprovalRequired: return "needs a future trusted approval surface with single-use approval tokens (D-017); not available"
        case .allocatedUpperBound: return "upper bound: allocated bytes; no lower bound is claimed"
        case .candidateUpperBoundSum: return "sum of candidate upper bounds"
        case .notACandidate: return "not a potential candidate"
        case .noCandidates: return "no potential candidates"
        case .candidatesIncomplete: return "one or more candidates lack a complete measurement"
        case .runtimeRemovalDisabled: return "runtimes are not part of cleanup"
        case .measurementOverflow: return "measurement overflowed"
        case .lowerBoundNotEstablished: return "no guaranteed minimum: APFS private size is an observation, not a reclaimable floor"
        case .snapshotsMayRetainBlocks: return "local snapshots can keep blocks allocated"
        case .sharedCloneBlocks: return "APFS clones share blocks with other files"
        case .hardLinksMayRetainBlocks: return "hard-linked files may free nothing"
        case .openFilesMayRetainBlocks: return "open files keep blocks allocated until closed"
        case .concurrentWrites: return "other processes write to the volume concurrently"
        case .purgeableSpaceNotAttributed: return "purgeable space is not attributed to items"
        case .cloneDoubleCountAcrossItems: return "sums may double count clones shared between items"
        case .sharedByAllProjects: return "shared by all projects"
        case .topLevelEntries: return "\(arg("count")) top-level entries"
        case .runtimeDependency: return "dependency: \(arg("state"))"
        case .deviceCount: return "\(arg("count")) devices"
        case .unmanagedNoOwnershipJournal: return "unmanaged (no ownership journal)"
        case .deviceState: return "state: \(arg("state"))"
        case .deviceAvailability: return "availability: \(arg("availability"))"
        case .deviceDirectoryMissing: return "device directory not found in default device set"
        case .notListedBySimctl: return "not listed by simctl; ownership not established"
        case .hashMatchesWorkspace: return "DerivedData hash matches the workspace path (heuristic)"
        case .hashUnverified: return "DerivedData hash not confirmed; name matches"
        case .nameMismatch: return "DerivedData name does not match the workspace"
        case .infoPlistUnreadable: return "DerivedData info.plist unreadable"
        case .workspacePathMissing: return "DerivedData info.plist has no workspace path"
        case .multipleWorktreesOrCheckouts: return "several checkouts or worktrees of this project"
        case .duplicateWorkspace: return "several DerivedData directories claim the same workspace"
        case .noDiscoveredDeviceReference: return "no discovered device uses this runtime; it may still be needed"
        case .listedOnlyByRuntimeList: return "listed only by simctl runtime list"
        case .noRuntimeImageMatched: return "no runtime disk image matched (bundled or legacy runtime)"
        case .runtimeReportedOnce: return "runtime storage is shared and reported once under runtimes"
        case .decimalUnitsInHumanOutput: return "measurements use bytes; human output uses decimal units (1 GB = 10^9 bytes)"
        case .allocatedIsNotReclaimable: return "allocated size is not reclaimable space; private size is a separate observation"
        case .noFileModified: return "no file was modified, moved or deleted"
        case .lightweightNotMeasured: return "lightweight inventory: sizes were not measured"
        case .apfsContainerSharedCapacity: return "APFS volumes share one container: sibling capacities overlap"
        case .importantCapacityIncludesPurgeable: return "important-usage capacity may include purgeable space"
        case .estimatesNotAddedToCapacity: return "cleanup estimates are never added to available capacity"
        case .devicesUnmanagedNotDisposable: return "every device is unmanaged; shutdown or unavailable does not mean disposable"
        case .reportedSizeIsLogical: return "reported size is simctl dataPathSize (logical); allocated size needs 'storage scan'"
        }
    }

    static func english(_ code: StorageReasonCode) -> String { english(StorageReason(code)) }

    static func categoryBaseline(_ category: StorageCategory?) -> String {
        guard let category else { return "category baseline" }
        switch category {
        case .simulatorLogs: return "logs are regenerated; their diagnostic value is lost"
        case .simulatorTemporary: return "temporary files are recreated on demand"
        case .xcodeCaches: return "Xcode recreates its caches; first launch/build is slower"
        case .derivedDataIndex: return "the index is rebuilt in the background (CPU and time)"
        case .derivedDataLogs: return "build logs are lost"
        case .xctestDeviceClones: return "xcodebuild recreates parallel-testing clones"
        case .previewDevices: return "Xcode recreates preview devices"
        case .derivedDataSharedCaches: return "shared module caches serve every project: all projects rebuild modules"
        case .derivedDataIntermediates: return "next build is a cold build"
        case .derivedDataBuildProducts: return "built products must be rebuilt"
        case .derivedDataOther: return "project build state is lost"
        case .derivedDataPackages: return "package checkouts must be re-fetched (network) and rebuilt"
        case .spmCache, .packageCache: return "packages must be downloaded again (network)"
        case .xctestResults: return "test result bundles (evidence, attachments) are lost"
        case .deviceSupport: return "re-copied from a device on next connection; needed to symbolicate device crash logs"
        case .simulatorDeviceData: return "contains user/test application data"
        case .simulatorCaches: return "contains the dyld shared cache; removing it raises simulator memory use"
        case .simulatorRuntimes: return "shared by every device of the runtime; multi-GB re-download"
        case .xcodeArchives: return "archives hold dSYMs needed for release crash symbolication"
        case .spmConfiguration: return "configuration and package collections"
        case .unknownDeveloperStorage: return "purpose not established"
        }
    }
}
