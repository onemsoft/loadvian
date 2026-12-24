import Darwin
import Foundation
import SRMCore

// v1.4.0 M15-C (TD-3103, D-294): when a project was last used, read again at every step of a cleanup and never taken from an
// earlier storage scan. A scan only decides what is offered.

/// The use of one DerivedData project folder, read at one moment.
public struct ProjectActivity: Sendable, Hashable, Codable {
    /// Latest of Xcode's own `LastAccessedDate` and the newest change of anything in the project folder.
    public var lastUsed: Date?
    /// Xcode recorded a date. Without one a long pause is not proven.
    public var recordedByXcode: Bool
    /// Everything in the folder was read. Otherwise something newer could have been missed.
    public var complete: Bool

    public init(lastUsed: Date?, recordedByXcode: Bool, complete: Bool) {
        self.lastUsed = lastUsed
        self.recordedByXcode = recordedByXcode
        self.complete = complete
    }

    /// Used this recently, a project is never cleaned, whoever approves it. Same window as `ProtectionContext`.
    public static let activeWindow: TimeInterval = 3_600

    /// A date in the future counts as now.
    public static func isActive(_ lastUsed: Date?, at now: Date) -> Bool {
        lastUsed.map { now.timeIntervalSince($0) < activeWindow } ?? false
    }

    public func use(at now: Date) -> ProjectUse {
        ProjectUse.assess(lastAccessed: recordedByXcode ? lastUsed : nil, modified: [lastUsed], complete: complete, at: now).use
    }

    /// Why a project may not be cleaned now; nil when nothing speaks against it.
    /// - Parameter approved: what the user saw when approving. Any use since then needs a new approval.
    public static func problem(_ current: ProjectActivity?, approved: ProjectActivity?, at now: Date) -> ProjectActivityProblem? {
        guard let current, current.complete, current.lastUsed != nil else { return .unknown }
        if isActive(current.lastUsed, at: now) { return .active }
        return current == approved ? nil : .changed
    }
}

public enum ProjectActivityProblem: String, Error, Sendable, Hashable, Codable, CaseIterable {
    /// Used within the last hour.
    case active = "project_active"
    /// Used since the user looked at it.
    case changed = "project_used_since_review"
    /// Could not be established completely; never taken as unused.
    case unknown = "project_use_unknown"
}

/// Reads the use of one project folder: `info.plist` and the change times of its entries. No file contents.
public enum ProjectActivityProbe {
    static let budget = ScanBudget(maxDurationSeconds: 60, maxEntries: 2_000_000, measurePrivateSize: false)

    public static func observe(_ directory: String, resolver: StorageRootResolver,
                               shouldStop: () -> ScanStopReason? = { nil }) -> ProjectActivity? {
        guard case .success(.directory(let path, let identity, _)) = DerivedDataPathGuard.observe(directory, resolver: resolver) else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0, UInt64(st.st_ino) == identity.inode else { return nil }
        let clock = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
        let scan = FileTreeScanner().scan(rootID: StorageRoot.derivedData.id, rootPath: path, groupDepth: 0, budget: budget,
                                          startNanoseconds: clock(), monotonicNanoseconds: clock, shouldStop: shouldStop)
        let accessed = DerivedDataAttributor.readFacts(rootPath: (path as NSString).deletingLastPathComponent, directoryName: directory)?.lastAccessed
        let own = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        let newest = scan.groups.values.compactMap(\.newestModification).max().map { Date(timeIntervalSince1970: $0) }
        return ProjectActivity(lastUsed: [own, newest, accessed].compactMap { $0 }.max(), recordedByXcode: accessed != nil, complete: scan.isComplete)
    }
}
