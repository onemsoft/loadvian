import CryptoKit
import Darwin
import Foundation

/// The exact tool build an operation is bound to (M9-R1, D-220): part of the preview the user approves, of the
/// recovery record and of every check before the tool runs.
public struct OptimizationToolIdentity: Sendable, Hashable, Codable {
    public var version: String
    public var executableSHA256: String
    /// SHA-256 of the exact `profiles --json` output: what the tool may change, and what it says about it.
    public var catalogSHA256: String

    public init(version: String, executableSHA256: String, catalogSHA256: String) {
        self.version = version
        self.executableSHA256 = executableSHA256
        self.catalogSHA256 = catalogSHA256
    }
}

/// Decides which SimSlim executable may run at all. Nothing is executed to find out what it is.
public protocol SimSlimVerifying: Sendable {
    /// The verified release the file at `path` is, or nil. Reads the file only.
    func identify(_ path: String) -> OptimizationToolIdentity?
    /// Path of Loadvian's private copy of `identity`, checked again now. When there is none it is made from
    /// `source`; nil when neither is exactly that release.
    func verifiedCopy(_ identity: OptimizationToolIdentity, source: String?) -> String?
    /// A verified release whose private copy still exists.
    func retained() -> OptimizationToolIdentity?
}

/// Allow-list of exact SimSlim builds plus a private copy that is the only file ever executed.
///
/// The installed file belongs to a package manager and can be replaced at any moment. Loadvian therefore reads it
/// through one descriptor, compares its SHA-256 with the reviewed release and keeps those very bytes in a folder only
/// the user can write to. A later update, removal or replacement of the installed file changes nothing for an approved
/// operation and does not strand a simulator that has to be restored. Not covered: another process of the same user
/// that deliberately rewrites Loadvian's own files between the last check and the start of the tool.
public struct SimSlimTrust: SimSlimVerifying {
    /// SimSlim 0.16.0, Homebrew bottle `arm64_sequoia` (bottle SHA-256 7608e888…84e6; the executable in the bottle has
    /// the digest below). A build that is not listed here is never executed.
    public static let releases = [
        OptimizationToolIdentity(version: "0.16.0",
                                 executableSHA256: "d999149eb23fffcaa41f706208c0e12671d1a2adf8ba9864a1f7e2e9b774c4dd",
                                 catalogSHA256: "2c1689fbce7abef4364d527433261cda703bcf84363708934b497fe86aaf58e5"),
    ]
    static let maxBytes = 64 * 1024 * 1024

    private let releases: [OptimizationToolIdentity]
    private let directory: String

    public init(releases: [OptimizationToolIdentity] = SimSlimTrust.releases, directory: String = SimSlimTrust.defaultDirectory()) {
        self.releases = releases
        self.directory = directory
    }

    /// `~/Library/Application Support/Loadvian/tools`.
    public static func defaultDirectory() -> String {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory() + "/Library/Application Support") + "/Loadvian/tools"
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func identify(_ path: String) -> OptimizationToolIdentity? { installed(path)?.identity }

    /// Package managers install a link: the resolved file is opened, and only its own bytes count.
    private func installed(_ path: String) -> (identity: OptimizationToolIdentity, data: Data)? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        guard let data = Self.read(String(cString: real), owners: [geteuid(), 0], forbiddenMode: 0o022) else { return nil }
        let digest = Self.sha256(data)
        return releases.first { $0.executableSHA256 == digest }.map { ($0, data) }
    }

    private func folder(_ i: OptimizationToolIdentity) -> String {
        directory + "/simslim-\(i.version)-\(i.executableSHA256.prefix(16))"
    }

    private func copyIsExact(_ i: OptimizationToolIdentity) -> Bool {
        Self.isPrivateDirectory(directory) && Self.isPrivateDirectory(folder(i))
            && Self.read(folder(i) + "/simslim", owners: [geteuid()], forbiddenMode: 0o277).map(Self.sha256) == i.executableSHA256
    }

    public func retained() -> OptimizationToolIdentity? { releases.first(where: copyIsExact) }

    public func verifiedCopy(_ identity: OptimizationToolIdentity, source: String?) -> String? {
        guard releases.contains(identity) else { return nil }
        let path = folder(identity) + "/simslim"
        if copyIsExact(identity) { return path }
        guard let source, let found = installed(source), found.identity == identity,
              Self.makePrivateDirectory(directory), Self.makePrivateDirectory(folder(identity)),
              Self.write(found.data, to: path), copyIsExact(identity) else { return nil }
        return path
    }

    // MARK: - Files

    private static func read(_ path: String, owners: [uid_t], forbiddenMode: mode_t) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, owners.contains(st.st_uid), st.st_mode & forbiddenMode == 0,
              st.st_mode & 0o100 != 0, st.st_size > 0, st.st_size <= maxBytes else { return nil }
        var data = Data(capacity: Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while data.count <= maxBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue } else { return nil } }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data.count <= maxBytes ? data : nil
    }

    private static func isPrivateDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == geteuid() && st.st_mode & 0o077 == 0
    }

    private static func makePrivateDirectory(_ path: String) -> Bool {
        if mkdir(path, 0o700) != 0, errno == ENOENT {
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return isPrivateDirectory(path)
    }

    /// Always a new file that is renamed into place: a running copy is never overwritten.
    private static func write(_ data: Data, to path: String) -> Bool {
        let temporary = path + "." + UUID().uuidString.lowercased()
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o500)
        guard fd >= 0 else { return false }
        let written = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue } else { return false } }
                offset += n
            }
            return fsync(fd) == 0
        }
        close(fd)
        guard written, rename(temporary, path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }
}
