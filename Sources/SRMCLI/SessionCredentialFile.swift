import Darwin
import Foundation

/// Private credential file for detached CLI sessions (Phase 04-A, F-07, Q-030).
///
/// - Created exclusively (`O_CREAT|O_EXCL|O_NOFOLLOW`) with mode 0600; an existing file is never
///   overwritten and a symlink is never followed.
/// - The parent directory must be owned by the current user and not writable by group or others.
/// - On read the file must be a regular file owned by the current user with no group/other access,
///   at most 4 KiB.
/// - The token is never printed, logged or passed on a command line or in the environment.
///
/// This reduces accidental exposure (terminal scrollback, CI logs, `ps`). It is not isolation from
/// hostile processes of the same macOS user, which can read the file like any other user file.
enum SessionCredentialFile {
    struct Contents: Codable, Equatable {
        var version = 1
        var sessionId: String
        var token: String

        init(sessionId: String, token: String) {
            self.sessionId = sessionId
            self.token = token
        }
    }

    enum Failure: Error, Equatable {
        case missing
        case unsafe(String)
        case io(String)

        var message: String {
            switch self {
            case .missing: "session file does not exist"
            case .unsafe(let m), .io(let m): m
            }
        }
    }

    static let maxBytes = 4_096

    static func checkParent(_ path: String) -> Failure? {
        let dir = (path as NSString).deletingLastPathComponent
        var st = stat()
        guard lstat(dir, &st) == 0 else { return .unsafe("session file directory is missing") }
        guard st.st_mode & S_IFMT == S_IFDIR else { return .unsafe("session file directory is not a plain directory") }
        guard st.st_uid == geteuid(), st.st_mode & 0o022 == 0 else {
            return .unsafe("session file directory must be owned by you and not group/other writable")
        }
        return nil
    }

    static func create(path: String, _ contents: Contents) -> Result<Void, Failure> {
        guard path.hasPrefix("/") else { return .failure(.unsafe("session file must be an absolute path")) }
        if let f = checkParent(path) { return .failure(f) }
        guard let data = try? JSONEncoder().encode(contents) else { return .failure(.io("could not encode session file")) }
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            return .failure(errno == EEXIST ? .unsafe("session file already exists") : .io("could not create session file"))
        }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        guard written == data.count, fsync(fd) == 0 else { return .failure(.io("could not write session file")) }
        return .success(())
    }

    static func read(path: String) -> Result<Contents, Failure> {
        guard path.hasPrefix("/") else { return .failure(.unsafe("session file must be an absolute path")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return .failure(.missing) }
            return .failure(.unsafe("session file cannot be opened safely"))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o077 == 0,
              st.st_size <= maxBytes else {
            return .failure(.unsafe("session file must be a private (0600) regular file owned by you"))
        }
        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, maxBytes) }
        guard n > 0, let contents = try? JSONDecoder().decode(Contents.self, from: Data(buffer.prefix(n))),
              contents.version == 1 else {
            return .failure(.io("session file is not readable"))
        }
        return .success(contents)
    }
}
