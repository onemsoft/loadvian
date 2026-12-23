import Darwin
import Foundation

// Retention of cleanup records (TD-M10-02, D-292). Only the user starts it. A list of approved entries is large and holds file
// names; a record is small and is the history. What cannot be shown to be unneeded stays.

/// `flock` on the records folder. Everyone who writes records holds it shared for the whole operation; retention needs it
/// exclusively, so it never runs next to a cleanup or a recovery of any process. It ends with the process.
public final class CleanupJournalLock: Sendable {
    public enum Attempt: Sendable {
        case held(CleanupJournalLock)
        case busy
        /// There is no records folder, or it cannot be locked.
        case unavailable
    }

    public static let fileName = ".lock"
    private let fd: Int32
    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func attempt(_ directory: URL, exclusive: Bool, create: Bool) -> Attempt {
        if create {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // The file is never removed: a second one would be a second lock.
        let fd = open(directory.path + "/" + fileName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            let e = errno
            close(fd)
            return e == EWOULDBLOCK ? .busy : .unavailable
        }
        return .held(CleanupJournalLock(fd: fd))
    }
}

/// What retention may remove.
public struct CleanupRetentionPlan: Sendable, Hashable, Codable {
    public enum Scope: String, Sendable, Hashable, Codable {
        /// The lists of file names. The history stays complete.
        case lists
        /// The records as well.
        case history
    }

    public struct Item: Sendable, Hashable, Codable, Identifiable {
        public var id: String
        public var list: Bool
        public var record: Bool
    }

    public var scope: Scope
    public var items: [Item]
    /// Size on disk of the files of `items`.
    public var bytes: UInt64
    /// Finished operations that stay, because something may still need them.
    public var kept: Int

    public var lists: Int { items.filter(\.list).count }
    public var records: Int { items.filter(\.record).count }
}

public struct CleanupRetentionResult: Sendable, Hashable, Codable {
    public var lists = 0
    public var records = 0
    public var bytes: UInt64 = 0
    /// Files that could not be removed.
    public var failed = 0

    public init() {}
}

public enum CleanupRetentionProblem: String, Error, Sendable, Hashable, Codable {
    /// A cleanup or a recovery is running.
    case busy = "journal_busy"
    case unavailable = "journal_unavailable"
    /// An unreadable record could refer to any other one.
    case unreadableRecords = "records_unreadable"
    /// The service did not say what it holds.
    case holdsUnknown = "holds_unknown"
}

extension FileCleanupJournal {
    /// - Parameter heldFolders: the project folders of every operation the service lists.
    ///
    /// Everything of a project folder stays while an operation on that folder is held or unfinished: that covers a continued
    /// removal, which needs the record and the list of the first one.
    public func retentionPlan(_ scope: CleanupRetentionPlan.Scope, heldFolders: Set<String>,
                              resolver: StorageRootResolver) -> Result<CleanupRetentionPlan, CleanupRetentionProblem> {
        let all = all()
        guard all.unreadable == 0 else { return .failure(.unreadableRecords) }
        let open = heldFolders.union(all.records.filter { $0.phase != .finished }.map(\.directory))
        guard case .success(let root) = resolver.resolve(.derivedData) else {
            return .success(CleanupRetentionPlan(scope: scope, items: [], bytes: 0, kept: all.records.count))
        }
        var plan = CleanupRetentionPlan(scope: scope, items: [], bytes: 0, kept: 0)
        for r in all.records {
            guard !open.contains(r.directory), Self.isSettled(r), Self.nothingStaged(r.token, root: root) else {
                plan.kept += 1
                continue
            }
            let list = size(manifestURL(r.id))
            let item = CleanupRetentionPlan.Item(id: r.id, list: list != nil, record: scope == .history)
            guard item.list || item.record else { continue }
            plan.items.append(item)
            plan.bytes += (list ?? 0) + (item.record ? size(url(r.id)) ?? 0 : 0)
        }
        return .success(plan)
    }

    /// The outcome is known and nothing is left of it.
    static func isSettled(_ r: CleanupJournalRecord) -> Bool {
        guard r.phase == .finished, !r.hasLeftover, let outcome = r.result?.outcome else { return false }
        return ![.uncertain, .preserved].contains(outcome)
    }

    private static func nothingStaged(_ token: String, root: String) -> Bool {
        [token, token + BuildProductsRemover.removingSuffix].allSatisfy {
            var st = stat()
            return lstat(root + "/" + StagingArea.name + "/" + $0, &st) != 0 && errno == ENOENT
        }
    }

    /// Removes what the user saw in `approved` and what is still removable now. The caller holds the exclusive lock and asked
    /// the service again after taking it.
    public func prune(_ approved: CleanupRetentionPlan, heldFolders: Set<String>, resolver: StorageRootResolver,
                      under lock: CleanupJournalLock) -> Result<CleanupRetentionResult, CleanupRetentionProblem> {
        prune(approved, heldFolders: heldFolders, resolver: resolver, under: lock, proceed: { _ in true })
    }

    /// `proceed` is asked before every removal; false ends there, as a crash would (tests).
    func prune(_ approved: CleanupRetentionPlan, heldFolders: Set<String>, resolver: StorageRootResolver, under lock: CleanupJournalLock,
               proceed: (URL) -> Bool) -> Result<CleanupRetentionResult, CleanupRetentionProblem> {
        defer { withExtendedLifetime(lock) {} }
        return retentionPlan(approved.scope, heldFolders: heldFolders, resolver: resolver).map { now in
            var result = CleanupRetentionResult()
            func remove(_ file: URL) -> Bool? {
                guard proceed(file) else { return nil }
                let bytes = size(file) ?? 0
                guard PrivateFile.remove(file) else {
                    result.failed += 1
                    return false
                }
                result.bytes += bytes
                return true
            }
            let current = Dictionary(now.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for item in approved.items {
                guard let c = current[item.id] else { continue }
                // The list goes first: a list without a record would never be found again.
                if item.list, c.list {
                    guard let gone = remove(manifestURL(item.id)) else { return result }
                    guard gone else { continue }
                    result.lists += 1
                }
                if item.record, c.record, size(manifestURL(item.id)) == nil {
                    guard let gone = remove(url(item.id)) else { return result }
                    if gone { result.records += 1 }
                }
            }
            // Nobody writes while the lock is held, so a temporary file is what an interrupted process left.
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where name.hasPrefix(".clr_") && name.hasSuffix(".tmp") {
                guard remove(directory.appendingPathComponent(name)) != nil else { return result }
            }
            return result
        }
    }

    /// Size on disk; nil when there is no such file.
    private func size(_ file: URL) -> UInt64? {
        var st = stat()
        return lstat(file.path, &st) == 0 ? UInt64(max(st.st_blocks, 0)) * 512 : nil
    }
}
