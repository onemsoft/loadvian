import Darwin
import Foundation
@testable import StorageKit
import XCTest

/// M20-R1, F-1 (D-413): "not in use" is said only after every process was read to its end with calls of the SDK.
final class OpenHandleScannerTests: XCTestCase {
    static let folder = "/work/cache"

    struct Region {
        var file: String?
        /// The shortcut cannot resolve this file and answers like at the end of the list.
        var hiddenFromShortcut = false
        /// The kernel knows the file but gives no name.
        var nameless = false
    }

    struct Program {
        var pid: pid_t
        var started: UInt64 = 1
        var name = "tool"
        var path = "/Applications/Tool.app/Contents/MacOS/tool"
        var zombie = false
        var cwd = "/"
        var files: [String] = []
        var regions = [Region(), Region(file: "/usr/lib/dyld"), Region()]
        /// Error for one flavor (`PROC_PIDFDVNODEPATHINFO` is given as `fdFlavor`), from the n-th call on.
        var errors: [Int32: (error: Int32, from: Int)] = [:]
        /// Bytes to answer instead of the real size.
        var sizes: [Int32: Int32] = [:]
    }

    static let fdFlavor: Int32 = 1_000

    /// Answers like the kernel, from a list of invented processes. `onCall` can change them in between.
    final class Kernel: @unchecked Sendable {
        var programs: [Program]
        var counts: [Int32: Int] = [:]
        var lists = 0
        var listResult: Int32?
        var onCall: ((Kernel, pid_t, Int32) -> Void)?

        init(_ p: [Program]) { programs = p }

        private func fail(_ e: Int32) -> Int32 {
            errno = e
            return 0
        }

        private func path(_ v: inout vnode_info_path, _ p: String, nameless: Bool = false) {
            v.vip_vi.vi_stat.vst_ino = 7
            v.vip_vi.vi_stat.vst_nlink = 1
            guard !nameless else { return }
            withUnsafeMutableBytes(of: &v.vip_path) { $0.copyBytes(from: Array(p.utf8)) }
        }

        private func put<T: BitwiseCopyable>(_ v: T, _ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32 {
            withUnsafeBytes(of: v) { buffer!.copyMemory(from: $0.baseAddress!, byteCount: Int(size)) }
            return size
        }

        func info(_ pid: pid_t, _ flavor: Int32, _ arg: UInt64, _ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32 {
            onCall?(self, pid, flavor)
            counts[flavor, default: 0] += 1
            guard let p = programs.first(where: { $0.pid == pid }) else { return fail(ESRCH) }
            if p.zombie, flavor != PROC_PIDTBSDINFO { return fail(ESRCH) }
            if let e = p.errors[flavor], counts[flavor]! >= e.from { return fail(e.error) }
            if let s = p.sizes[flavor] { return s }
            switch flavor {
            case PROC_PIDTBSDINFO:
                var b = proc_bsdinfo()
                b.pbi_status = p.zombie ? UInt32(SZOMB) : UInt32(SRUN)
                b.pbi_start_tvsec = p.started
                withUnsafeMutableBytes(of: &b.pbi_comm) { $0.copyBytes(from: Array(p.name.utf8)) }
                return put(b, buffer, size)
            case PROC_PIDVNODEPATHINFO:
                var v = proc_vnodepathinfo()
                path(&v.pvi_cdir, p.cwd)
                return put(v, buffer, size)
            case PROC_PIDLISTFDS:
                let stride = Int32(MemoryLayout<proc_fdinfo>.stride)
                guard let buffer else { return stride * Int32(p.files.count + 1) }
                let all = p.files.indices.map { proc_fdinfo(proc_fd: Int32($0), proc_fdtype: UInt32(PROX_FDTYPE_VNODE)) }
                all.withUnsafeBytes { if $0.count > 0 { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
                errno = 0
                return stride * Int32(all.count)
            case PROC_PIDREGIONPATHINFO, ProcessPass.fileRegions:
                var i = Int(arg / 0x1000)
                if flavor == ProcessPass.fileRegions {
                    while i < p.regions.count, p.regions[i].file == nil { i += 1 }
                    if i < p.regions.count, p.regions[i].hiddenFromShortcut { return fail(EINVAL) }
                }
                guard i < p.regions.count else { return fail(EINVAL) }
                var r = proc_regionwithpathinfo()
                r.prp_prinfo.pri_address = UInt64(i) * 0x1000
                r.prp_prinfo.pri_size = 0x1000
                if let f = p.regions[i].file { path(&r.prp_vip, f, nameless: p.regions[i].nameless) }
                return put(r, buffer, size)
            default: return fail(EINVAL)
            }
        }

        func descriptor(_ pid: pid_t, _ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int32) -> Int32 {
            guard let p = programs.first(where: { $0.pid == pid }) else { return fail(ESRCH) }
            if let e = p.errors[OpenHandleScannerTests.fdFlavor] { return fail(e.error) }
            if let s = p.sizes[OpenHandleScannerTests.fdFlavor] { return s }
            var v = vnode_fdinfowithpath()
            path(&v.pvip, p.files[Int(fd)])
            return put(v, buffer, size)
        }

        var calls: ProcessCalls {
            ProcessCalls(pids: { buffer, size in
                self.lists += 1
                if let r = self.listResult { return r }
                let all = self.programs.map(\.pid)
                all.withUnsafeBytes { if $0.count > 0 { buffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
                return Int32(all.count * MemoryLayout<pid_t>.stride)
            }, info: { self.info($0, $1, $2, $3, $4) }, descriptor: { self.descriptor($0, $1, $2, $3) },
            program: { pid in self.programs.first { $0.pid == pid }?.path })
        }

        func scan() -> OpenUse { OpenHandleScanner.verify(OpenHandleScannerTests.folder, calls, pause: { _ in }) }
        func used(shortcut: Bool = true) -> Set<String>? { OpenHandleScanner.used([OpenHandleScannerTests.folder, "/other"], calls, shortcut: shortcut) }
    }

    static let mine = folder + "/lib.dylib"

    func testACompletePassFindsEveryKindOfUse() {
        XCTAssertEqual(Kernel([Program(pid: 10), Program(pid: 11, files: ["/x"])]).scan(), .none)
        for p in [Program(pid: 10, cwd: Self.folder), Program(pid: 10, files: ["/x", Self.folder + "/a"]),
                  Program(pid: 10, regions: [Region(), Region(), Region(file: Self.mine)])] {
            let k = Kernel([Program(pid: 9), p])
            XCTAssertEqual(k.scan(), .inUse)
            XCTAssertEqual(k.used(), [Self.folder])
            XCTAssertEqual(k.used(shortcut: false), [Self.folder])
        }
        XCTAssertEqual(Kernel([Program(pid: 10, cwd: Self.folder + "-2")]).scan(), .none, "another folder with the same beginning")
    }

    /// The deletion never asks the shortcut; the discovery is not misled by it either.
    func testTheShortcutDecidesNothingAlone() {
        let hidden = Program(pid: 10, regions: [Region(file: "/usr/lib/dyld"), Region(file: "/gone", hiddenFromShortcut: true), Region(), Region(file: Self.mine)])
        let k = Kernel([hidden])
        XCTAssertEqual(k.scan(), .inUse)
        XCTAssertNil(k.counts[ProcessPass.fileRegions], "a deletion uses calls of the SDK only")
        XCTAssertEqual(k.used(), [Self.folder], "the end of the shortcut is not the end of the list")
        XCTAssertGreaterThan(k.counts[ProcessPass.fileRegions]!, 0)
        // Discovery finds nothing wrong, and the deletion still looks for itself.
        let late = Kernel([Program(pid: 10)])
        XCTAssertEqual(late.used(), [])
        late.programs[0].regions.append(Region(file: Self.mine))
        XCTAssertEqual(late.scan(), .inUse)
        // The shortcut fails in any way: the SDK's call reads everything.
        for e in [EPERM, ENOTSUP, EINVAL, ENOMEM] {
            var p = hidden
            p.errors[ProcessPass.fileRegions] = (e, 1)
            XCTAssertEqual(Kernel([p]).used(), [Self.folder], "\(e)")
        }
        var p = hidden
        p.sizes[ProcessPass.fileRegions] = 8
        XCTAssertEqual(Kernel([p]).used(), [Self.folder])
    }

    func testAnythingUnreadableOrMalformedIsUnknown() {
        let flavors = [PROC_PIDTBSDINFO, PROC_PIDVNODEPATHINFO, PROC_PIDLISTFDS, PROC_PIDREGIONPATHINFO, Self.fdFlavor]
        for f in flavors {
            for e in [EPERM, ENOMEM, EFAULT, EIO, 0] where !(f == PROC_PIDLISTFDS && e == 0) {
                let p = Program(pid: 10, files: ["/x"], errors: [f: (e, 1)])
                XCTAssertEqual(Kernel([p]).scan(), .unknown, "flavor \(f) errno \(e)")
                XCTAssertNil(Kernel([p]).used(), "flavor \(f) errno \(e)")
            }
            XCTAssertEqual(Kernel([Program(pid: 10, files: ["/x"], sizes: [f: 7])]).scan(), .unknown, "flavor \(f), short answer")
        }
        // In the middle of the list of regions, after some were read well.
        XCTAssertEqual(Kernel([Program(pid: 10, errors: [PROC_PIDREGIONPATHINFO: (EIO, 3)])]).scan(), .unknown)
        // A file without a name could be anywhere.
        XCTAssertEqual(Kernel([Program(pid: 10, regions: [Region(file: "/x", nameless: true)])]).scan(), .unknown)
        // One unreadable process does not hide a use by another.
        XCTAssertEqual(Kernel([Program(pid: 10, errors: [PROC_PIDVNODEPATHINFO: (EPERM, 1)]), Program(pid: 11, cwd: Self.folder)]).scan(), .inUse)
        for r in [0, -1, 6, Int32(16_384 * MemoryLayout<pid_t>.stride)] {
            let k = Kernel([Program(pid: 10)])
            k.listResult = r
            XCTAssertEqual(k.scan(), .unknown, "list of \(r) bytes")
        }
    }

    /// macOS hides its own protected files; only a program on the system volume is believed to have one.
    func testAHiddenDescriptorIsAcceptedOnlyFromAProgramOfTheSystem() {
        for (path, expected) in [("/usr/libexec/routined", OpenUse.none), ("/System/Library/CoreServices/x", .none), ("/usr/local/bin/x", .unknown),
                                 ("/System/Volumes/Data/x", .unknown), ("/Applications/X.app/x", .unknown)] {
            let p = Program(pid: 10, path: path, files: ["/x"], errors: [Self.fdFlavor: (EPERM, 1)])
            XCTAssertEqual(Kernel([p]).scan(), expected, path)
        }
        XCTAssertEqual(Kernel([Program(pid: 10, files: ["/x"], errors: [Self.fdFlavor: (EBADF, 1)])]).scan(), .none, "closed since the listing")
    }

    /// D-459: a descriptor whose volume is gone belongs to no file. The second call has to say the same.
    func testARevokedDescriptorIsNoUse() {
        for (error, revoked, expected) in [(ENOENT, true, OpenUse.none), (ENOENT, false, .unknown), (EIO, true, .unknown)] {
            var calls = Kernel([Program(pid: 10, path: "/Applications/X.app/x", files: ["/x"], errors: [Self.fdFlavor: (error, 1)])]).calls
            calls.isRevoked = { _, _ in revoked }
            XCTAssertEqual(OpenHandleScanner.verify(Self.folder, calls, pause: { _ in }), expected, "\(error) \(revoked)")
        }
        // An open file of our own is never revoked.
        let fd = open("/dev/null", O_RDONLY)
        defer { close(fd) }
        XCTAssertFalse(ProcessCalls.live.isRevoked(getpid(), fd))
    }

    func testAnEndedProcessIsBelievedOnlyWhenItIsGone() {
        XCTAssertEqual(Kernel([Program(pid: 10, zombie: true, cwd: Self.folder)]).scan(), .none)
        // It ends while it is read, at each step.
        for f in [PROC_PIDVNODEPATHINFO, PROC_PIDLISTFDS, PROC_PIDREGIONPATHINFO] {
            let k = Kernel([Program(pid: 10, cwd: "/x"), Program(pid: 11)])
            k.onCall = { k, pid, flavor in if pid == 10, flavor == f { k.programs.removeAll { $0.pid == 10 } } }
            XCTAssertEqual(k.scan(), .none, "\(f)")
        }
        // The kernel says "gone" or "no memory" but the process stays: never "not in use".
        for (f, e) in [(PROC_PIDVNODEPATHINFO, ESRCH), (PROC_PIDLISTFDS, ESRCH), (PROC_PIDREGIONPATHINFO, ESRCH), (PROC_PIDREGIONPATHINFO, EINVAL)] {
            XCTAssertEqual(Kernel([Program(pid: 10, errors: [f: (e, 1)])]).scan(), .unknown, "\(f) \(e)")
        }
    }

    /// While a process is read its number goes to another one, it starts another program, or it leaves a child behind.
    func testEveryProcessIsReadUnderTheIdentityItKeeps() {
        let changes: [(String, (inout [Program]) -> Void)] = [
            ("reused number", { $0 = [Program(pid: 10, started: 2, cwd: Self.folder)] }),
            ("other program", { $0 = [Program(pid: 10, name: "other", regions: [Region(file: Self.mine)])] }),
            ("child", { $0 = [Program(pid: 12, started: 3, cwd: Self.folder)] }),
        ]
        for (name, change) in changes {
            let k = Kernel([Program(pid: 10)])
            k.onCall = { k, _, flavor in
                if flavor == PROC_PIDREGIONPATHINFO, k.counts[flavor] == 2 { change(&k.programs) }
            }
            XCTAssertEqual(k.scan(), .inUse, name)
        }
        // Always another one: there is no moment at which everything was read.
        let k = Kernel([Program(pid: 10)])
        k.onCall = { k, _, flavor in if flavor == PROC_PIDVNODEPATHINFO { k.programs[0].started += 1 } }
        XCTAssertEqual(OpenHandleScanner.verify(Self.folder, k.calls, attempts: 1), .unknown)
        XCTAssertEqual(k.lists, ProcessPass.maxRounds)
    }

    // MARK: The bounded repeat (TD-4018)

    func testAnUnknownPassIsRepeatedFromTheStartAndNeverAccepted() {
        // Unreadable for the first two passes, then readable.
        let k = Kernel([Program(pid: 10), Program(pid: 11)])
        k.programs[1].errors[PROC_PIDVNODEPATHINFO] = (EIO, 1)
        var pauses: [Int] = []
        func run() -> OpenUse {
            OpenHandleScanner.verify(Self.folder, k.calls, pause: { n in
                pauses.append(n)
                if n == 2 { k.programs[1].errors = [:] }
            })
        }
        XCTAssertEqual(run(), .none)
        XCTAssertEqual(pauses, [1, 2])
        // The first process was read well in every pass and is read again each time.
        XCTAssertEqual(k.counts[PROC_PIDVNODEPATHINFO], 6)
        // It never becomes readable: bounded, and still unknown.
        k.programs[1].errors[PROC_PIDVNODEPATHINFO] = (EIO, 1)
        (pauses, k.lists) = ([], 0)
        XCTAssertEqual(OpenHandleScanner.verify(Self.folder, k.calls, pause: { pauses.append($0) }), .unknown)
        XCTAssertEqual(pauses, [1, 2, 3])
        XCTAssertEqual(k.lists, OpenHandleScanner.maxAttempts)
    }

    func testUseFoundInALaterPassIsReported() {
        let k = Kernel([Program(pid: 10, errors: [PROC_PIDLISTFDS: (EIO, 1)])])
        let r = OpenHandleScanner.verify(Self.folder, k.calls, pause: { _ in k.programs = [Program(pid: 10), Program(pid: 11, cwd: Self.folder)] })
        XCTAssertEqual(r, .inUse)
    }

    /// Not a check but a measurement, only on request: how often a pass gives no answer. `LOADVIAN_MEASURE_OPEN_USE=<passes>`,
    /// with `LOADVIAN_MEASURE_LOAD=<n>` programs that keep starting short processes.
    func testMeasureUnansweredPasses() throws {
        let e = ProcessInfo.processInfo.environment
        guard let n = e["LOADVIAN_MEASURE_OPEN_USE"].flatMap(Int.init), n > 0 else { throw XCTSkip("measurement on request only") }
        let load = e["LOADVIAN_MEASURE_LOAD"].flatMap(Int.init) ?? 0
        let children = try (0..<load).map { _ in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "while :; do /usr/bin/true; /bin/sleep 0.0\(Int.random(in: 1...5)); done"]
            try p.run()
            return p
        }
        defer { for c in children { c.terminate(); c.waitUntilExit() } }
        let folder = NSTemporaryDirectory() + UUID().uuidString
        for attempts in [1, OpenHandleScanner.maxAttempts] {
            var (none, inUse, unknown) = (0, 0, 0)
            var ms: [Double] = []
            for _ in 0..<n {
                let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                switch OpenHandleScanner.verify(folder, .live, attempts: attempts) {
                case .none: none += 1
                case .inUse: inUse += 1
                case .unknown: unknown += 1
                }
                ms.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e6)
            }
            ms.sort()
            print("MEASURE load=\(load) attempts=\(attempts) n=\(n) none=\(none) inUse=\(inUse) unknown=\(unknown) median_ms=\(Int(ms[n / 2])) max_ms=\(Int(ms[n - 1]))")
        }
    }

    // MARK: The real kernel

    /// Both calls find a mapped file that no descriptor holds open.
    func testMappedFilesAreFoundWithoutAnOpenFile() throws {
        let path = NSTemporaryDirectory() + "mapped-\(UUID().uuidString)"
        defer { unlink(path) }
        try Data(repeating: 1, count: 4_096).write(to: URL(fileURLWithPath: path))
        let fd = open(path, O_RDONLY)
        let p = try XCTUnwrap(mmap(nil, 4_096, PROT_READ, MAP_PRIVATE, fd, 0))
        XCTAssertNotEqual(p, MAP_FAILED)
        defer { munmap(p, 4_096) }
        close(fd)
        let name = (path as NSString).lastPathComponent
        for flavor in [PROC_PIDREGIONPATHINFO, ProcessPass.fileRegions] {
            XCTAssertTrue(OpenHandleScanner.mappedFiles(getpid(), flavor: flavor).contains { $0.hasSuffix(name) }, "\(flavor)")
        }
        XCTAssertEqual(OpenHandleScanner.mappedFiles(getpid(), flavor: 99), [], "a flavor the system does not know fails the self-check")
        XCTAssertTrue(OpenHandleScanner.shortcutWorks, "slow but complete on this system otherwise")
    }

    /// The processes of this Mac can be read to the end, otherwise nothing could ever be cleaned.
    func testARealPassIsComplete() {
        let folder = NSTemporaryDirectory() + UUID().uuidString
        // A program can start another one at any moment.
        XCTAssertTrue((0..<3).contains { _ in OpenHandleScanner.scan(under: folder) == .none })
        XCTAssertTrue((0..<3).contains { _ in OpenHandleScanner.used([folder]) == [] })
    }
}
