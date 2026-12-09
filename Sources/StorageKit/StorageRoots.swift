import Darwin
import Foundation
import SRMCore

/// A fixed, allowlisted developer storage location. Roots are compiled in; there is no way to add an
/// arbitrary user-supplied root (a separately designed authorization mechanism would be required).
public struct StorageRoot: Sendable, Hashable, Codable {
    public var id: String
    /// Path relative to the user's home directory. Roots never point outside `~/Library`.
    public var homeRelativePath: String
    public var category: StorageCategory
    public var ownership: StorageOwnership
    /// Path components below the root that form one aggregation group (devices: 1, DerivedData: 3).
    public var groupDepth: Int

    public init(id: String, homeRelativePath: String, category: StorageCategory, ownership: StorageOwnership,
                groupDepth: Int) {
        self.id = id
        self.homeRelativePath = homeRelativePath
        self.category = category
        self.ownership = ownership
        self.groupDepth = groupDepth
    }

    /// Display location, never containing the home directory.
    public var displayLocation: String { "~/" + homeRelativePath }

    public static let simulatorDevices = StorageRoot(id: "devices", homeRelativePath: "Library/Developer/CoreSimulator/Devices",
                                                     category: .simulatorDeviceData, ownership: .user, groupDepth: 1)
    public static let simulatorCaches = StorageRoot(id: "simulator-caches", homeRelativePath: "Library/Developer/CoreSimulator/Caches",
                                                    category: .simulatorCaches, ownership: .coreSimulator, groupDepth: 1)
    public static let simulatorTemp = StorageRoot(id: "simulator-temp", homeRelativePath: "Library/Developer/CoreSimulator/Temp",
                                                  category: .simulatorTemporary, ownership: .coreSimulator, groupDepth: 0)
    public static let simulatorLogs = StorageRoot(id: "simulator-logs", homeRelativePath: "Library/Logs/CoreSimulator",
                                                  category: .simulatorLogs, ownership: .coreSimulator, groupDepth: 1)
    public static let xctestDevices = StorageRoot(id: "xctest-devices", homeRelativePath: "Library/Developer/XCTestDevices",
                                                  category: .xctestDeviceClones, ownership: .xcode, groupDepth: 1)
    public static let previews = StorageRoot(id: "previews", homeRelativePath: "Library/Developer/Xcode/UserData/Previews",
                                             category: .previewDevices, ownership: .xcode, groupDepth: 1)
    public static let derivedData = StorageRoot(id: "derived-data", homeRelativePath: "Library/Developer/Xcode/DerivedData",
                                                category: .derivedDataOther, ownership: .xcode, groupDepth: 3)
    public static let archives = StorageRoot(id: "archives", homeRelativePath: "Library/Developer/Xcode/Archives",
                                             category: .xcodeArchives, ownership: .user, groupDepth: 1)
    public static let iosDeviceSupport = StorageRoot(id: "ios-device-support", homeRelativePath: "Library/Developer/Xcode/iOS DeviceSupport",
                                                     category: .deviceSupport, ownership: .xcode, groupDepth: 1)
    public static let watchosDeviceSupport = StorageRoot(id: "watchos-device-support", homeRelativePath: "Library/Developer/Xcode/watchOS DeviceSupport",
                                                         category: .deviceSupport, ownership: .xcode, groupDepth: 1)
    public static let tvosDeviceSupport = StorageRoot(id: "tvos-device-support", homeRelativePath: "Library/Developer/Xcode/tvOS DeviceSupport",
                                                      category: .deviceSupport, ownership: .xcode, groupDepth: 1)
    public static let visionosDeviceSupport = StorageRoot(id: "visionos-device-support", homeRelativePath: "Library/Developer/Xcode/visionOS DeviceSupport",
                                                          category: .deviceSupport, ownership: .xcode, groupDepth: 1)
    public static let xcodeCaches = StorageRoot(id: "xcode-caches", homeRelativePath: "Library/Caches/com.apple.dt.Xcode",
                                                category: .xcodeCaches, ownership: .xcode, groupDepth: 0)
    public static let xcodeProducts = StorageRoot(id: "xcode-products", homeRelativePath: "Library/Developer/Xcode/Products",
                                                  category: .unknownDeveloperStorage, ownership: .unknown, groupDepth: 0)
    public static let spmCache = StorageRoot(id: "spm-cache", homeRelativePath: "Library/Caches/org.swift.swiftpm",
                                             category: .spmCache, ownership: .swiftPM, groupDepth: 1)
    public static let spmConfiguration = StorageRoot(id: "spm-config", homeRelativePath: "Library/org.swift.swiftpm",
                                                     category: .spmConfiguration, ownership: .swiftPM, groupDepth: 0)

    /// Every allowlisted root, in a stable order.
    public static let all: [StorageRoot] = [
        simulatorDevices, simulatorCaches, simulatorTemp, simulatorLogs, xctestDevices, previews, derivedData,
        archives, iosDeviceSupport, watchosDeviceSupport, tvosDeviceSupport, visionosDeviceSupport, xcodeCaches,
        xcodeProducts, spmCache, spmConfiguration,
    ]

    /// CLI `--category` values map to the roots that can contain that category.
    public static func roots(for categories: Set<StorageCategory>) -> [StorageRoot] {
        guard !categories.isEmpty else { return all }
        return all.filter { root in
            if categories.contains(root.category) { return true }
            if root.id == derivedData.id {
                return !categories.isDisjoint(with: DerivedDataLayout.categories)
            }
            return false
        }
    }
}

/// Lightweight metadata about a root (no recursion).
public struct RootObservation: Sendable, Hashable, Codable {
    public var rootID: String
    public var location: String
    public var category: StorageCategory
    public var exists: Bool
    /// Immediate entry count (one `readdir` pass), nil when not listed (minimal level or error).
    public var entryCount: Int?
    public var lastModified: Date?
    /// Filesystem device of the root; used to detect roots on a different volume.
    public var device: Int32?
    public var problem: String?

    public init(rootID: String, location: String, category: StorageCategory, exists: Bool, entryCount: Int?,
                lastModified: Date?, device: Int32?, problem: String?) {
        self.rootID = rootID
        self.location = location
        self.category = category
        self.exists = exists
        self.entryCount = entryCount
        self.lastModified = lastModified
        self.device = device
        self.problem = problem
    }
}

/// Resolves allowlisted roots below one home directory and validates them. Never expands a root,
/// never follows a symbolic link and never accepts a path that is not exactly the expected canonical one.
public struct StorageRootResolver: Sendable {
    public let homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        // Canonicalize the home once (it may legitimately be reached through /System/Volumes/Data firmlinks).
        if let r = realpath(homeDirectory, nil) {
            self.homeDirectory = String(cString: r)
            free(r)
        } else {
            self.homeDirectory = homeDirectory
        }
    }

    public func path(for root: StorageRoot) -> String {
        homeDirectory + "/" + root.homeRelativePath
    }

    /// Returns the canonical path when the root exists as a real directory, otherwise a problem label.
    public func resolve(_ root: StorageRoot) -> Result<String, StorageRootProblem> {
        let expected = path(for: root)
        guard !root.homeRelativePath.hasPrefix("/"),
              !root.homeRelativePath.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            return .failure(.invalidRoot)
        }
        var st = stat()
        if lstat(expected, &st) != 0 {
            return .failure(errno == ENOENT ? .missing : .unreadable)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK { return .failure(.symbolicLink) }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return .failure(.notDirectory) }
        guard let r = realpath(expected, nil) else { return .failure(.unreadable) }
        defer { free(r) }
        return String(cString: r) == expected ? .success(expected) : .failure(.notCanonical)
    }

    /// Lightweight observation: `lstat` plus (when `listEntries`) one non-recursive directory read.
    public func observe(_ root: StorageRoot, listEntries: Bool) -> RootObservation {
        switch resolve(root) {
        case .failure(let problem):
            return RootObservation(rootID: root.id, location: root.displayLocation, category: root.category,
                                   exists: problem != .missing,
                                   entryCount: nil, lastModified: nil, device: nil,
                                   problem: problem == .missing ? nil : problem.rawValue)
        case .success(let path):
            var st = stat()
            _ = lstat(path, &st)
            let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
            var count: Int?
            var problem: String?
            if listEntries {
                switch Self.countEntries(path) {
                case .success(let c): count = c
                case .failure(let p): problem = p.rawValue
                }
            }
            return RootObservation(rootID: root.id, location: root.displayLocation, category: root.category,
                                   exists: true, entryCount: count, lastModified: modified, device: st.st_dev,
                                   problem: problem)
        }
    }

    /// Names of the immediate children of a resolved root (bounded; used for devices and DerivedData).
    public func childNames(of root: StorageRoot, limit: Int = 10_000) -> Result<[String], StorageRootProblem> {
        switch resolve(root) {
        case .failure(let p): return .failure(p)
        case .success(let path):
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
            guard fd >= 0, let dir = fdopendir(fd) else {
                if fd >= 0 { close(fd) }
                return .failure(.unreadable)
            }
            defer { closedir(dir) }
            var names: [String] = []
            while let e = readdir(dir) {
                let p = UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                    .assumingMemoryBound(to: CChar.self)
                let name = String(decoding: UnsafeRawBufferPointer(start: p, count: strlen(p)), as: UTF8.self)
                if name == "." || name == ".." { continue }
                names.append(name)
                if names.count >= limit { break }
            }
            return .success(names.sorted())
        }
    }

    static func countEntries(_ path: String) -> Result<Int, StorageRootProblem> {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | FileTreeScanner.oNoFollowAny)
        guard fd >= 0, let dir = fdopendir(fd) else {
            if fd >= 0 { close(fd) }
            return .failure(.unreadable)
        }
        defer { closedir(dir) }
        var n = 0
        while let e = readdir(dir) {
            let p = UnsafeMutableRawPointer(e).advanced(by: MemoryLayout<dirent>.offset(of: \dirent.d_name)!)
                .assumingMemoryBound(to: CChar.self)
            if p[0] == 0x2E && (p[1] == 0 || (p[1] == 0x2E && p[2] == 0)) { continue }
            n += 1
            if n >= 1_000_000 { break }
        }
        return .success(n)
    }
}

public enum StorageRootProblem: String, Error, Sendable, Hashable, Codable {
    case missing
    case symbolicLink = "symbolic_link"
    case notDirectory = "not_directory"
    case notCanonical = "not_canonical"
    case unreadable
    case invalidRoot = "invalid_root"
}
