import Darwin
import Foundation

/// Whether any process of this user uses something below a folder.
public enum OpenUse: Sendable, Hashable {
    /// Every process was read to the end and none uses it.
    case none
    case inUse
    /// Something could not be read to the end: treated as in use.
    case unknown
}

/// Open files, working directories, executables and mapped files of this user's processes, compared with path prefixes.
/// Paths are compared and dropped; nothing is stored or shown. Processes of other users cannot be read without elevated
/// rights and are not covered (`docs/storage-safety.md`).
///
/// Two questions with two answers (D-413):
/// - `scan` decides about a deletion. It uses only calls of the macOS SDK and says `none` only after a complete pass.
/// - `used` labels projects in the read-only discovery. It may take a shortcut; no deletion is ever based on it.
public enum OpenHandleScanner {
    public static func scan(under prefix: String) -> OpenUse { verify(prefix, .live) }

    /// Whole passes at most (M21, TD-4018). Programs that start and end while a pass runs can leave it without an answer.
    static let maxAttempts = 4

    /// Each attempt starts from nothing: what an incomplete pass did read is never added to the next one. Only one complete
    /// pass says `none`; `inUse` from any pass is final; after the last attempt the answer stays `unknown`.
    static func verify(_ prefix: String, _ calls: ProcessCalls, attempts: Int = maxAttempts, pause: (Int) -> Void = { usleep(UInt32($0) * 100_000) }) -> OpenUse {
        let needle = Array(prefix.utf8)
        for n in 1...max(attempts, 1) {
            if n > 1 { pause(n - 1) }
            let r = ProcessPass(calls: calls, shortcut: false) { below($0, needle) }.run()
            if r != .unknown { return r }
        }
        return .unknown
    }

    /// Discovery only: which of the folders are in use, in one pass over the processes; nil when that is not completely known.
    public static func used(_ folders: [String]) -> Set<String>? { used(folders, .live, shortcut: shortcutWorks) }

    static func used(_ folders: [String], _ calls: ProcessCalls, shortcut: Bool) -> Set<String>? {
        let needles = folders.map { ($0, Array($0.utf8)) }
        var out: Set<String> = []
        let r = ProcessPass(calls: calls, shortcut: shortcut) { path in
            for (f, n) in needles where below(path, n) { out.insert(f) }
            return false
        }.run()
        return r == .none ? out : nil
    }

    private static func below(_ raw: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard raw.count > needle.count, raw.prefix(needle.count).elementsEqual(needle) else { return false }
        return raw[needle.count] == 0 || raw[needle.count] == UInt8(ascii: "/")
    }

    /// Checked once per run of the program: on Loadvian itself the shortcut must name every file that the SDK's call names.
    /// Otherwise, such as on a system without it, discovery reads every region as well.
    static let shortcutWorks: Bool = {
        // Another thread may map a file in between: a second look settles that, and doubt means the slow way.
        for _ in 0..<2 {
            let all = mappedFiles(getpid(), flavor: PROC_PIDREGIONPATHINFO)
            if !all.isEmpty, mappedFiles(getpid(), flavor: ProcessPass.fileRegions).isSuperset(of: all) { return true }
        }
        return false
    }()

    static func mappedFiles(_ pid: pid_t, flavor: Int32) -> Set<String> {
        var out: Set<String> = []
        _ = ProcessPass(calls: .live, shortcut: false) { raw in
            out.insert(String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self))
            return false
        }.regions(pid, flavor: flavor, from: 0)
        return out
    }
}

/// The kernel calls of a pass. Each returns the number of bytes written; 0 or less means `errno` says why. Replaced in tests.
struct ProcessCalls: Sendable {
    var pids: @Sendable (UnsafeMutableRawPointer, Int32) -> Int32
    /// Process, flavor, argument, buffer, size: `proc_pidinfo`.
    var info: @Sendable (pid_t, Int32, UInt64, UnsafeMutableRawPointer?, Int32) -> Int32
    /// Process, descriptor, buffer, size: `proc_pidfdinfo` with `PROC_PIDFDVNODEPATHINFO`.
    var descriptor: @Sendable (pid_t, Int32, UnsafeMutableRawPointer, Int32) -> Int32
    /// Path of the program; nil when it cannot be read.
    var program: @Sendable (pid_t) -> String?
    /// Process, descriptor: whether the kernel says that the descriptor belongs to no file any more (`PROC_PIDFDVNODEINFO`).
    var isRevoked: @Sendable (pid_t, Int32) -> Bool = { pid, fd in
        var info = vnode_fdinfo()
        errno = 0
        return proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEINFO, &info, Int32(MemoryLayout<vnode_fdinfo>.size)) <= 0 && errno == ENOENT
    }

    static let live = ProcessCalls(
        pids: { proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0, $1) },
        info: { proc_pidinfo($0, $1, $2, $3, $4) },
        descriptor: { proc_pidfdinfo($0, $1, PROC_PIDFDVNODEPATHINFO, $2, $3) },
        program: { pid in
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return n > 0 ? String(decoding: buffer.prefix(Int(n)), as: UTF8.self) : nil
        })
}

/// One complete look at the processes of this user.
struct ProcessPass {
    /// `PROC_PIDREGIONPATHINFO2`: like `PROC_PIDREGIONPATHINFO`, but the kernel skips regions without a file, which are about 99 of
    /// 100 (D-411). It is not in the SDK, and it ends with the same error at the end of the list and at a file it cannot
    /// resolve. So it can only say "in use" early; "not in use" always comes from the SDK's call.
    static let fileRegions: Int32 = 22
    static let maxRounds = 12

    let calls: ProcessCalls
    let shortcut: Bool
    /// Gets each path as a C string; true ends the pass.
    let match: (UnsafeRawBufferPointer) -> Bool

    /// The process behind a number. Another start time is another process; another name is another program in it (`exec`).
    struct Identity: Equatable {
        var seconds: UInt64
        var microseconds: UInt64
        var name: [UInt8]
    }

    private enum Presence {
        case running(Identity)
        /// Gone, or a zombie, which has neither files nor memory.
        case ended
        case unknown
    }

    enum Reading: Equatable {
        case nothing, found
        /// The kernel says the process is gone. Believed only when its identity is gone as well.
        case vanished
        /// Unreadable, malformed or not to the end.
        case incomplete
    }

    /// Reads the list again until every process in it was read completely under the identity it still has. That covers a number
    /// that was given to another process, a program that was replaced, and a child whose parent ended in between.
    func run() -> OpenUse {
        var done: [pid_t: Identity] = [:]
        for round in 0..<Self.maxRounds {
            guard let list = list() else { return .unknown }
            var settled = true
            var unknown = false
            for pid in list where pid > 0 && pid != getpid() {
                let id: Identity
                switch presence(pid) {
                case .ended: continue
                case .unknown:
                    unknown = true
                    continue
                case .running(let i): id = i
                }
                if done[pid] == id { continue }
                settled = false
                switch files(pid) {
                case .found: return .inUse
                case .nothing: done[pid] = id
                case .vanished: break
                case .incomplete: unknown = true
                }
            }
            if unknown { return .unknown }
            if settled { return .none }
            // A process that is ending needs a moment.
            if round > 1 { usleep(10_000) }
        }
        return .unknown
    }

    private func list() -> [pid_t]? {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let stride = MemoryLayout<pid_t>.stride
        let size = pids.count * stride
        let bytes = Int(pids.withUnsafeMutableBytes { calls.pids($0.baseAddress!, Int32(size)) })
        // A full buffer can be a cut list.
        guard bytes > 0, bytes < size, bytes % stride == 0 else { return nil }
        return Array(pids.prefix(bytes / stride))
    }

    private func presence(_ pid: pid_t) -> Presence {
        var b = proc_bsdinfo()
        errno = 0
        // The argument 1 asks for zombies too.
        let got = read(pid, PROC_PIDTBSDINFO, 1, &b)
        guard got.complete else { return got.error == ESRCH ? .ended : .unknown }
        if b.pbi_status == UInt32(SZOMB) { return .ended }
        return .running(Identity(seconds: b.pbi_start_tvsec, microseconds: b.pbi_start_tvusec, name: withUnsafeBytes(of: &b.pbi_comm) { Array($0) }))
    }

    private func read<T: BitwiseCopyable>(_ pid: pid_t, _ flavor: Int32, _ argument: UInt64, _ value: inout T) -> (complete: Bool, error: Int32) {
        let size = Int32(MemoryLayout<T>.size)
        errno = 0
        let n = withUnsafeMutableBytes(of: &value) { calls.info(pid, flavor, argument, $0.baseAddress!, size) }
        // Another size is another structure: not an answer.
        return (n == size, n > 0 ? 0 : errno)
    }

    private func look(_ v: inout vnode_info_path) -> Reading {
        let named = withUnsafeBytes(of: &v.vip_path) { $0[0] != 0 ? match($0) : nil }
        if let named { return named ? .found : .nothing }
        // No file at all, or one that has no name any more. A file that has one must also show it.
        return v.vip_vi.vi_stat.vst_ino == 0 || v.vip_vi.vi_stat.vst_nlink == 0 ? .nothing : .incomplete
    }

    private func files(_ pid: pid_t) -> Reading {
        var cwd = proc_vnodepathinfo()
        let r = read(pid, PROC_PIDVNODEPATHINFO, 0, &cwd)
        guard r.complete else { return r.error == ESRCH ? .vanished : .incomplete }
        for d in [look(&cwd.pvi_cdir), look(&cwd.pvi_rdir)] where d != .nothing { return d }
        let open = descriptors(pid)
        return open == .nothing ? mapped(pid) : open
    }

    private func descriptors(_ pid: pid_t) -> Reading {
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds: [proc_fdinfo] = []
        var got = 0
        var tries = 0
        repeat {
            tries += 1
            guard tries <= 8 else { return .incomplete }
            errno = 0
            let size = Int(calls.info(pid, PROC_PIDLISTFDS, 0, nil, 0))
            guard size > 0 else { return errno == ESRCH ? .vanished : .incomplete }
            fds = [proc_fdinfo](repeating: proc_fdinfo(), count: max(size / stride, fds.count) + 64)
            let room = Int32(fds.count * stride)
            errno = 0
            got = Int(fds.withUnsafeMutableBytes { calls.info(pid, PROC_PIDLISTFDS, 0, $0.baseAddress!, room) })
            guard got > 0 || (got == 0 && errno == 0) else { return errno == ESRCH ? .vanished : .incomplete }
        } while got >= fds.count * stride
        guard got % stride == 0 else { return .incomplete }
        for f in fds.prefix(got / stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            errno = 0
            let n = withUnsafeMutableBytes(of: &info) { calls.descriptor(pid, f.proc_fd, $0.baseAddress!, size) }
            if n == size {
                let r = look(&info.pvip)
                if r != .nothing { return r }
                continue
            }
            switch n > 0 ? 0 : errno {
            // Closed since the listing.
            case EBADF: continue
            case ESRCH: return .vanished
            // macOS hides its own protected files even from their owner. Loadvian could not have listed a folder with such a file,
            // and only a program of the system can have one open here.
            case EPERM where isSystemProgram(pid): continue
            // Revoked: its volume or device is gone, and nothing can be read or written through it. Both calls must say so. One such
            // descriptor in a long-running program stopped every cleanup (D-459, found in V-4015).
            case ENOENT where calls.isRevoked(pid, f.proc_fd): continue
            default: return .incomplete
            }
        }
        return .nothing
    }

    /// On the sealed system volume, which nobody can change.
    private func isSystemProgram(_ pid: pid_t) -> Bool {
        calls.program(pid).map { p in ["/System/Library/", "/usr/libexec/", "/usr/sbin/"].contains { p.hasPrefix($0) } } ?? false
    }

    // MARK: Mapped files, which include the executable and every loaded library that is not in the shared cache

    private func mapped(_ pid: pid_t) -> Reading {
        guard shortcut else { return regions(pid, flavor: PROC_PIDREGIONPATHINFO, from: 0).reading }
        let quick = regions(pid, flavor: Self.fileRegions, from: 0)
        if quick.reading == .found { return .found }
        // Wherever the shortcut stopped, and for whatever reason, the SDK's call goes on from there to the real end.
        return regions(pid, flavor: PROC_PIDREGIONPATHINFO, from: quick.reading == .nothing ? quick.end : 0).reading
    }

    /// The end of the list is `EINVAL`. The first call never ends the list: a running process has memory, so there it means that
    /// the process is ending.
    func regions(_ pid: pid_t, flavor: Int32, from start: UInt64) -> (reading: Reading, end: UInt64) {
        var address = start
        var region = proc_regionwithpathinfo()
        while true {
            let r = read(pid, flavor, address, &region)
            guard r.complete else {
                switch r.error {
                case EINVAL: return (address == 0 ? .vanished : .nothing, address)
                case ESRCH: return (.vanished, address)
                default: return (.incomplete, address)
                }
            }
            let file = look(&region.prp_vip)
            if file != .nothing { return (file, address) }
            let next = region.prp_prinfo.pri_address &+ region.prp_prinfo.pri_size
            guard next > address else { return (.incomplete, address) }
            address = next
        }
    }
}
