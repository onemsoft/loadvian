import Darwin
import Foundation

/// The durable record of one cleanup operation (M10, D-245). It is evidence and history, not authority: whether something
/// is held is decided by the service's ledger alone.
public struct CleanupJournalRecord: Sendable, Hashable, Codable, Identifiable {
    public enum Phase: String, Sendable, Hashable, Codable {
        /// Approved and recorded; nothing was deleted.
        case prepared
        /// The deletion was about to start or runs. An absent folder was deleted by Loadvian.
        case removing
        case finished
    }

    public static let currentSchema = 1

    public var schema = currentSchema
    /// The service's reservation id, which also names the staging entry.
    public var id: String
    public var operation: CleanupOperation
    public var target: CleanupTarget
    /// DerivedData project folder name.
    public var directory: String
    public var label: String
    public var location: String
    public var planID: String
    public var approvalID: String
    public var surface: CleanupApprovalSurface
    public var identity: CleanupIdentity
    public var phase: Phase
    public var startedAt: Date
    public var updatedAt: Date
    public var result: CleanupItemResult?
    /// Something is left in staging. Cleared when a later operation removed it.
    public var hasLeftover: Bool
    /// Package cache: the private folder the tool runs in, recorded before it starts. It tells whether the tool still runs.
    public var toolFolder: String?

    public init(id: String, operation: CleanupOperation, target: CleanupTarget, directory: String, label: String, location: String,
                planID: String, approvalID: String, surface: CleanupApprovalSurface, identity: CleanupIdentity, startedAt: Date) {
        self.id = id
        self.operation = operation
        self.target = target
        self.directory = directory
        self.label = label
        self.location = location
        self.planID = planID
        self.approvalID = approvalID
        self.surface = surface
        self.identity = identity
        phase = .prepared
        self.startedAt = startedAt
        updatedAt = startedAt
        hasLeftover = false
    }

    /// The staging entry: a continued removal works on the entry of the first one.
    public var token: String {
        if case .buildLeftover(let first, _) = target { return first }
        return id
    }
}

public protocol CleanupJournal: Sendable {
    /// Durable when it returns.
    func save(_ record: CleanupJournalRecord) throws
    func load(_ id: String) -> CleanupJournalRecord?
    /// Newest first, and how many files could not be read.
    func all() -> (records: [CleanupJournalRecord], unreadable: Int)
    /// The list of approved entries of an operation (`BuildManifest`). Durable and read back when it returns.
    func saveManifest(_ data: Data, for id: String) throws
    func manifest(_ id: String) -> Data?
    /// Whether the storage budget allows `bytes` more. False when that cannot be determined.
    func hasRoom(for bytes: Int) -> Bool
    /// Keeps retention out while records are written (D-292). `create`: make the records folder when it is missing.
    func beginUse(create: Bool) -> CleanupJournalLock.Attempt
}

extension CleanupJournal {
    /// What a continuation of this operation is bound to: the recorded folder and the approved entries. Nothing is assumed
    /// when the list is missing or is not the approved one.
    public func original(_ id: String) -> Result<OriginalBuild, CleanupPathProblem> {
        guard let r = load(id), r.hasLeftover, case .buildProducts(_, _, let build, let root, let content, _) = r.identity else { return .failure(.identityChanged) }
        guard let data = manifest(id) else { return .failure(.manifestMissing) }
        guard let list = BuildManifest(data, digest: content.digest) else { return .failure(.manifestInvalid) }
        return .success(OriginalBuild(build: build, root: root, manifest: list))
    }
}

/// One 0600 file per operation, so that the app and the CLI never overwrite each other's records.
///
/// Nothing in this folder is removed automatically: recovery and `finish` depend on it (D-257). When the budget is used up, a
/// new cleanup is refused; the user can then remove what is not needed any more (`CleanupRetention.swift`, D-292).
public struct FileCleanupJournal: CleanupJournal {
    public static let maxFileBytes = 64 * 1024
    public static let defaultBudgetBytes = 512 * 1024 * 1024

    public let directory: URL
    public let budgetBytes: Int

    public init(directory: URL, budgetBytes: Int = defaultBudgetBytes) {
        self.directory = directory
        self.budgetBytes = budgetBytes
    }

    public init(homeDirectory: String, budgetBytes: Int = defaultBudgetBytes) {
        self.budgetBytes = budgetBytes
        directory = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Loadvian/cleanup", isDirectory: true)
    }

    public static func isValidID(_ id: String) -> Bool {
        id.hasPrefix("clr_") && id.utf8.count == 36 && id.dropFirst(4).allSatisfy { $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }
    }

    func url(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }

    public func save(_ record: CleanupJournalRecord) throws {
        guard Self.isValidID(record.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        let data = try e.encode(record)
        guard data.count <= Self.maxFileBytes else { throw CocoaError(.fileWriteUnknown) }
        try PrivateFile.write(data, to: url(record.id), durable: true)
    }

    public func load(_ id: String) -> CleanupJournalRecord? {
        guard Self.isValidID(id), let data = PrivateFile.read(url(id), maxBytes: Self.maxFileBytes) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let r = try? d.decode(CleanupJournalRecord.self, from: data), r.schema == CleanupJournalRecord.currentSchema, r.id == id else { return nil }
        return r
    }

    public func all() -> (records: [CleanupJournalRecord], unreadable: Int) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let ids = names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
        let records = ids.compactMap(load)
        return (records.sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }, ids.count - records.count)
    }

    func manifestURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".manifest") }

    public func saveManifest(_ data: Data, for id: String) throws {
        guard Self.isValidID(id), data.count <= BuildManifest.maxBytes else { throw CocoaError(.fileWriteUnknown) }
        try PrivateFile.write(data, to: manifestURL(id), durable: true)
        guard manifest(id) == data else { throw CocoaError(.fileWriteUnknown) }
    }

    public func manifest(_ id: String) -> Data? {
        Self.isValidID(id) ? PrivateFile.read(manifestURL(id), maxBytes: BuildManifest.maxBytes) : nil
    }

    public func beginUse(create: Bool) -> CleanupJournalLock.Attempt { CleanupJournalLock.attempt(directory, exclusive: false, create: create) }
    /// For retention only. `busy` while any process runs a cleanup or a recovery.
    public func beginRetention() -> CleanupJournalLock.Attempt { CleanupJournalLock.attempt(directory, exclusive: true, create: false) }

    public func hasRoom(for bytes: Int) -> Bool {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) } catch {
            // Not there yet: nothing is used.
            var st = stat()
            return lstat(directory.path, &st) != 0 && errno == ENOENT && bytes <= budgetBytes
        }
        var used = bytes
        for name in names {
            var st = stat()
            if lstat(directory.path + "/" + name, &st) != 0 {
                // A temporary file that was renamed meanwhile.
                if errno == ENOENT { continue }
                return false
            }
            used += max(Int(st.st_size), Int(st.st_blocks) * 512)
            if used > budgetBytes { return false }
        }
        return used <= budgetBytes
    }
}

/// The only home folder in which cleanup may run while the release gate is closed (D-243, D-290). Never the user's own home:
/// a separate folder that someone marked for this purpose.
public struct CleanupTestHome: Sendable, Hashable {
    public static let markerName = ".loadvian-cleanup-test-home"
    public let path: String

    public enum Problem: String, Error, Sendable, Hashable {
        case notAbsolute = "test_home_not_absolute"
        case unavailable = "test_home_unavailable"
        case userHome = "test_home_is_user_home"
        case notMarked = "test_home_not_marked"
    }

    public init(_ path: String, userHomes: [String] = CleanupTestHome.userHomes()) throws(Problem) {
        guard path.hasPrefix("/") else { throw .notAbsolute }
        guard let canonical = Self.canonical(path) else { throw .unavailable }
        var st = stat()
        guard lstat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { throw .unavailable }
        // Neither a user's home nor a folder that contains one.
        for home in userHomes.map({ Self.canonical($0) ?? $0 }) where canonical == "/" || home == canonical || home.hasPrefix(canonical + "/") {
            throw .userHome
        }
        var mark = stat()
        guard lstat(canonical + "/" + Self.markerName, &mark) == 0, (mark.st_mode & S_IFMT) == S_IFREG, mark.st_uid == getuid() else { throw .notMarked }
        self.path = canonical
    }

    public static func userHomes() -> [String] {
        var homes = [NSHomeDirectory()]
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir { homes.append(String(cString: dir)) }
        return homes
    }

    private static func canonical(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}

/// What is on disk now, compared with the record of a permanent removal (M10). Only reads names and identities.
public struct CleanupVerification: Sendable, Hashable, Codable {
    public enum Folder: String, Sendable, Hashable, Codable {
        case absent
        /// A build made a new folder since then.
        case rebuilt
        /// The approved folder is still there.
        case original
        case unknown
    }

    public var folder: Folder
    public var leftover: Bool?
    /// The disk agrees with the recorded result. Nil when it cannot be decided.
    public var consistent: Bool?

    public static func check(_ record: CleanupJournalRecord, resolver: StorageRootResolver) -> CleanupVerification {
        let approved: FileIdentity
        switch record.identity {
        case .buildProducts(_, _, let b, _, _, _), .buildLeftover(_, let b, _, _): approved = b
        case .directory(_, let d, _): approved = d
        case .simulator: return CleanupVerification(folder: .unknown, leftover: nil, consistent: nil)
        case .packageCache(let tool, _, let cache, _, let before, _):
            // The tool may keep the folder and fills it again at any time. Only the old contents contradict a deletion.
            var st = stat()
            let gone = lstat(resolver.homeDirectory + "/" + tool.relativePath, &st) != 0
            let folder: Folder = gone ? (errno == ENOENT ? .absent : .unknown) : StagingArea.identity(st) == cache ? .original : .rebuilt
            let consistent: Bool? = switch record.result?.outcome {
            case .deleted, .partiallyDeleted:
                folder == .absent ? true : (try? PackageCacheInspector.observe(tool, home: resolver.homeDirectory).get()).map { $0.content.digest != before.digest }
            case .refused, .failed, .cancelled: true
            default: nil
            }
            return CleanupVerification(folder: folder, leftover: false, consistent: consistent)
        }
        guard case .success(let root) = resolver.resolve(.derivedData) else {
            return CleanupVerification(folder: .unknown, leftover: nil, consistent: nil)
        }
        func identity(_ relative: String) -> (id: FileIdentity?, known: Bool) {
            var st = stat()
            if lstat(root + "/" + relative, &st) == 0 {
                return (FileIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino)), true)
            }
            return (nil, errno == ENOENT)
        }
        let now = identity(record.directory + "/" + BuildProductsLayout.directoryName)
        let removing = ".loadvian-cleanup/" + record.token + ".removing"
        let left = identity(removing)
        // Another folder in its place. Unknown while it is sealed.
        let inner: (id: FileIdentity?, known: Bool) = left.id != nil ? identity(removing + "/" + BuildProductsLayout.directoryName) : (nil, false)
        let foreign = inner.known && inner.id != approved
        let staged = identity(".loadvian-cleanup/" + record.token)
        let folder: Folder = !now.known ? .unknown : now.id == nil ? .absent : now.id == approved ? .original : .rebuilt
        let leftover: Bool? = left.known && staged.known ? left.id != nil || staged.id != nil : nil
        var consistent: Bool?
        if folder != .unknown, let leftover, record.phase == .finished, let outcome = record.result?.outcome {
            switch outcome {
            case .deleted: consistent = folder != .original && !leftover
            // Without a leftover a later operation removed the rest.
            // A continued removal leaves that to the record of the first one.
            case .partiallyDeleted: consistent = folder != .original && (leftover == record.hasLeftover || record.token != record.id)
            case .refused, .cancelled, .failed: consistent = record.token != record.id || !leftover
            case .preserved: consistent = leftover
            case .uncertain, .movedToTrash: consistent = nil
            }
            if foreign { consistent = false }
        }
        return CleanupVerification(folder: folder, leftover: leftover, consistent: consistent)
    }
}

extension CleanupCandidate {
    public static func leftoverPlanID(_ id: String) -> String { "plan-leftover-" + id }

    /// The rest of an interrupted removal as an item of its own: deleting it needs a new approval.
    public static func leftover(of record: CleanupJournalRecord, _ identity: CleanupIdentity, at: Date) -> CleanupCandidate? {
        guard record.hasLeftover, let content = identity.content else { return nil }
        return CleanupCandidate(
            target: .buildLeftover(operationID: record.id, directory: record.directory), category: .derivedDataBuildProducts,
            label: record.label, location: StorageRoot.derivedData.displayLocation + "/.loadvian-cleanup/" + record.id + ".removing",
            cleanupClass: .potentiallyEligible, operation: .deleteBuildProducts, blockers: [], reasons: [], risk: .low,
            allocatedBytes: content.allocatedBytes, reclaimableUpperBytes: content.allocatedBytes, recreationCosts: [], dataLoss: false,
            reversibility: .irreversible, measuredAt: at)
    }
}
