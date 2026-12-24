import Darwin
import Foundation
import IPCKit

/// Keeps the user's own Loadvian service away while a trial folder is cleaned (D-297). The trial uses an isolated service,
/// which cannot know the leases, reservations, running and queued builds of the installed one. Instead of guessing, a trial
/// runs only while there is no installed service at all: this holds the service's own single-instance lock, so none can start
/// until the trial has ended. Builds and their queue live in the memory of that service, so without it there are none; an
/// `xcodebuild` that outlived it is found by the process check and by the lock on the build database.
///
/// The lock file is opened for reading and never created, written or replaced. The kernel gives the lock back with the process.
public final class ProductionStandstill: Sendable {
    public enum Problem: String, Error, Sendable, Hashable {
        case running = "production_service_running"
        /// No lock file, not a private file, or not readable: whether a service runs cannot be proven.
        case unknown = "production_service_unknown"
    }

    private let fd: Int32
    private let path: String

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    deinit { close(fd) }

    public static func acquire(stateDirectory: String = SRMPaths.defaultStateDirectory(), socketPath: String = SRMPaths.defaultSocketPath(),
                               legacyRunning: () -> Bool = { LegacyAuthorityProbe.runningLegacyDaemon() != nil }) -> Result<ProductionStandstill, Problem> {
        let path = stateDirectory + "/" + SRMPaths.lockFileName
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return .failure(.unknown) }
        let held = ProductionStandstill(fd: fd, path: path)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o077 == 0, st.st_nlink == 1 else {
            return .failure(.unknown)
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return .failure(errno == EWOULDBLOCK ? .running : .unknown) }
        // Something that answers on the socket without holding the lock is not explained: treat it as a service.
        if let s = try? UnixSocket.connect(path: socketPath) {
            close(s)
            return .failure(.running)
        }
        guard !legacyRunning() else { return .failure(.running) }
        return held.isCurrent ? .success(held) : .failure(.unknown)
    }

    /// The file under the service's lock path is still the locked one.
    public var isCurrent: Bool {
        var mine = stat()
        var there = stat()
        return fstat(fd, &mine) == 0 && lstat(path, &there) == 0 && mine.st_dev == there.st_dev && mine.st_ino == there.st_ino
    }
}
