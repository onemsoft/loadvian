import Darwin
import Foundation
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
    /// Shuts down the start `session` and starts the simulator again: the only way to get stopped services back.
    func restart(udid: String, from session: SimulatorBootSession) async -> OptimizationToolRun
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
/// **Binding to one start (D-235).** `simctl` takes a UDID, not a start of the simulator, so a command cannot be tied to
/// the approved one. The start is compared directly before each command, which narrows the gap and does not close it.
/// What the service relies on is the reading afterwards: only when the approved `launchd_sim` process is still the
/// current one did every finished command reach it.
public struct SessionOptimizer: SimulatorOptimizationTool {
    static let maxStoreBytes = 1024 * 1024
    /// Each command is a short round trip into the simulator.
    static let concurrentStops = 4

    private let provider: SimSlimProvider
    private let runner: any CommandRunner
    private let sessions: @Sendable (String) -> [SimulatorBootSession]?
    private let storeRoot: String

    /// - Parameters:
    ///   - sessions: the `launchd_sim` processes of a simulator; nil when they cannot be read.
    ///   - storeRoot: where CoreSimulator keeps each simulator's launchd overrides (tests redirect it).
    public init(runner: any CommandRunner = ProcessCommandRunner(), provider: SimSlimProvider? = nil,
                sessions: @escaping @Sendable (String) -> [SimulatorBootSession]?, storeRoot: String = "/private/var/tmp") {
        self.runner = runner
        self.provider = provider ?? SimSlimProvider(runner: runner)
        self.sessions = sessions
        self.storeRoot = storeRoot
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

    /// One command per service; nil when anything is not exactly a simulator and a list of labels.
    static func stopCommands(udid: String, services: Set<String>) -> [CommandSpec]? {
        guard SimSlimProvider.canonicalUDID(udid) == udid, services.allSatisfy(isValidLabel) else { return nil }
        return services.sorted().map { launchctl(udid, ["bootout", "system/" + $0]) }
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
        let probe = await run(first, accepting: [0, Self.notLoaded])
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
                    return await run(c, accepting: [0, Self.notLoaded])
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

    public func restart(udid: String, from session: SimulatorBootSession) async -> OptimizationToolRun {
        guard SimSlimProvider.canonicalUDID(udid) == udid else { return .notStarted }
        func power(_ verb: String) async -> OptimizationToolRun {
            await run(CommandSpec(executablePath: "/usr/bin/xcrun", arguments: ["simctl", verb, udid], label: "simctl \(verb)",
                                  timeout: .seconds(180), maxStdoutBytes: 16 * 1024, maxStderrBytes: 16 * 1024), accepting: [0])
        }
        guard await isCurrent(session, udid) else { return .wrongSession }
        let down = await power("shutdown")
        guard down == .finished else { return down }
        // Something else already started it again: that start is not ours to touch.
        if case .success(let now?) = self.session(udid: udid), now != session { return .sessionChanged }
        let up = await power("boot")
        return up == .notStarted ? .failed : up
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
