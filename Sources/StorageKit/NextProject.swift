import Darwin
import Foundation

/// How a running Next.js is kept apart from the removal of its `.next` (TD-4022, D-436).
///
/// `next build` and `next dev` of version 16 hold `flock` on `.next/lock` and `.next/dev/lock` as long as they run and delete the
/// file when they end (seen with the real library of 16.4). Loadvian never makes such a file. It moves `.next` away with one
/// atomic rename and looks for the locks afterwards, inside the moved folder:
/// - a build that took its lock before the move holds a file in the moved folder: found, and the folder goes back;
/// - a build that takes its lock after the move makes a new `.next` of its own, and the moved one is not its folder.
///
/// `next start` and servers written by hand take no lock. They are found as running programs, also after the move.
struct NextProject: Sendable {
    /// A stable code when a Next.js server may use this project, or that cannot be told.
    let running: @Sendable (_ project: String) -> String?

    static let live = NextProject { NextProcesses(calls: .live).problem($0) }

    static let locks = ["lock", "dev/lock"]

    /// Descriptors of the lock files that exist, each locked here. Released with the object.
    final class Held {
        fileprivate var fds: [Int32] = []
        deinit { fds.forEach { close($0) } }
    }

    static func take(_ folder: Int32) -> Result<AnyObject?, BuildProductsRemover.Refusal> {
        let held = Held()
        for name in locks {
            let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                // Without the file nobody holds it.
                if errno == ENOENT { continue }
                return .failure(.init(code: "interlock_unavailable"))
            }
            held.fds.append(fd)
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return .failure(.init(code: "interlock_unavailable")) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return .failure(.init(code: errno == EWOULDBLOCK ? "build_lock_busy" : "interlock_unavailable")) }
        }
        return .success(held)
    }

    /// The Next.js that this project runs is one that takes the locks: the installed copy has the code for it in build and
    /// development, its native library is there (without it no lock is taken), and the project does not switch it off.
    static func takesLocks(_ project: String) -> Bool {
        var up = project
        while up.count > 1, access(up + "/node_modules/next/package.json", F_OK) != 0 { up = (up as NSString).deletingLastPathComponent }
        guard up.count > 1, let r = realpath(up + "/node_modules/next", nil) else { return false }
        let next = String(cString: r)
        free(r)
        func file(_ p: String, has text: String) -> Bool {
            PrivateFile.read(URL(fileURLWithPath: p), maxBytes: 8 * 1_048_576).map { $0.range(of: Data(text.utf8)) != nil } ?? false
        }
        guard file(next + "/dist/build/lockfile.js", has: "lockfileTryAcquireSync"), file(next + "/dist/server/config-shared.js", has: "lockDistDir: true"),
              file(next + "/dist/build/index.js", has: "acquireWithRetriesOrExit"), file(next + "/dist/server/lib/router-utils/setup-dev-bundler.js", has: "acquireWithRetriesOrExit") else { return false }
        let modules = (next as NSString).deletingLastPathComponent
        guard ["arm64", "x64"].contains(where: { access("\(modules)/@next/swc-darwin-\($0)/next-swc.darwin-\($0).node", R_OK) == 0 }) else { return false }
        for ext in ["js", "mjs", "cjs", "ts", "mts", "cts"] {
            let config = project + "/next.config." + ext
            var st = stat()
            if lstat(config, &st) != 0, errno == ENOENT { continue }
            guard let text = PrivateFile.read(URL(fileURLWithPath: config), maxBytes: 1_048_576), text.range(of: Data("lockDistDir".utf8)) == nil else { return false }
        }
        return true
    }
}

/// Programs of this user that may run Next.js. Arguments are compared and dropped; the environment behind them is never read.
public struct NextProcesses {
    let calls: ProcessCalls
    var home = NSHomeDirectory()
    var arguments: (pid_t) -> [String]? = NextProcesses.arguments
    /// The path a program was started with, as the kernel keeps it.
    var started: (pid_t) -> String? = NextProcesses.started

    static let unknown = "use_unknown"
    static let running = "next_running"

    func problem(_ project: String) -> String? {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let size = pids.count * MemoryLayout<pid_t>.stride
        let bytes = Int(pids.withUnsafeMutableBytes { calls.pids($0.baseAddress!, Int32(size)) })
        guard bytes > 0, bytes < size else { return Self.unknown }
        for pid in pids.prefix(bytes / MemoryLayout<pid_t>.stride) where pid > 0 && pid != getpid() {
            // A program that is starting or ending is often unreadable for a moment.
            var code: String?
            for attempt in 0..<4 {
                if attempt > 0 { usleep(15_000) }
                code = look(pid, project)
                if code != Self.unknown { break }
            }
            if let code { return code }
        }
        return nil
    }

    private func look(_ pid: pid_t, _ project: String) -> String? {
        var b = proc_bsdinfo()
        errno = 0
        // The argument 1 asks for zombies too.
        let n = withUnsafeMutableBytes(of: &b) { calls.info(pid, PROC_PIDTBSDINFO, 1, $0.baseAddress!, Int32($0.count)) }
        guard n == MemoryLayout<proc_bsdinfo>.size else { return errno == ESRCH ? nil : Self.unknown }
        if b.pbi_status == UInt32(SZOMB) { return nil }
        // A program whose file was replaced by an update while it runs has no path any more, often for days.
        guard let program = calls.program(pid) ?? started(pid) else { return Self.unknown }
        if program.hasPrefix("/System/") || program.hasPrefix("/usr/libexec/") || program.hasPrefix("/usr/sbin/") { return nil }
        let name = (program as NSString).lastPathComponent.lowercased()
        let runtime = ["node", "bun", "deno"].contains(where: name.hasPrefix)
        guard let args = arguments(pid) else { return Self.unknown }
        // Next.js writes its own name over the arguments: "next-server (v16.4.6)".
        // A path into its files, not the text of a script that mentions one.
        func isPath(_ a: String) -> Bool { ["/", ".", "node_modules/", "file:"].contains(where: a.hasPrefix) && !a.contains("\n") }
        if args.contains(where: { $0.contains("/next/dist/") && isPath($0) || $0.hasPrefix("next-server") || $0.hasPrefix("next-build") }) { return Self.running }
        guard runtime else { return nil }
        if args.contains(where: { ($0 as NSString).lastPathComponent == "next" || $0 == project || $0.contains(project + "/") }) { return Self.running }
        // Every argument can name the project another way: relative to the program's folder, or through a symbolic link (TD-4029).
        let real = Self.real(project) ?? project
        var v = proc_vnodepathinfo()
        let m = withUnsafeMutableBytes(of: &v) { calls.info(pid, PROC_PIDVNODEPATHINFO, 0, $0.baseAddress!, Int32($0.count)) }
        guard m == MemoryLayout<proc_vnodepathinfo>.size else { return Self.unknown }
        let cwd = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        for a in args.dropFirst() where a.count < Int(PATH_MAX) && !a.contains("\n") {
            // `--dir=web`, `file:///x/web`
            for part in [a, a.firstIndex(of: "=").map { String(a[a.index(after: $0)...]) }] {
                guard var p = part, !p.isEmpty, !p.hasPrefix("-") else { continue }
                if p.hasPrefix("file://") { p = URL(string: p)?.path ?? p }
                guard let r = Self.real(p.hasPrefix("/") ? p : cwd + "/" + p) else { continue }
                if r == real || r.hasPrefix(real + "/") { return Self.running }
            }
        }
        // Started in a folder around the project, such as the root of a monorepo. The home folder and what is above it say nothing.
        return cwd == project || cwd.hasPrefix(real + "/") || cwd == real || project.hasPrefix(cwd + "/") && cwd != home && !home.hasPrefix(cwd + "/") && cwd.count > 1 ? Self.running : nil
    }

    /// Nil when nothing is there: such an argument is no path.
    static func real(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// Whether a program of this user has this word in its arguments, such as a command that names one simulator. Nil: not known.
    public static func anyMentions(_ word: String) -> Bool? {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let size = pids.count * MemoryLayout<pid_t>.stride
        let bytes = Int(pids.withUnsafeMutableBytes { ProcessCalls.live.pids($0.baseAddress!, Int32(size)) })
        guard bytes > 0, bytes < size else { return nil }
        return pids.prefix(bytes / MemoryLayout<pid_t>.stride).contains { pid in
            pid > 0 && pid != getpid() && arguments(pid)?.contains { $0.caseInsensitiveCompare(word) == .orderedSame } == true
        }
    }

    /// `KERN_PROCARGS2`: the number of arguments, the path of the program, zeros, the arguments, then the environment.
    static func arguments(_ pid: pid_t) -> [String]? { raw(pid).flatMap(parse) }

    static func started(_ pid: pid_t) -> String? {
        raw(pid).flatMap { b in
            let p = String(decoding: b.dropFirst(4).prefix { $0 != 0 }, as: UTF8.self)
            return p.hasPrefix("/") ? p : nil
        }
    }

    private static func raw(_ pid: pid_t) -> [UInt8]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 4 * 1_048_576 else { return nil }
        var b = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &b, &size, nil, 0) == 0, size > 4 else { return nil }
        return Array(b.prefix(size))
    }

    static func parse(_ b: [UInt8]) -> [String]? {
        guard b.count > 4 else { return nil }
        let count = Int(b.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard count >= 0, count < 65_536 else { return nil }
        var i = 4
        while i < b.count, b[i] != 0 { i += 1 }
        while i < b.count, b[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < count {
            guard i < b.count else { return nil }
            let start = i
            while i < b.count, b[i] != 0 { i += 1 }
            out.append(String(decoding: b[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }
}
