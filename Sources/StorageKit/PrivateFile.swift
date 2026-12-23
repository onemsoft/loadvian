import Darwin
import Foundation

/// Small private metadata files (cleanup history, scan cache; M7-B.2 Low, D-159).
///
/// - Reads go through one descriptor (`O_NOFOLLOW`, regular file only) and stop after `maxBytes + 1`
///   bytes: a larger file is ignored, whatever its size was when it was checked.
/// - Writes create a new temporary file with mode 0600 from the start (`O_CREAT | O_EXCL`), verify the mode,
///   write, and rename it over the destination. A failure removes the temporary file and is reported.
public enum PrivateFile {
    public enum WriteError: Error, Equatable {
        case directory(Int32)
        case create(Int32)
        case permissions
        case write(Int32)
        case rename(Int32)
    }

    public static func read(_ url: URL, maxBytes: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= maxBytes {
            let want = min(buffer.count, maxBytes + 1 - data.count)
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, want) }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data.count <= maxBytes ? data : nil
    }

    /// - Parameter durable: the content and its name are on the disk itself when this returns (M9-R1): a power loss
    ///   right afterwards cannot take the file back.
    public static func write(_ data: Data, to url: URL, durable: Bool = false) throws(WriteError) {
        let dir = url.deletingLastPathComponent().path
        if mkdir(dir, 0o700) != 0, errno != EEXIST {
            do {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                throw .directory(errno)
            }
        }
        let tmp = dir + "/." + url.lastPathComponent + "." + UUID().uuidString.lowercased() + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw .create(errno) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & 0o077) == 0 else {
            close(fd)
            unlink(tmp)
            throw .permissions
        }
        var offset = 0
        let failure: Int32? = data.withUnsafeBytes { raw -> Int32? in
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                offset += n
            }
            return durable && fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 ? errno : nil
        }
        close(fd)
        if let failure {
            unlink(tmp)
            throw .write(failure)
        }
        guard rename(tmp, url.path) == 0 else {
            let e = errno
            unlink(tmp)
            throw .rename(e)
        }
        if durable, let e = syncDirectory(dir) { throw .write(e) }
    }

    /// Removes a file durably; true when it is gone.
    public static func remove(_ url: URL) -> Bool {
        guard unlink(url.path) == 0 else { return errno == ENOENT }
        return syncDirectory(url.deletingLastPathComponent().path) == nil
    }

    private static func syncDirectory(_ path: String) -> Int32? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 ? nil : errno
    }
}
