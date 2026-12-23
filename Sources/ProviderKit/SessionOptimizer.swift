import Darwin
import Foundation
import os
import SRMCore

/// What the optimization service needs to act on one simulator. Implemented by `SessionOptimizer`; faked in tests.
public protocol SimulatorOptimizationTool: Sendable {
    func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem>
    /// The simulator's current start; nil when it is not running. Reads host processes only.
    func session(udid: String) -> Result<SimulatorBootSession?, OptimizationToolProblem>
    /// Reads which of `services` are loaded, and every stored override. Never boots, stops or changes anything.
    func observe(udid: String, booted: Bool, services: Set<String>) async -> Result<OptimizationObservation, OptimizationToolProblem>
    /// Stops `services` in exactly the start `session` of the simulator. Writes no setting.
    func stop(udid: String, services: Set<String>, in session: SimulatorBootSession) async -> OptimizationToolRun
    /// Waits until the user has restarted the simulator, that is until another start than `session` runs, or until the
    /// time is up. Reads host processes only; the caller judges what it finds afterwards.
    func awaitRestart(udid: String, from session: SimulatorBootSession) async
}

/// Stable codes; the presentation layers render them.
public enum OptimizationToolProblem: String, Error, Sendable, Hashable, Codable {
    case notInstalled = "provider_not_installed"
    case incompatible = "provider_incompatible"
    case failed = "provider_failed"
    case unreadableState = "state_unreadable"
}

public enum OptimizationToolRun: Sendable, Hashable {
    /// Every command reported success. The caller still reads the state back.
    case finished
    /// A command ended with an error; the state must be read back.
    case failed
    /// Timeout, cancellation or a lost process: a command may still be running.
    case interrupted
    /// Nothing was started.
    case notStarted
    /// Nothing was started, because the approved start of the simulator is not (provably) the current one.
    case wrongSession
    /// The approved start ended after a command was started: that command may have reached the next start.
    case sessionChanged
}

/// Session optimization (D-231): Apple's own `simctl` stops an explicit list of background services in a running
/// simulator. They come back with its next start, because nothing is stored: never `disable`, `unload -w` or a written
/// file. Fixed argv vectors built only from a canonical UDID and catalog labels; no shell, no user text.
///
/// SimSlim provides the reviewed service groups only (`profiles --json` of the exact verified build, D-220) and never
/// changes a simulator.
///
/// Only the user restarts a simulator (D-238): `simctl shutdown` takes a UDID and could end a start nobody approved.
///
/// **Binding to one start (D-235, D-284).** `simctl` takes a UDID, not a start of the simulator. A stop command is
/// therefore created suspended (`simctl spawn -w`) and resumed only after it was found as a stopped, direct child of the
/// approved `launchd_sim` process while that process is still this simulator's start. A process belongs to the start that
/// created it and ends with it, so a resumed command cannot act in another start; one that appears anywhere else is
/// never resumed. The service still reads the state back afterwards.
public struct SessionOptimizer: SimulatorOptimizationTool {
    static let maxStoreBytes = 1024 * 1024
    /// Each command is a short round trip into the simulator.
    static let concurrentStops = 4

    private let provider: SimSlimProvider
    private let runner: any CommandRunner
    private let sessions: @Sendable (String) -> [SimulatorBootSession]?
    private let storeRoot: String
    private let restartWait: Duration
    private let processes: SessionProcesses
    private let bindWait: Duration

    /// - Parameters:
    ///   - sessions: the `launchd_sim` processes of a simulator; nil when they cannot be read.
    ///   - storeRoot: where CoreSimulator keeps each simulator's launchd overrides (tests redirect it).
    ///   - restartWait: how long a restore waits for the user to restart the simulator.
    ///   - processes: reads and signals the suspended stop commands (tests fake it).
    ///   - bindWait: how long a suspended stop command may take to appear under the approved start.
    public init(runner: any CommandRunner = ProcessCommandRunner(), provider: SimSlimProvider? = nil,
                sessions: @escaping @Sendable (String) -> [SimulatorBootSession]?, storeRoot: String = "/private/var/tmp",
                restartWait: Duration = .seconds(600), processes: SessionProcesses = .live, bindWait: Duration = .seconds(10)) {
        self.processes = processes
        self.bindWait = bindWait
        self.runner = runner
        self.provider = provider ?? SimSlimProvider(runner: runner)
        self.sessions = sessions
        self.storeRoot = storeRoot
        self.restartWait = restartWait
    }

    // MARK: - Catalog

    private struct UpstreamCategory: Decodable {
        struct Service: Decodable { let label: String }
        let id: String
        let name: String
        let downside: String?
        let approxMemoryMB: Int?
        let labels: [String]
        let alwaysEnabled: [Service]?
    }

    public func catalog() async -> Result<OptimizationCatalog, OptimizationToolProblem> {
        guard case .found(let installed) = provider.resolveExecutable() else { return .failure(.notInstalled) }
        guard let identity = provider.trust.identify(installed) else { return .failure(.incompatible) }
        guard let exe = provider.trust.verifiedCopy(identity, source: installed),
              let r = try? await runner.run(CommandSpec(executablePath: exe, arguments: ["profiles", "--json"], label: "simslim profiles --json",
                                                        timeout: .seconds(10), maxStdoutBytes: 2 * 1024 * 1024, maxStderrBytes: 16 * 1024)),
              r.succeeded, !r.stdoutTruncated else { return .failure(.failed) }
        guard SimSlimTrust.sha256(r.stdout) == identity.catalogSHA256,
              let catalog = Self.parseCatalog(r.stdout, tool: identity) else { return .failure(.incompatible) }
        return .success(catalog)
    }

    /// Entries of the pinned catalog that are XPC services inside a system framework, not background services of their own:
    /// every app that loads the framework registers them again, and they run only while it uses them (measured on iOS
    /// 26.5, V-2504). Stopping them would neither last nor save memory.
    static let onDemand: Set<String> = [
        "com.apple.MapKit.SnapshotService", "com.apple.TrustedPeersHelper", "com.apple.imdpersistence.IMDPersistenceAgent",
        "com.apple.siri.acousticsignature", "com.apple.siri.context.service",
    ]

    static func parseCatalog(_ data: Data, tool: OptimizationToolIdentity) -> OptimizationCatalog? {
        guard let raw = try? JSONDecoder().decode([UpstreamCategory].self, from: data), !raw.isEmpty,
              raw.allSatisfy({ SimSlimProvider.isValidCatalogID($0.id) && !$0.labels.isEmpty && $0.labels.allSatisfy(isValidLabel) })
        else { return nil }
        // Services the reviewed source never leaves off.
        let left = onDemand.union(raw.flatMap { ($0.alwaysEnabled ?? []).map(\.label) })
        return OptimizationCatalog(tool: tool, categories: raw.map {
            OptimizationCategory(id: $0.id, name: $0.name, downside: $0.downside ?? "", approxMemoryMB: $0.approxMemoryMB,
                                 labels: $0.labels.filter { !left.contains($0) })
        })
    }

    /// launchd labels are reverse-DNS ASCII. A slash or a leading dash could change the meaning of an argument.
    static func isValidLabel(_ s: String) -> Bool {
        guard s.count <= 128, s.contains("."), let first = s.utf8.first, first != UInt8(ascii: "-") else { return false }
        return s.utf8.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) || $0 == 46 || $0 == 45 || $0 == 95
        }
    }

    // MARK: - State

    public func session(udid: String) -> Result<SimulatorBootSession?, OptimizationToolProblem> {
        guard let found = sessions(udid), found.count <= 1 else { return .failure(.unreadableState) }
        return .success(found.first)
    }

    public func observe(udid: String, booted: Bool, services: Set<String>) async
        -> Result<OptimizationObservation, OptimizationToolProblem> {
        guard SimSlimProvider.canonicalUDID(udid) == udid, case .success(let before) = session(udid: udid), (before != nil) == booted,
              let stored = Self.readStore(root: storeRoot, udid: udid) else { return .failure(.unreadableState) }
        guard booted else { return .success(OptimizationObservation(session: nil, loaded: [], overrides: stored)) }
        guard let r = try? await runner.run(Self.launchctl(udid, ["list"], maxStdoutBytes: 1024 * 1024)), r.succeeded, !r.stdoutTruncated,
              let loaded = Self.parseLoaded(r.stdout),
              // The answer belongs to this start of the simulator only.
              case .success(before) = session(udid: udid) else { return .failure(.unreadableState) }
        return .success(OptimizationObservation(session: before, loaded: loaded.intersection(services), overrides: stored))
    }

    /// `launchctl list`: a header, then `PID<TAB>Status<TAB>Label` for every loaded service, running or not.
    static func parseLoaded(_ data: Data) -> Set<String>? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        guard lines.first?.map(String.init) == ["PID", "Status", "Label"], lines.count > 1, lines.allSatisfy({ $0.count == 3 }) else { return nil }
        return Set(lines.dropFirst().map { String($0[2]) })
    }

    /// The simulator's launchd override store; empty when it has none, nil when it cannot be
    /// trusted or read. `/private/var/tmp` is world-writable, so links and foreign owners are refused.
    static func readStore(root: String, udid: String) -> ServiceOverrides? {
        let dir = open(root + "/com.apple.CoreSimulator.SimDevice." + udid, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return errno == ENOENT ? ServiceOverrides() : nil }
        defer { close(dir) }
        var st = stat()
        guard fstat(dir, &st) == 0, st.st_uid == geteuid() else { return nil }
        let fd = openat(dir, "disabled.plist", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? ServiceOverrides() : nil }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_size <= maxStoreBytes else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= maxStoreBytes {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue } else { return nil } }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        guard data.count <= maxStoreBytes,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        var out = ServiceOverrides()
        for (label, value) in plist {
            // An override of another shape cannot be compared, so nothing is decided from this store.
            guard let off = value as? Bool else { return nil }
            if off { out.off.insert(label) } else { out.on.insert(label) }
        }
        return out
    }

    // MARK: - Change

    static func launchctl(_ udid: String, _ arguments: [String], maxStdoutBytes: Int = 16 * 1024) -> CommandSpec {
        CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "spawn", udid, "launchctl"] + arguments,
                    label: "simctl spawn launchctl \(arguments.first ?? "")", timeout: .seconds(60), maxStdoutBytes: maxStdoutBytes,
                    maxStderrBytes: 16 * 1024)
    }

    /// What a stop command runs inside the simulator.
    static func stopArguments(_ service: String) -> [String] { ["launchctl", "bootout", "system/" + service] }

    /// One command per service, created suspended (`-w`); nil when anything is not exactly a simulator and a list of labels.
    static func stopCommands(udid: String, services: Set<String>) -> [(service: String, spec: CommandSpec)]? {
        guard SimSlimProvider.canonicalUDID(udid) == udid, services.allSatisfy(isValidLabel) else { return nil }
        return services.sorted().map {
            ($0, CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", "spawn", "-w", udid] + stopArguments($0),
                             label: "simctl spawn -w launchctl bootout", timeout: .seconds(60), maxStdoutBytes: 16 * 1024,
                             maxStderrBytes: 16 * 1024))
        }
    }

    /// launchctl's "no such process": the service was not loaded any more.
    static let notLoaded: Int32 = 3

    /// Whether `session` is the current start. A process list with a gap is read again; after that it counts as no.
    private func isCurrent(_ session: SimulatorBootSession, _ udid: String) async -> Bool {
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(50)) }
            if case .success(let now) = self.session(udid: udid) { return now == session }
        }
        return false
    }

    public func stop(udid: String, services: Set<String>, in session: SimulatorBootSession) async -> OptimizationToolRun {
        guard let commands = Self.stopCommands(udid: udid, services: services), let first = commands.first,
              let stored = Self.readStore(root: storeRoot, udid: udid) else { return .notStarted }
        // One service first: if stopping it touched a stored setting on this system version, nothing else is stopped.
        guard await isCurrent(session, udid) else { return .wrongSession }
        let probe = await runBound(first.spec, service: first.service, udid: udid, in: session, otherwise: .wrongSession)
        guard probe == .finished else { return probe }
        guard Self.readStore(root: storeRoot, udid: udid) == stored else { return .failed }
        return await withTaskGroup(of: OptimizationToolRun.self) { group in
            var rest = commands.dropFirst().makeIterator()
            var result = OptimizationToolRun.finished
            func next() {
                // After a problem nothing new starts; what runs is waited for.
                guard result == .finished, let c = rest.next() else { return }
                group.addTask {
                    guard await isCurrent(session, udid) else { return .sessionChanged }
                    return await runBound(c.spec, service: c.service, udid: udid, in: session, otherwise: .sessionChanged)
                }
            }
            for _ in 0..<Self.concurrentStops { next() }
            while let r = await group.next() {
                switch r {
                case .finished: break
                case .interrupted: result = .interrupted
                case .sessionChanged: if result != .interrupted { result = .sessionChanged }
                default: if result == .finished { result = .failed }
                }
                next()
            }
            return result
        }
    }

    /// Runs one stop command bound to `session`: it is created suspended and resumed only when it is a stopped, direct
    /// child of the approved `launchd_sim` and that process is still the simulator's start. Anything else is never
    /// resumed and is ended. `otherwise` is the answer when the approved start is not the current one.
    private func runBound(_ spec: CommandSpec, service: String, udid: String, in session: SimulatorBootSession,
                          otherwise: OptimizationToolRun) async -> OptimizationToolRun {
        let expected = Self.stopArguments(service)
        guard let before = processes.children(session.processID) else { return otherwise }
        // A command left suspended by an earlier, interrupted run is not this one and is not resumed.
        let known = before.filter { $0.arguments == expected }
        func mine(_ all: [SessionChild]) -> [SessionChild] {
            all.filter { c in c.arguments == expected && c.stopped && !known.contains { $0.pid == c.pid && $0.startMicroseconds == c.startMicroseconds } }
        }
        let created = Self.nowMicroseconds()
        let ended = OSAllocatedUnfairLock(initialState: false)
        let command = Task { () -> OptimizationToolRun in
            let r = await run(spec, accepting: [0, Self.notLoaded])
            ended.withLock { $0 = true }
            return r
        }
        var resumed = false
        let clock = ContinuousClock(), deadline = clock.now + bindWait
        search: while clock.now < deadline, !ended.withLock({ $0 }) {
            if let found = processes.children(session.processID).map(mine), !found.isEmpty {
                // Exactly one, and the approved start must still be the simulator's start at this moment.
                if found.count == 1, await isCurrent(session, udid) {
                    resumed = processes.signal(found[0], SIGCONT)
                }
                break search
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if !resumed {
            // Never resumed, so it stopped nothing: end what was created and the waiting `simctl`.
            command.cancel()
            for c in processes.children(session.processID).map(mine) ?? [] { _ = processes.signal(c, SIGKILL) }
            // The simulator was restarted in between: the command was created under the new start, where it stays
            // suspended. It is this one (same arguments, stopped, created since), so it is ended there as well.
            for other in sessions(udid) ?? [] where other != session {
                for c in processes.children(other.processID) ?? []
                where c.arguments == expected && c.stopped && c.startMicroseconds >= created { _ = processes.signal(c, SIGKILL) }
            }
        }
        let result = await command.value
        if resumed { return result }
        if result == .notStarted { return .notStarted }
        // It reported success although nobody resumed it: it ran unbound, so where it acted is unknown. Never "nothing
        // was started"; in another start it counts as a command that may have reached that start.
        if result == .finished { return await isCurrent(session, udid) ? .failed : .sessionChanged }
        guard await isCurrent(session, udid) else { return otherwise }
        // It ended with an error or did not appear in time, without being bound.
        return .interrupted
    }

    static func nowMicroseconds() -> Int64 {
        var t = timeval()
        gettimeofday(&t, nil)
        return Int64(t.tv_sec) * 1_000_000 + Int64(t.tv_usec)
    }

    public func awaitRestart(udid: String, from session: SimulatorBootSession) async {
        let clock = ContinuousClock(), deadline = clock.now + restartWait
        while clock.now < deadline, !Task.isCancelled {
            if case .success(let now?) = self.session(udid: udid), now != session { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func run(_ spec: CommandSpec, accepting: Set<Int32>) async -> OptimizationToolRun {
        do {
            guard case .exited(let code) = try await runner.run(spec).termination else { return .interrupted }
            return accepting.contains(code) ? .finished : .failed
        } catch let e as CommandError {
            if case .spawnFailed = e { return .notStarted }
            return .interrupted
        } catch {
            return .interrupted
        }
    }
}

/// A direct child process of a simulator's `launchd_sim`.
public struct SessionChild: Sendable, Hashable {
    public var pid: Int32
    public var startMicroseconds: Int64
    /// Stopped by a signal, as `simctl spawn -w` creates it.
    public var stopped: Bool
    public var arguments: [String]

    public init(pid: Int32, startMicroseconds: Int64, stopped: Bool, arguments: [String]) {
        self.pid = pid
        self.startMicroseconds = startMicroseconds
        self.stopped = stopped
        self.arguments = arguments
    }
}

/// How `SessionOptimizer` finds and resumes its own suspended stop commands (D-284). It signals only processes it was
/// handed by `children`, after reading again that the process is still the same one under the same parent.
public struct SessionProcesses: Sendable {
    /// The direct children of a process; nil when they cannot be read.
    public var children: @Sendable (Int32) -> [SessionChild]?
    /// Sends `SIGCONT` or `SIGKILL` to that exact child; false when it is not the same process any more.
    public var signal: @Sendable (SessionChild, Int32) -> Bool

    public init(children: @escaping @Sendable (Int32) -> [SessionChild]?, signal: @escaping @Sendable (SessionChild, Int32) -> Bool) {
        self.children = children
        self.signal = signal
    }

    public static let live = SessionProcesses(children: { parent in liveChildren(of: parent) }, signal: { child, signal in
        guard signal == SIGCONT || signal == SIGKILL, let now = info(child.pid), now.start == child.startMicroseconds,
              let listed = liveChildren(of: now.parent), listed.contains(where: { $0.pid == child.pid && $0.arguments == child.arguments })
        else { return false }
        return kill(child.pid, signal) == 0
    })

    private static func info(_ pid: Int32) -> (parent: Int32, start: Int64, stopped: Bool)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (Int32(bitPattern: info.pbi_ppid), Int64(clamping: info.pbi_start_tvsec) &* 1_000_000 &+ Int64(clamping: info.pbi_start_tvusec),
                info.pbi_status == UInt32(SSTOP))
    }

    static func liveChildren(of parent: Int32) -> [SessionChild]? {
        guard parent > 1 else { return nil }
        let stride = MemoryLayout<pid_t>.stride
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), nil, 0)
        guard bytes >= 0 else { return nil }
        // Headroom for children created between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(bytes) / stride + 64)
        let got = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), $0.baseAddress, Int32($0.count)) }
        guard got >= 0 else { return nil }
        var out: [SessionChild] = []
        for pid in pids.prefix(Int(got) / stride) where pid > 0 {
            // A child that ended meanwhile is no child; one whose arguments cannot be read cannot be compared.
            guard let i = info(pid), i.parent == parent else { continue }
            out.append(SessionChild(pid: pid, startMicroseconds: i.start, stopped: i.stopped, arguments: arguments(pid) ?? []))
        }
        return out
    }

    /// `KERN_PROCARGS2`: `argc`, the executable path, NUL padding, then `argc` NUL-terminated arguments. The environment
    /// that follows is never read.
    static func arguments(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, argc < 4096 else { return nil }
        var i = MemoryLayout<Int32>.size
        while i < size, buffer[i] != 0 { i += 1 }
        while i < size, buffer[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < Int(argc), i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            guard i < size else { return nil }
            out.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return out.count == Int(argc) ? out : nil
    }
}
